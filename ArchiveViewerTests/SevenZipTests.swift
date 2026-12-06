import XCTest
import CryptoKit
import Darwin
@testable import ArchiveViewer

final class SevenZipTests: XCTestCase {
    private let limit: UInt64 = 1 << 30

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: SevenZipTests.self).url(forResource: name, withExtension: nil))
    }

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func list(_ name: String, password: String? = nil, limit: UInt64 = 1 << 30,
                      token: SZCancellation = SZCancellation()) throws -> [SZEntry] {
        try SevenZipBridge.listURL(fixture(name), password: password, dictionaryLimit: limit, cancellation: token)
    }

    @discardableResult private func extract(_ name: String, to destination: URL, indexes: IndexSet? = nil,
                                            paths: [NSNumber: String]? = nil, password: String? = nil,
                                            policy: Int = 0, limit: UInt64 = 1 << 30,
                                            token: SZCancellation = SZCancellation(),
                                            progress: @escaping (SZProgress) -> Void = { _ in }) throws -> SZResult {
        try SevenZipBridge.extractURL(fixture(name), destination: destination, indexes: indexes,
                                      outputPaths: paths, password: password, overwrite: policy,
                                      dictionaryLimit: limit, cancellation: token, progress: progress)
    }

    private func assertCode(_ expected: Int, _ body: () throws -> Void,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual((error as NSError).domain, SZErrorDomain, file: file, line: line)
            XCTAssertEqual((error as NSError).code, expected, "\(error)", file: file, line: line)
        }
    }

    private func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    func testLinkedVersionArchiveRoutingAndDefaultDestination() throws {
        XCTAssertEqual(SevenZipBridge.version(), "26.03")
        for name in ["test.7z", "test.7Z.001", "test.7z.002"] {
            XCTAssertEqual(ArchiveKind.detect(URL(fileURLWithPath: "/tmp/\(name)")), .sevenZip)
        }
        XCTAssertNil(ArchiveKind.detect(URL(fileURLWithPath: "/tmp/not-an-archive.001")))
        XCTAssertEqual(ExtractionDestinationResolver.stem(URL(fileURLWithPath: "/tmp/name.7z.002")), "name")
        XCTAssertEqual(ExtractionDestinationResolver.stem(URL(fileURLWithPath: "/tmp/name.7z")), "name")
    }

    func testOrdinaryAndEmptyArchiveListingAndHash() throws {
        XCTAssertTrue(try list("test_read_format_7zip_empty_archive.7z").isEmpty)
        let entries = try list("test_read_format_7zip_lzma2.7z")
        XCTAssertEqual(entries.map(\.index), [0])
        XCTAssertEqual(entries.map(\.path), ["file1"])
        XCTAssertEqual(entries[0].unpackedSize, 2844)
        let destination = try temporary()
        XCTAssertEqual(try extract("test_read_format_7zip_lzma2.7z", to: destination).completedFiles, 1)
        XCTAssertEqual(try digest(destination.appendingPathComponent("file1")),
                       "ea4bf20fca5f07682e1f15e766509ead7ff97c17ae51f33f226da7194c68fca2")
    }

    func testSupportedCodecsAndUnsupportedMethodError() throws {
        let examples: [(archive: String, file: String, hash: String)] = [
            ("test_read_format_7zip_bzip2.7z", "file1", "ea4bf20fca5f07682e1f15e766509ead7ff97c17ae51f33f226da7194c68fca2"),
            ("test_read_format_7zip_deflate.7z", "file1", "ea4bf20fca5f07682e1f15e766509ead7ff97c17ae51f33f226da7194c68fca2"),
            ("test_read_format_7zip_ppmd.7z", "ppmd_test.txt", "e587c5d5bdacd7376e5bccbbbd22cd971f4e51cee60a0ffc9737a596d3792136"),
            ("test_read_format_7zip_bcj2_lzma2_1.7z", "x86exe", "9f24006793ce80bfb91dd66d8f65a3241cfc2c24155ec9073856cd450ae46088")
        ]
        for example in examples {
            let destination = try temporary()
            XCTAssertEqual(try extract(example.archive, to: destination).completedFiles, 1, example.archive)
            XCTAssertEqual(try digest(destination.appendingPathComponent(example.file)), example.hash, example.archive)
        }
        let unsupported = "test_read_format_7zip_zstd.7z"
        XCTAssertEqual(try list(unsupported).count, 5)
        let destination = try temporary()
        assertCode(17) { try extract(unsupported, to: destination) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("dir1/file1").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("file2").path))
    }

    func testSolidSelectionAndMappedOutput() throws {
        let name = "test_read_format_7zip_extract_second.7z"
        let entries = try list(name)
        XCTAssertEqual(entries.map(\.path), ["first.txt", "second.txt"])
        let destination = try temporary()
        var phases = Set<String>()
        XCTAssertEqual(try extract(name, to: destination, indexes: IndexSet(integer: 1),
                                   paths: [1: "renamed/second.txt"]) { phases.insert($0.phase) }.completedFiles, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("first.txt").path))
        XCTAssertEqual(try digest(destination.appendingPathComponent("renamed/second.txt")),
                       "2f7ad35a3c993ddb4d4f840a49b003d7e1567376fd561533a8d3eb8702afff0c")
        XCTAssertTrue(phases.contains("dependency"))

        let all = try temporary()
        XCTAssertEqual(try extract(name, to: all).completedFiles, 2)
        XCTAssertEqual(try digest(all.appendingPathComponent("first.txt")),
                       "d2c5233d72afaac1e5df11efd7af6b45584ae8f91c2838e8289ab17a6c40818b")
        XCTAssertEqual(try digest(all.appendingPathComponent("second.txt")),
                       "2f7ad35a3c993ddb4d4f840a49b003d7e1567376fd561533a8d3eb8702afff0c")
    }

    func testNestedDirectoryImplicitParentAndArchiveLink() throws {
        let name = "test_read_format_7zip_copy_2.7z"
        let entries = try list(name).map(ArchiveEntry.init)
        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(entries[0].path, "dir1/file1")
        XCTAssertTrue(entries[4].isDirectory)
        let children = ArchiveTree.children(entries.filter { !$0.isDirectory }, at: [])
        XCTAssertTrue(children.contains { $0.name == "dir1" && $0.isDirectory })
        let selected = ArchiveTree.selection(entries, paths: ["dir1", "dir1/file1"])
        XCTAssertEqual(selected, IndexSet([0, 4]))
        let mapped = try SelectionOutputPlan.paths(entries: entries, selection: ["dir1", "dir1/file1"])
        XCTAssertEqual(mapped, [0: "dir1/file1", 4: "dir1"])
        let destination = try temporary()
        XCTAssertEqual(try extract(name, to: destination, indexes: selected).completedFiles, 1)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("dir1/file1"), encoding: .utf8), "aaaaaaaaaaaa\n")

        let links = try list("test_read_format_7zip_symbolic_name.7z")
        XCTAssertEqual(links.map(\.path), ["file1", "symlinkfile"])
        XCTAssertTrue(links[1].isRedirected)
        let rejected = try temporary()
        assertCode(14) { try extract("test_read_format_7zip_symbolic_name.7z", to: rejected) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: rejected.path).isEmpty)
    }

    func testUnicodeNamesAndEmptyDirectory() throws {
        let name = "archiveviewer-unicode.7z"
        let entries = try list(name).map(ArchiveEntry.init)
        XCTAssertEqual(entries.map(\.path), ["资料", "资料/子目录", "资料/空目录", "资料/子目录/说明 📄.txt"])
        XCTAssertTrue(entries[2].isDirectory)
        let destination = try temporary()
        let indexes = ArchiveTree.selection(entries, paths: ["资料/子目录", "资料/空目录"])
        XCTAssertEqual(indexes, IndexSet([1, 2, 3]))
        XCTAssertEqual(try extract(name, to: destination, indexes: indexes).completedFiles, 1)
        XCTAssertEqual(try digest(destination.appendingPathComponent("资料/子目录/说明 📄.txt")),
                       "d58a75bcf709ff78f6737818bc117f50fb1c449f7524335290b3d7859642e930")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("资料/空目录").path,
                                                       isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    @MainActor func testFilePromisesUseSevenZipEngineForTwoSelectedFiles() async throws {
        let archive = try fixture("test_read_format_7zip_extract_second.7z")
        let model = ArchiveBrowserModel()
        model.archiveURL = archive
        model.archiveKind = .sevenZip
        model.entries = try list("test_read_format_7zip_extract_second.7z").map(ArchiveEntry.init)
        model.state = .loaded
        let roots = model.children
        XCTAssertEqual(roots.count, 2)
        let session = try DragExportSession(model: model, roots: roots, password: nil, engine: SevenZipEngine())
        model.activateDragExport(session)
        let destination = try temporary()
        let callbacks = expectation(description: "both 7z file promises finish")
        callbacks.expectedFulfillmentCount = 2
        callbacks.assertForOverFulfill = true
        for root in roots {
            session.receive(root: root, url: destination.appendingPathComponent(root.name)) { error in
                XCTAssertNil(error)
                callbacks.fulfill()
            }
        }
        await fulfillment(of: [callbacks], timeout: 10)
        XCTAssertEqual(try digest(destination.appendingPathComponent("first.txt")),
                       "d2c5233d72afaac1e5df11efd7af6b45584ae8f91c2838e8289ab17a6c40818b")
        XCTAssertEqual(try digest(destination.appendingPathComponent("second.txt")),
                       "2f7ad35a3c993ddb4d4f840a49b003d7e1567376fd561533a8d3eb8702afff0c")
        XCTAssertNil(model.dragExport)
    }

    func testEncryptedDataAndHeaders() throws {
        let dataName = "test_read_format_7zip_encryption.7z"
        let entries = try list(dataName)
        XCTAssertEqual(entries.map(\.path), ["bar.txt"])
        XCTAssertTrue(entries[0].isEncrypted)
        assertCode(3) { try extract(dataName, to: temporary()) }
        // The official decoder returns a data/CRC error for a wrong data password;
        // that result is ambiguous with archive damage and must not be labelled certain.
        assertCode(2) { try extract(dataName, to: temporary(), password: "incorrect") }
        let dataDestination = try temporary()
        try extract(dataName, to: dataDestination, password: "12345678")
        XCTAssertEqual(try digest(dataDestination.appendingPathComponent("bar.txt")),
                       "b5bb9d8014a0f9b1d61e21e796d78dccdf1352f23cd32812f4850b878ae4944c")

        let headerName = "test_read_format_7zip_encryption_header.7z"
        assertCode(3) { _ = try list(headerName) }
        assertCode(2) { _ = try list(headerName, password: "incorrect") }
        XCTAssertEqual(try list(headerName, password: "12345678").map(\.path), ["bar.txt"])
        let headerDestination = try temporary()
        try extract(headerName, to: headerDestination, password: "12345678")
        XCTAssertEqual(try digest(headerDestination.appendingPathComponent("bar.txt")),
                       "b5bb9d8014a0f9b1d61e21e796d78dccdf1352f23cd32812f4850b878ae4944c")
    }

    func testSplitArchiveFromSecondVolumeAndGap() throws {
        let data = try Data(contentsOf: fixture("test_read_format_7zip_extract_second.7z"))
        let folder = try temporary()
        for (number, start) in stride(from: 0, to: data.count, by: 90).enumerated() {
            let volume = folder.appendingPathComponent(String(format: "solid.7z.%03d", number + 1))
            try Data(data[start..<min(start + 90, data.count)]).write(to: volume)
        }
        let second = folder.appendingPathComponent("solid.7z.002")
        XCTAssertEqual(ExtractionDestinationResolver.firstSevenZipVolume(second).lastPathComponent, "solid.7z.001")
        XCTAssertEqual(try SevenZipBridge.listURL(second, password: nil, dictionaryLimit: limit,
                                                   cancellation: SZCancellation()).count, 2)
        let destination = try temporary()
        let result = try SevenZipBridge.extractURL(second, destination: destination, indexes: nil,
                                                    outputPaths: nil, password: nil, overwrite: 0,
                                                    dictionaryLimit: limit, cancellation: SZCancellation()) { _ in }
        XCTAssertEqual(result.completedFiles, 2)
        XCTAssertEqual(try digest(destination.appendingPathComponent("second.txt")),
                       "2f7ad35a3c993ddb4d4f840a49b003d7e1567376fd561533a8d3eb8702afff0c")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("solid.7z.003"))
        assertCode(10) {
            _ = try SevenZipBridge.listURL(second, password: nil, dictionaryLimit: limit,
                                           cancellation: SZCancellation())
        }
    }

    func testSplitSymlinkVolumeClosesEarlierDescriptors() throws {
        let folder = try temporary()
        let source = try fixture("test_read_format_7zip_extract_second.7z")
        let data = try Data(contentsOf: source)
        try Data(data.prefix(90)).write(to: folder.appendingPathComponent("solid.7z.001"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("solid.7z.002"), withDestinationURL: source)

        func descriptorCount() -> Int {
            (0..<4096).reduce(0) { count, number in
                count + (fcntl(Int32(number), F_GETFD) >= 0 ? 1 : 0)
            }
        }
        let before = descriptorCount()
        for _ in 0..<32 {
            assertCode(12) {
                _ = try SevenZipBridge.listURL(folder.appendingPathComponent("solid.7z.001"),
                                               password: nil, dictionaryLimit: limit,
                                               cancellation: SZCancellation())
            }
        }
        XCTAssertLessThanOrEqual(descriptorCount(), before + 2)
    }

    func testSafeOutputConflictAndCancellation() throws {
        let name = "test_read_format_7zip_extract_second.7z"
        let destination = try temporary()
        assertCode(12) { try extract(name, to: destination, indexes: IndexSet(integer: 1), paths: [1: "../escape"]) }
        assertCode(18) { try extract(name, to: destination, paths: [0: "Same", 1: "same"]) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)

        let outside = try temporary().appendingPathComponent("outside.txt")
        try Data("keep".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: destination.appendingPathComponent("second.txt"), withDestinationURL: outside)
        assertCode(12) { try extract(name, to: destination, indexes: IndexSet(integer: 1), policy: 1) }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "keep")
        try FileManager.default.removeItem(at: destination.appendingPathComponent("second.txt"))

        try Data("old".utf8).write(to: destination.appendingPathComponent("second.txt"))
        assertCode(13) { try extract(name, to: destination, indexes: IndexSet(integer: 1)) }
        XCTAssertEqual(try extract(name, to: destination, indexes: IndexSet(integer: 1), policy: 2).skippedFiles, 1)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("second.txt"), encoding: .utf8), "old")
        XCTAssertEqual(try extract(name, to: destination, indexes: IndexSet(integer: 1), policy: 1).completedFiles, 1)

        let token = SZCancellation(); token.cancel()
        assertCode(11) { _ = try list(name, token: token) }
        let cancelling = SZCancellation(); let cancelledDestination = try temporary()
        assertCode(11) {
            try extract(name, to: cancelledDestination, token: cancelling) { value in
                if value.processedBytes > 0 { cancelling.cancel() }
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: cancelledDestination.path).isEmpty)
    }

    func testDictionaryGuardAndAsyncEngine() async throws {
        let name = "test_read_format_7zip_lzma2.7z"
        let destination = try temporary()
        assertCode(9) { try extract(name, to: destination, limit: 1) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        let engine = SevenZipEngine()
        let entries = try await engine.list(url: fixture(name), password: nil)
        XCTAssertEqual(entries.count, 1)
        let result = try await engine.extract(url: fixture(name), password: nil,
                                              options: ExtractionOptions(destination: destination, indexes: nil)) { _ in }
        XCTAssertEqual(result.completed, 1)
    }

    func testCorruptDataDoesNotPublishAndInvalidArchive() throws {
        var bytes = try Data(contentsOf: fixture("test_read_format_7zip_lzma2.7z"))
        bytes[50] ^= 1
        let folder = try temporary()
        let damaged = folder.appendingPathComponent("damaged.7z")
        try bytes.write(to: damaged)
        let destination = try temporary()
        assertCode(2) {
            _ = try SevenZipBridge.extractURL(damaged, destination: destination, indexes: nil,
                                                outputPaths: nil, password: nil, overwrite: 0,
                                                dictionaryLimit: limit, cancellation: SZCancellation()) { _ in }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        let invalid = folder.appendingPathComponent("invalid.7z")
        try Data("invalid".utf8).write(to: invalid)
        assertCode(2) {
            _ = try SevenZipBridge.listURL(invalid, password: nil, dictionaryLimit: limit,
                                           cancellation: SZCancellation())
        }
    }
}
