import XCTest
import CryptoKit
@testable import ArchiveViewer
final class EngineTests: XCTestCase {
    func fixture(_ name: String) throws -> URL {
        let url = try XCTUnwrap(Bundle(for: EngineTests.self).url(forResource: name, withExtension: nil))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), name)
        return url
    }
    func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func testLinkedLibraryVersion() { XCTAssertEqual(URBridge.apiVersion(), 10) }
    func testLargeSizes() {
        for size: UInt64 in [4 << 30, (10 << 30) + 123, (50 << 30) + 987] {
            XCTAssertEqual(URBridge.combineLow(UInt32(truncatingIfNeeded: size), high: UInt32(size >> 32)), size)
        }
    }
    func testUnsafePaths() throws {
        for path in ["../escape", "/absolute", "a/../../b", "C:\\evil", "\\\\host\\share", "a/./b", "a\u{0}b"] { XCTAssertThrowsError(try URBridge.validatedComponents(path), path) }
        XCTAssertEqual(try URBridge.validatedComponents("测试 文件 📁/日本語 & ' \".txt"), ["测试 文件 📁", "日本語 & ' \".txt"])
    }
    func testMetadata() throws {
        for name in ["test_read_format_rar.rar", "test_read_format_rar_unicode.rar", "test_read_format_rar5_unicode.rar", "test_read_format_rar5_compressed.rar", "test_read_format_rar5_multiple_files_solid.rar", "test_rar_multivolume_multiple_files.part1.rar", "test_read_format_rar5_multiarchive_solid.part01.rar"] {
            let entries = try URBridge.listURL(fixture(name), password: nil, cancellation: URCancellation())
            XCTAssertFalse(entries.isEmpty, name)
            print("FIXTURE \(name): \(entries.map { "\($0.index):\($0.path):\($0.unpackedSize)" })")
        }
    }
    func testCancellation() throws {
        let token = URCancellation(); token.cancel()
        XCTAssertThrowsError(try URBridge.listURL(fixture("test_read_format_rar5_compressed.rar"), password: nil, cancellation: token)) { XCTAssertEqual(($0 as NSError).code, 11) }
    }
    func testCompressedExtraction() throws {
        let destination = try temporary()
        let result = try URBridge.extractURL(fixture("test_read_format_rar5_compressed.rar"), destination: destination, indexes: nil, password: nil, overwrite: 0, dictionaryLimit: 1 << 30, cancellation: URCancellation()) { _ in }
        XCTAssertEqual(result.completedFiles, 1)
        let data = try Data(contentsOf: destination.appendingPathComponent("test.bin"))
        XCTAssertEqual(data.count, 1200)
        print("HASH test.bin \(SHA256.hash(data: data))")
    }
}

