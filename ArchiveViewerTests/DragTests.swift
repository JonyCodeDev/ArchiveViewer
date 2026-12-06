import XCTest
import AppKit
import CryptoKit
@testable import ArchiveViewer

final class DragEngineTests: XCTestCase {
    func entry(_ id: Int, _ path: String, directory: Bool = false) -> ArchiveEntry {
        let raw = UREntry(); raw.index = id; raw.path = path; raw.directory = directory
        return ArchiveEntry(raw)
    }
    func testDropValidationRejectsMultipleFilesDirectoriesAndOtherTypes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rar = folder.appendingPathComponent("TEST.RAR"), zip = folder.appendingPathComponent("test.ZIP"), sevenZip = folder.appendingPathComponent("test.7z"), volume = folder.appendingPathComponent("test.7z.002"), text = folder.appendingPathComponent("test.txt"), directory = folder.appendingPathComponent("folder.rar")
        for url in [rar, zip, sevenZip, volume, text] { try Data().write(to: url) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertEqual(ArchiveDropValidation.archiveURL([rar]), rar)
        XCTAssertEqual(ArchiveDropValidation.archiveURL([zip]), zip)
        XCTAssertEqual(ArchiveDropValidation.archiveURL([sevenZip]), sevenZip)
        XCTAssertEqual(ArchiveDropValidation.archiveURL([volume]), volume)
        for values in [[], [rar, text], [text], [directory]] { XCTAssertNil(ArchiveDropValidation.archiveURL(values)) }
    }
    func testSelectionRebasesEachRootAndDeduplicatesDescendants() throws {
        let entries = [entry(0, "a/b/c.txt"), entry(1, "a/b/sub/d.txt"), entry(2, "a/b/empty", directory: true), entry(3, "other/x.txt")]
        XCTAssertEqual(try SelectionOutputPlan.paths(entries: entries, selection: ["a/b/c.txt"]), [0: "c.txt"])
        XCTAssertEqual(try SelectionOutputPlan.paths(entries: entries, selection: ["a/b", "a/b/sub"]), [0: "b/c.txt", 1: "b/sub/d.txt", 2: "b/empty"])
        XCTAssertThrowsError(try SelectionOutputPlan.paths(entries: [entry(0, "../bad")], selection: ["bad"]))
    }
    func testMappedSolidExtractionMatchesOriginalHashes() async throws {
        let fixture = try XCTUnwrap(Bundle(for: EngineTests.self).url(forResource: "test_read_format_rar5_multiple_files_solid.rar", withExtension: nil))
        let engine = UnRAREngine(); let entries = try await engine.list(url: fixture, password: nil)
        let files = entries.filter { !$0.isDirectory && !$0.redirected }
        let selected = Array(files.suffix(2)); XCTAssertEqual(selected.count, 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original"), mapped = root.appendingPathComponent("mapped")
        let indexes = IndexSet(selected.map(\.id))
        _ = try await engine.extract(url: fixture, password: nil, options: ExtractionOptions(destination: original, indexes: indexes)) { _ in }
        let paths = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, "renamed-\($0.id).bin") })
        _ = try await engine.extract(url: fixture, password: nil, options: ExtractionOptions(destination: mapped, indexes: indexes, outputPaths: paths)) { _ in }
        for entry in selected {
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: original.appendingPathComponent(entry.path))), SHA256.hash(data: try Data(contentsOf: mapped.appendingPathComponent(paths[entry.id]!))))
        }
        var unsafe = paths; unsafe[selected[0].id] = "../escape"
        do { _ = try await engine.extract(url: fixture, password: nil, options: ExtractionOptions(destination: mapped, indexes: indexes, outputPaths: unsafe)) { _ in }; XCTFail() }
        catch { XCTAssertEqual((error as? ArchiveFailure)?.code, 12) }
        let duplicate = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, "same") })
        do { _ = try await engine.extract(url: fixture, password: nil, options: ExtractionOptions(destination: mapped, indexes: indexes, outputPaths: duplicate)) { _ in }; XCTFail() }
        catch { XCTAssertEqual((error as? ArchiveFailure)?.code, 18) }
    }
}

private actor CountingDragEngine: ArchiveEngine {
    var calls = 0
    var failureCode: Int?
    init(failureCode: Int? = nil) { self.failureCode = failureCode }
    func list(url: URL, password: String?, dictionaryLimit: UInt64) async throws -> [ArchiveEntry] { [] }
    func extract(url: URL, password: String?, options: ExtractionOptions, progress: @escaping @Sendable (ArchiveProgress) -> Void) async throws -> ExtractionResult {
        calls += 1
        if let failureCode { throw ArchiveFailure(NSError(domain: URErrorDomain, code: failureCode, userInfo: ["required": NSNumber(value: UInt64(2) << 30)])) }
        for path in options.outputPaths?.values ?? Dictionary<Int, String>().values {
            let target = options.destination.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: target)
        }
        return ExtractionResult(completed: options.indexes?.count ?? 0, skipped: 0)
    }
}