extension EngineTests {
    @discardableResult
    func extract(_ name: String, to destination: URL, indexes: IndexSet? = nil, password: String? = nil, policy: Int = 0, limit: UInt64 = 1 << 30, token: URCancellation = URCancellation(), progress: @escaping (URProgress) -> Void = { _ in }) throws -> URResult {
        try URBridge.extractURL(fixture(name), destination: destination, indexes: indexes, password: password, overwrite: policy, dictionaryLimit: limit, cancellation: token, progress: progress)
    }
    func assertCode(_ code: Int, _ block: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try block(), file: file, line: line) { error in
            XCTAssertEqual((error as NSError).domain, URErrorDomain, file: file, line: line)
            XCTAssertEqual((error as NSError).code, code, "\(error)", file: file, line: line)
        }
    }
    func expectedData(magic: Int, size: Int) -> Data {
        var data = Data()
        for k in 1...(size / 4) { var value = UInt32(max(0, k*k - 3*k + 1 + magic)).littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        return data
    }
    func testExtractedHashMatchesIndependentOracle() throws {
        let dir = try temporary(); try extract("test_read_format_rar5_compressed.rar", to: dir)
        let data = try Data(contentsOf: dir.appendingPathComponent("test.bin"))
        XCTAssertEqual(SHA256.hash(data: data), SHA256.hash(data: expectedData(magic: 0, size: 1200)))
    }
    func testSolidSelectedUsesDependencies() throws {
        let dir = try temporary(); var phases = Set<String>()
        try extract("test_read_format_rar5_multiple_files_solid.rar", to: dir, indexes: IndexSet(integer: 3)) { phases.insert($0.phase) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["test4.bin"])
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("test4.bin")), expectedData(magic: 4, size: 4096))
        XCTAssertTrue(phases.contains("dependency"))
    }
    func testPasswordsAndEncryptedHeaders() throws {
        for format in ["rar4", "rar5"] {
            let name = "test_read_format_\(format)_encrypted_filenames.rar"
            assertCode(3) { _ = try URBridge.listURL(fixture(name), password: nil, cancellation: URCancellation()) }
            assertCode(format == "rar4" ? 2 : 4) { _ = try URBridge.listURL(fixture(name), password: "incorrect", cancellation: URCancellation()) }
            let entries = try URBridge.listURL(fixture(name), password: "password", cancellation: URCancellation())
            XCTAssertEqual(entries.count, 4)
            let dir = try temporary(); try extract(name, to: dir, password: "password")
            XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("a.txt"), encoding: .utf8), "This is from a.txt")
        }
    }
    func testDataPasswordAndWrongPassword() throws {
        let name = "test_read_format_rar5_encrypted.rar"
        let dir = try temporary()
        assertCode(3) { try extract(name, to: dir, indexes: IndexSet(integer: 1)) }
        assertCode(4) { try extract(name, to: dir, indexes: IndexSet(integer: 1), password: "incorrect") }
        try extract(name, to: dir, indexes: IndexSet(integer: 1), password: "password")
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("b.txt")).count, 18)
    }
    func testMultiVolumeExtraction() throws {
        let dir = try temporary()
        let result = try extract("test_read_format_rar5_multiarchive_solid.part01.rar", to: dir)
        XCTAssertEqual(result.completedFiles, 9)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("test4.bin")), expectedData(magic: 4, size: 4096))
        let old = try temporary(); let oldResult = try extract("test_rar_multivolume_multiple_files.part1.rar", to: old)
        XCTAssertEqual(oldResult.completedFiles, 2)
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("LibarchiveAddingTest.html")).count, 20111)
    }
    func testMissingVolume() throws {
        let dir = try temporary(); let first = try fixture("test_read_format_rar5_multiarchive_solid.part01.rar")
        let isolated = dir.appendingPathComponent(first.lastPathComponent); try FileManager.default.copyItem(at: first, to: isolated)
        assertCode(10) { _ = try URBridge.listURL(isolated, password: nil, cancellation: URCancellation()) }
    }
    func testOverwritePolicies() throws {
        let dir = try temporary(); let file = dir.appendingPathComponent("test.bin"); let original = Data("KEEP".utf8); try original.write(to: file)
        assertCode(13) { try extract("test_read_format_rar5_compressed.rar", to: dir) }
        XCTAssertEqual(try Data(contentsOf: file), original)
        let skipped = try extract("test_read_format_rar5_compressed.rar", to: dir, policy: 2)
        XCTAssertEqual(skipped.skippedFiles, 1); XCTAssertEqual(try Data(contentsOf: file), original)
        try extract("test_read_format_rar5_compressed.rar", to: dir, policy: 1)
        XCTAssertEqual(try Data(contentsOf: file), expectedData(magic: 0, size: 1200))
    }
    func testSymlinkDestinationRejected() throws {
        let dir = try temporary(); let outside = try temporary(); let sentinel = outside.appendingPathComponent("keep"); try Data("SAFE".utf8).write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("test.bin"), withDestinationURL: sentinel)
        assertCode(12) { try extract("test_read_format_rar5_compressed.rar", to: dir, policy: 1) }
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("SAFE".utf8))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("testdir"), withDestinationURL: outside)
        assertCode(12) { try extract("test_read_format_rar.rar", to: dir, indexes: IndexSet(integer: 2)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("test.txt").path))
    }
    func testArchiveLinksRejected() throws {
        for name in ["test_read_format_rar5_symlink.rar", "test_read_format_rar5_hardlink.rar", "test_read_format_rar.rar"] {
            let dir = try temporary(); assertCode(14) { try extract(name, to: dir) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }
    func testUnicodeExtraction() throws {
        let dir = try temporary(); try extract("test_read_format_rar_unicode.rar", to: dir, indexes: IndexSet([0, 1, 2, 3, 5]))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("表だよ/漢字長いファイル名long-filename-in-漢字.txt")).count, 5)
        let emoji = try temporary(); try extract("test_read_format_rar5_unicode.rar", to: emoji, indexes: IndexSet(integer: 0))
        XCTAssertEqual(try Data(contentsOf: emoji.appendingPathComponent("👋🌎.txt")).count, 13)
    }
    func testDictionaryPrevention() throws {
        let dir = try temporary()
        assertCode(9) { try extract("test_read_format_rar5_compressed.rar", to: dir, limit: 1) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
    func testCancelDuringDataCallbackCleansPartialFile() throws {
        let dir = try temporary(); let token = URCancellation()
        assertCode(11) {
            try extract("test_read_format_rar5_compressed.rar", to: dir, token: token) { p in if p.phase == "publish" || p.processedBytes > 0 { token.cancel() } }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
    func testCancelledSolidDependency() throws {
        let dir = try temporary(); let token = URCancellation()
        assertCode(11) {
            try extract("test_read_format_rar5_multiple_files_solid.rar", to: dir, indexes: IndexSet(integer: 3), token: token) { p in if p.phase == "dependency" { token.cancel() } }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
    func testPermissionError() throws {
        let dir = try temporary(); try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        assertCode(7) { try extract("test_read_format_rar5_compressed.rar", to: dir) }
    }
    func testInvalidArchive() throws {
        let dir = try temporary(); let url = dir.appendingPathComponent("invalid.rar"); try Data("not a rar".utf8).write(to: url)
        assertCode(1) { _ = try URBridge.listURL(url, password: nil, cancellation: URCancellation()) }
    }
    func testTreeAndOverlappingSelection() throws {
        let entries = try URBridge.listURL(fixture("test_read_format_rar_unicode.rar"), password: nil, cancellation: URCancellation()).map(ArchiveEntry.init)
        XCTAssertEqual(ArchiveTree.children(entries, at: []).count, 2)
        let selected = ArchiveTree.selection(entries, paths: ["表だよ", "表だよ/新しいフォルダ"])
        XCTAssertEqual(selected, IndexSet(0...4))
        let synthetic = entries.filter { !$0.isDirectory }
        XCTAssertTrue(ArchiveTree.children(synthetic, at: []).contains { $0.name == "表だよ" && $0.isDirectory })
    }
    func testTreeSortsEachColumnInBothDirections() {
        func entry(_ path: String, size: UInt64, packed: UInt64?, modified: TimeInterval?, directory: Bool = false) -> ArchiveEntry {
            let raw = UREntry()
            raw.path = path
            raw.unpackedSize = size
            raw.packedSize = packed ?? 0
            raw.split = packed == nil
            raw.directory = directory
            raw.modificationDate = modified.map { Date(timeIntervalSince1970: $0) }
            return ArchiveEntry(raw)
        }

        let entries = [
            entry("file11", size: 100, packed: 4, modified: 20),
            entry("folder10", size: 8, packed: 2, modified: 30, directory: true),
            entry("file3", size: 7, packed: nil, modified: nil),
            entry("folder2/child", size: 10, packed: 5, modified: 5),
            entry("file20", size: 10, packed: 4, modified: 10),
            entry("file2", size: 100, packed: 7, modified: 20),
            entry("folder20", size: 3, packed: 1, modified: 10, directory: true),
            entry("file10", size: 0, packed: 0, modified: 30)
        ]
        let foldersByName = ["folder2", "folder10", "folder20"]

        func check(_ column: BrowserSort.Column, ascending: Bool, expected: [String], line: UInt = #line) {
            let sort = BrowserSort(column: column, ascending: ascending)
            XCTAssertEqual(ArchiveTree.children(entries, at: [], sort: sort).map(\.name), expected, line: line)
        }

        check(.name, ascending: true, expected: foldersByName + ["file2", "file3", "file10", "file11", "file20"])
        check(.name, ascending: false, expected: ["folder20", "folder10", "folder2", "file20", "file11", "file10", "file3", "file2"])
        check(.size, ascending: true, expected: foldersByName + ["file10", "file3", "file20", "file2", "file11"])
        check(.size, ascending: false, expected: foldersByName + ["file2", "file11", "file20", "file3", "file10"])
        check(.packed, ascending: true, expected: foldersByName + ["file10", "file11", "file20", "file2", "file3"])
        check(.packed, ascending: false, expected: foldersByName + ["file2", "file11", "file20", "file10", "file3"])
        check(.modified, ascending: true, expected: ["folder20", "folder10", "folder2", "file20", "file2", "file11", "file10", "file3"])
        check(.modified, ascending: false, expected: ["folder10", "folder20", "folder2", "file10", "file2", "file11", "file20", "file3"])
    }
    func testDefaultDestinationAndFirstVolume() throws {
        XCTAssertEqual(ExtractionDestinationResolver.stem(URL(fileURLWithPath: "/tmp/name.part01.rar")), "name")
        let first = try fixture("test_read_format_rar5_multiarchive_solid.part01.rar")
        let second = try fixture("test_read_format_rar5_multiarchive_solid.part02.rar")
        XCTAssertEqual(ExtractionDestinationResolver.firstVolume(second), first)
    }
    func testAsyncService() async throws {
        let entries = try await UnRAREngine().list(url: fixture("test_read_format_rar5_compressed.rar"), password: nil)
        XCTAssertEqual(entries.count, 1)
        let dir = try temporary()
        let result = try await UnRAREngine().extract(url: fixture("test_read_format_rar5_compressed.rar"), password: nil, options: ExtractionOptions(destination: dir, indexes: nil)) { _ in }
        XCTAssertEqual(result.completed, 1)
    }
}

extension EngineTests {
    // Mutate only existing RAR4 headers for negative tests, without a compressor.
    func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) } }
        return ~crc
    }
    func editedRAR4(names: [Int: String] = [:], corruptFirstData: Bool = false, empty: Bool = false) throws -> URL {
        var data = try Data(contentsOf: fixture("test_read_format_rar.rar"))
        func u16(_ offset: Int) -> Int { Int(data[offset]) | Int(data[offset+1]) << 8 }
        func u32(_ offset: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[offset+$1]) << (8*$1) } }
        var offset = 7; var index = 0
        let mainEnd = offset + u16(offset + 5)
        if empty {
            let crcPayload = Data([0x7b, 0, 0x40, 7, 0]); let crc = crc32(crcPayload)
            data = data.prefix(mainEnd) + Data([UInt8(truncatingIfNeeded: crc), UInt8(truncatingIfNeeded: crc >> 8)]) + crcPayload
        } else {
            while offset + 7 <= data.count {
                let type = data[offset + 2]; let headerSize = u16(offset + 5)
                if headerSize < 7 || offset + headerSize > data.count { break }
                let packed = type == 0x74 ? u32(offset + 7) : 0
                if type == 0x74 {
                    if let replacement = names[index] {
                        let length = u16(offset + 26); let start = offset + 32
                        let bytes = Array(replacement.utf8); XCTAssertEqual(bytes.count, length)
                        data.replaceSubrange(start..<(start+length), with: bytes)
                        let crc = crc32(data.subdata(in: (offset+2)..<(offset+headerSize)))
                        data[offset] = UInt8(truncatingIfNeeded: crc); data[offset+1] = UInt8(truncatingIfNeeded: crc >> 8)
                    }
                    if index == 0 && corruptFirstData { data[offset + headerSize] ^= 0xff }
                    index += 1
                }
                offset += headerSize + packed
            }
        }
        let url = try temporary().appendingPathComponent("mutation.rar"); try data.write(to: url); return url
    }
    func extractURL(_ source: URL, destination: URL, indexes: IndexSet? = nil, policy: Int = 0) throws {
        _ = try URBridge.extractURL(source, destination: destination, indexes: indexes, password: nil, overwrite: policy, dictionaryLimit: 1 << 30, cancellation: URCancellation()) { _ in }
    }
    func testEmptyArchive() throws {
        let entries = try URBridge.listURL(editedRAR4(empty: true), password: nil, cancellation: URCancellation())
        XCTAssertTrue(entries.isEmpty)
    }
    func testActualTraversalEntryRejected() throws {
        let source = try editedRAR4(names: [0: "../x.txt"]); let dir = try temporary()
        assertCode(12) { try extractURL(source, destination: dir, indexes: IndexSet(integer: 0)) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
    func testDuplicateAndCaseEquivalentEntriesRejected() throws {
        for name in ["test.txt////////", "TEST.TXT////////"] {
            let source = try editedRAR4(names: [2: name]); let dir = try temporary()
            assertCode(18) { try extractURL(source, destination: dir, indexes: IndexSet([0,2]), policy: 1) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }
    func testCorruptPayloadDoesNotPublish() throws {
        let source = try editedRAR4(corruptFirstData: true); let dir = try temporary()
        assertCode(2) { try extractURL(source, destination: dir, indexes: IndexSet(integer: 0)) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
    func testCannotReplaceOpenArchive() throws {
        let dir = try temporary(); let source = dir.appendingPathComponent("test.bin")
        let data = try Data(contentsOf: fixture("test_read_format_rar5_compressed.rar")); try data.write(to: source)
        assertCode(12) { try extractURL(source, destination: dir, policy: 1) }
        XCTAssertEqual(try Data(contentsOf: source), data)
    }
    func testCancellationRetainsCompletedFiles() throws {
        let dir = try temporary(); let token = URCancellation()
        do {
            try extract("test_read_format_rar5_multiple_files_solid.rar", to: dir, token: token) { if $0.completedFiles == 1 { token.cancel() } }
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual((error as NSError).code, 11)
            XCTAssertEqual((error as NSError).userInfo["completed"] as? Int, 1)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["test1.bin"])
    }
}

extension EngineTests {
    func testOptionalLargeStreaming() throws {
        let archive = URL(fileURLWithPath: "/private/tmp/archiveviewer-large.rar")
        guard FileManager.default.fileExists(atPath: archive.path) else { throw XCTSkip("Prepare the optional >10 GiB sparse STORE fixture using Scripts/GenerateLargeFixture.swift") }
        let expected: UInt64 = 10 * 1024 * 1024 * 1024 + 123
        let dir = try temporary(); var processed: UInt64 = 0
        let start = Date()
        let entries = try URBridge.listURL(archive, password: nil, cancellation: URCancellation()); XCTAssertEqual(entries.first?.unpackedSize, expected)
        let result = try URBridge.extractURL(archive, destination: dir, indexes: nil, password: nil, overwrite: 0, dictionaryLimit: 1 << 30, cancellation: URCancellation()) { processed = $0.processedBytes }
        XCTAssertEqual(result.completedFiles, 1); XCTAssertEqual(processed, expected)
        var extractionUsage = rusage(); getrusage(RUSAGE_SELF, &extractionUsage)
        print("LARGE_EXTRACTION peakRSS=\(extractionUsage.ru_maxrss)")
        let file = dir.appendingPathComponent("large.bin")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value, expected)
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        var actualHash = SHA256(); var expectedHash = SHA256()
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else { return false }
            actualHash.update(data: chunk); expectedHash.update(data: Data(repeating: 0, count: chunk.count)); return true
        }) {}
        XCTAssertEqual(actualHash.finalize(), expectedHash.finalize())
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        print("LARGE_VALIDATION bytes=\(expected) elapsed=\(Date().timeIntervalSince(start)) peakRSS=\(usage.ru_maxrss)")
    }
}