@MainActor final class DragSessionTests: XCTestCase {
    func model() -> ArchiveBrowserModel {
        let model = ArchiveBrowserModel(); model.archiveURL = URL(fileURLWithPath: "/tmp/test.rar"); model.state = .loaded
        model.entries = (0..<2).map { index in let raw = UREntry(); raw.index = index; raw.path = "folder/file\(index).txt"; return ArchiveEntry(raw) }
        model.current = ["folder"]
        return model
    }
    func testMultiplePromisesShareExtractionAndHonorFinderNames() async throws {
        let model = model(); let engine = CountingDragEngine()
        let roots = model.children
        let session = try DragExportSession(model: model, roots: roots, password: nil, engine: engine)
        model.dragExport = session; model.state = .extracting
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let callbacks = expectation(description: "all promises complete"); callbacks.expectedFulfillmentCount = 2; callbacks.assertForOverFulfill = true
        for (index, root) in roots.enumerated() {
            session.receive(root: root, url: destination.appendingPathComponent("finder-\(index).txt")) { error in XCTAssertNil(error); callbacks.fulfill() }
        }
        await fulfillment(of: [callbacks], timeout: 10)
        let calls = await engine.calls; XCTAssertEqual(calls, 1)
        XCTAssertNil(model.dragExport)
        for index in 0..<2 { XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("finder-\(index).txt").path)) }
    }
    func testNativePromiseDelegatesCompleteAndHonorDestinationURLs() async throws {
        let model = model(); let engine = CountingDragEngine(); let roots = model.children
        let session = try DragExportSession(model: model, roots: roots, password: nil, engine: engine)
        model.activateDragExport(session)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }
        let received = expectation(description: "native promise delegates"); received.expectedFulfillmentCount = 2; received.assertForOverFulfill = true
        for root in roots {
            let provider = try XCTUnwrap(session.provider(for: root))
            let delegate = try XCTUnwrap(provider.delegate)
            XCTAssertEqual(delegate.filePromiseProvider(provider, fileNameForType: provider.fileType), root.name)
            let target = destination.appendingPathComponent(root.name)
            delegate.filePromiseProvider(provider, writePromiseTo: target) { error in
                XCTAssertNil(error)
                XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
                received.fulfill()
            }
        }
        await fulfillment(of: [received], timeout: 10)
        let calls = await engine.calls; XCTAssertEqual(calls, 1)
        XCTAssertEqual(model.dragDestination?.path, destination.path)
    }
    func testMultiplePromisesWaitForAllFinderURLsBeforeExtractingOnce() async throws {
        let model = model(); let engine = CountingDragEngine(); let roots = model.children
        let session = try DragExportSession(model: model, roots: roots, password: nil, engine: engine)
        model.activateDragExport(session)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let callbacks = expectation(description: "all Finder promises complete"); callbacks.expectedFulfillmentCount = 2
        session.receive(root: roots[0], url: destination.appendingPathComponent("first-renamed.txt")) { error in
            XCTAssertNil(error); callbacks.fulfill()
        }
        try await Task.sleep(for: .milliseconds(30))
        let callsBeforeAllURLs = await engine.calls
        XCTAssertEqual(callsBeforeAllURLs, 0)
        session.receive(root: roots[1], url: destination.appendingPathComponent("second-renamed.txt")) { error in
            XCTAssertNil(error); callbacks.fulfill()
        }
        await fulfillment(of: [callbacks], timeout: 5)
        let finalCalls = await engine.calls
        XCTAssertEqual(finalCalls, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("first-renamed.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("second-renamed.txt").path))
    }
    func testPreparingDragDoesNotLockBrowser() throws {
        let model = model()
        let session = try XCTUnwrap(model.beginDrag(items: model.children))
        XCTAssertFalse(model.busy); XCTAssertNil(model.dragExport)
        session.cancel()
        XCTAssertEqual(model.state, .loaded)
    }
    func testCancelledDragDoesNotExtract() async throws {
        let model = model(); let engine = CountingDragEngine()
        let session = try DragExportSession(model: model, roots: model.children, password: nil, engine: engine)
        model.dragExport = session; session.dragEnded(operation: [])
        let calls = await engine.calls; XCTAssertEqual(calls, 0); XCTAssertNil(model.dragExport)
    }
    func testDismissingPasswordAndDictionaryEndsPromises() async throws {
        for code in [3, 9] {
            let model = model(); let engine = CountingDragEngine(failureCode: code); let roots = model.children
            let session = try DragExportSession(model: model, roots: roots, password: nil, engine: engine)
            model.dragExport = session; model.state = .extracting
            let callbacks = expectation(description: "cancelled promises \(code)"); callbacks.expectedFulfillmentCount = 2; callbacks.assertForOverFulfill = true
            for root in roots { session.receive(root: root, url: URL(fileURLWithPath: "/tmp/\(root.name)")) { error in XCTAssertNotNil(error); callbacks.fulfill() } }
            for _ in 0..<100 where model.dialog == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.dialog, code == 3 ? .password : .dictionary)
            model.dismissDialog()
            await fulfillment(of: [callbacks], timeout: 5)
            XCTAssertNil(model.dragExport)
        }
    }
}
