import XCTest
import CryptoKit
import zlib
@testable import ArchiveViewer

final class ZIPTests: XCTestCase {
    func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: ZIPTests.self).url(forResource: name, withExtension: nil))
    }
    func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func assertCode(_ code: Int, _ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual(($0 as NSError).domain, ZPErrorDomain, file: file, line: line)
            XCTAssertEqual(($0 as NSError).code, code, file: file, line: line)
        }
    }
    @discardableResult
    func extract(_ name: String, to destination: URL, indexes: IndexSet? = nil,
                 paths: [NSNumber: String]? = nil, password: String? = nil,
                 policy: Int = 0, token: ZPCancellation = ZPCancellation(),
                 progress: @escaping (ZPProgress) -> Void = { _ in }) throws -> ZPResult {
        try ZIPBridge.extractURL(fixture(name), destination: destination, indexes: indexes,
                                 outputPaths: paths, password: password, overwrite: policy,
                                 dictionaryLimit: 1 << 30, cancellation: token, progress: progress)
    }

    func testLinkedVersionAndArchiveKind() {
        XCTAssertEqual(ZIPBridge.version(), "4.2.2")
        XCTAssertEqual(ArchiveKind.detect(URL(fileURLWithPath: "/tmp/a.ZIP")), .zip)
        XCTAssertEqual(ArchiveKind.detect(URL(fileURLWithPath: "/tmp/a.rar")), .rar)
        XCTAssertNil(ArchiveKind.detect(URL(fileURLWithPath: "/tmp/a.txt")))
    }

    func testStoreZIP64AndEmptyListing() throws {
        XCTAssertEqual(try ZIPBridge.listURL(fixture("storeonly.zip"), password: nil, cancellation: ZPCancellation()).count, 7)
        let zip64 = try ZIPBridge.listURL(fixture("zip64.zip"), password: nil, cancellation: ZPCancellation())
        XCTAssertEqual(zip64.count, 1)
        XCTAssertEqual(zip64[0].path, "foo")
        XCTAssertEqual(zip64[0].unpackedSize, 13)
        XCTAssertTrue(try ZIPBridge.listURL(fixture("tiny.zip"), password: nil, cancellation: ZPCancellation()).isEmpty)
    }

    func testFilenameEncodingAndUnicodePathValidation() throws {
        // Each B0 B0 pair is 啊 in GBK. The CP437 interpretation expands from 16 to 40 UTF-8 bytes.
        let legacyBytes = Data(repeating: 0xb0, count: 12) + Data(".txt".utf8)
        let gbkName = String(repeating: "啊", count: 6) + ".txt"
        let cp437Name = String(repeating: "\u{2591}", count: 12) + ".txt"
        let validExtra = unicodePathField(gbkName, original: legacyBytes)
        let staleExtra = unicodePathField(gbkName, original: Data("old.txt".utf8))
        let utf8Name = "现有名称.txt"
        let utf8Bytes = Data(utf8Name.utf8)
        let alternateExtra = unicodePathField("备用名称.txt", original: utf8Bytes)
        let payload = Data("ZIP filename test\n".utf8)
        let cases: [(label: String, filename: Data, flags: UInt16, extra: Data, expected: String)] = [
            ("GBK with Unicode Path", legacyBytes, 0, validExtra, gbkName),
            ("long CP437 name", legacyBytes, 0, Data(), cp437Name),
            ("stale filename CRC", legacyBytes, 0, staleExtra, cp437Name),
            ("truncated Unicode Path", legacyBytes, 0, Data(validExtra.dropLast()), cp437Name),
            ("explicit UTF-8", utf8Bytes, 0x0800, alternateExtra, utf8Name),
            ("unflagged UTF-8", utf8Bytes, 0, Data(), utf8Name)
        ]
        for test in cases {
            let directory = try temporary()
            let archive = directory.appendingPathComponent("filename.zip")
            let destination = directory.appendingPathComponent("extracted", isDirectory: true)
            try writeStoredZIP(filename: test.filename, flags: test.flags, extra: test.extra, payload: payload, to: archive)

            let entries = try ZIPBridge.listURL(archive, password: nil, cancellation: ZPCancellation())
            XCTAssertEqual(entries.map(\.path), [test.expected], test.label)
            let result = try ZIPBridge.extractURL(archive, destination: destination, indexes: nil, outputPaths: nil,
                password: nil, overwrite: 0, dictionaryLimit: 1 << 30, cancellation: ZPCancellation(), progress: { _ in })
            XCTAssertEqual(result.completedFiles, 1, test.label)
            let extracted = destination.appendingPathComponent(test.expected)
            XCTAssertEqual(try Data(contentsOf: extracted), payload, test.label)
        }
    }

    private func unicodePathField(_ name: String, original: Data) -> Data {
        let utf8 = Data(name.utf8)
        var field = Data()
        field.appendLittleEndian(UInt16(0x7075))
        field.appendLittleEndian(UInt16(5 + utf8.count))
        field.append(1)
        field.appendLittleEndian(checksum(original))
        field.append(utf8)
        return field
    }

    private func writeStoredZIP(filename: Data, flags: UInt16, extra: Data, payload: Data, to url: URL) throws {
        // The local and central headers share these fields for a single stored entry.
        var metadata = Data()
        metadata.appendLittleEndian(UInt16(20))
        metadata.appendLittleEndian(flags)
        metadata.appendLittleEndian(UInt16(0))
        metadata.appendLittleEndian(UInt16(0))
        metadata.appendLittleEndian(UInt16(0x0021)) // 1980-01-01 in DOS date format.
        metadata.appendLittleEndian(checksum(payload))
        metadata.appendLittleEndian(UInt32(payload.count))
        metadata.appendLittleEndian(UInt32(payload.count))
        metadata.appendLittleEndian(UInt16(filename.count))
        metadata.appendLittleEndian(UInt16(extra.count))

        var zip = Data()
        zip.appendLittleEndian(UInt32(0x04034b50))
        zip.append(metadata)
        zip.append(filename)
        zip.append(extra)
        zip.append(payload)

        let directoryOffset = UInt32(zip.count)
        zip.appendLittleEndian(UInt32(0x02014b50))
        zip.appendLittleEndian(UInt16(20))
        zip.append(metadata)
        zip.append(Data(count: 14)) // Empty comment, disk zero, no attributes, local offset zero.
        zip.append(filename)
        zip.append(extra)

        let directorySize = UInt32(zip.count) - directoryOffset
        zip.appendLittleEndian(UInt32(0x06054b50))
        zip.appendLittleEndian(UInt32(0)) // Disk number and central directory start disk.
        zip.appendLittleEndian(UInt16(1))
        zip.appendLittleEndian(UInt16(1))
        zip.appendLittleEndian(directorySize)
        zip.appendLittleEndian(directoryOffset)
        zip.appendLittleEndian(UInt16(0))
        try zip.write(to: url)
    }

    private func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
    }

    func testZIP64ExtractionAndMappedSelection() throws {
        let original = try temporary()
        let result = try extract("zip64.zip", to: original)
        XCTAssertEqual(result.completedFiles, 1)
        let expected = try Data(contentsOf: original.appendingPathComponent("foo"))
        XCTAssertEqual(expected.count, 13)

        let mapped = try temporary()
        let mappedResult = try extract("zip64.zip", to: mapped, indexes: IndexSet(integer: 0), paths: [0: "renamed/foo.txt"])
        XCTAssertEqual(mappedResult.completedFiles, 1)
        let actual = try Data(contentsOf: mapped.appendingPathComponent("renamed/foo.txt"))
        XCTAssertEqual(SHA256.hash(data: actual), SHA256.hash(data: expected))
    }

    func testTraditionalAndAESPasswords() throws {
        for name in ["encrypted_pkcrypt.zip", "encrypted_wzaes.zip"] {
            let entries = try ZIPBridge.listURL(fixture(name), password: nil, cancellation: ZPCancellation())
            XCTAssertEqual(entries.count, 1)
            XCTAssertTrue(entries[0].isEncrypted)
            assertCode(3) { try extract(name, to: self.temporary()) }
            assertCode(4) { try extract(name, to: self.temporary(), password: "incorrect") }
            let destination = try temporary()
            XCTAssertEqual(try extract(name, to: destination, password: "test123").completedFiles, 1)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("foo")).count, 14)
        }
    }

    func testUnsafeAndLinkEntriesAreRejectedBeforeWriting() throws {
        let traversal = try temporary()
        assertCode(12) { try extract("dot_dot_backslash_name.zip", to: traversal) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: traversal.path).isEmpty)

        let links = try temporary()
        assertCode(14) { try extract("infozip_symlinks.zip", to: links) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: links.path).isEmpty)
    }

    func testSplitVolumeAndMissingPart() throws {
        let destination = try temporary()
        let entries = try ZIPBridge.listURL(fixture("split_test.zip"), password: nil, cancellation: ZPCancellation())
        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(entries[0].isSplit)
        XCTAssertEqual(try extract("split_test.zip", to: destination).completedFiles, 1)
        let data = try Data(contentsOf: destination.appendingPathComponent("split.bin"))
        XCTAssertEqual(data.count, 150_000)
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                       "7dc42fb87157f36547757ce6dfe9a1465d511a0a5144e07fe9c1d673897e636d")

        let isolated = try temporary()
        try FileManager.default.copyItem(at: fixture("split_test.zip"), to: isolated.appendingPathComponent("split_test.zip"))
        try FileManager.default.copyItem(at: fixture("split_test.z01"), to: isolated.appendingPathComponent("split_test.z01"))
        assertCode(10) {
            _ = try ZIPBridge.listURL(isolated.appendingPathComponent("split_test.zip"), password: nil, cancellation: ZPCancellation())
        }
    }

    func testOverwritePoliciesAndUnsafeDestination() throws {
        let destination = try temporary()
        XCTAssertEqual(try extract("zip64.zip", to: destination).completedFiles, 1)
        assertCode(13) { try extract("zip64.zip", to: destination) }

        let skipped = try extract("zip64.zip", to: destination, policy: 2)
        XCTAssertEqual(skipped.completedFiles, 0)
        XCTAssertEqual(skipped.skippedFiles, 1)

        try Data("old".utf8).write(to: destination.appendingPathComponent("foo"))
        XCTAssertEqual(try extract("zip64.zip", to: destination, policy: 1).completedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("foo")).count, 13)

        let linkedDestination = try temporary()
        let outside = try temporary().appendingPathComponent("outside")
        try Data("keep".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: linkedDestination.appendingPathComponent("foo"),
                                                    withDestinationURL: outside)
        assertCode(12) { try extract("zip64.zip", to: linkedDestination, policy: 1) }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "keep")
    }

    func testMappedCollisionAndCancellationDuringDecode() throws {
        let collision = try temporary()
        assertCode(18) {
            try extract("storeonly.zip", to: collision, indexes: IndexSet([0, 1]),
                        paths: [0: "Same", 1: "same"])
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: collision.path).isEmpty)

        let destination = try temporary()
        let token = ZPCancellation()
        var updates = 0
        assertCode(11) {
            try extract("zip64.zip", to: destination, token: token) { _ in
                updates += 1
                token.cancel()
            }
        }
        XCTAssertGreaterThan(updates, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("foo").path))
    }

    func testCancellationAndAsyncEngine() async throws {
        let token = ZPCancellation(); token.cancel()
        assertCode(11) { _ = try ZIPBridge.listURL(self.fixture("zip64.zip"), password: nil, cancellation: token) }
        let entries = try await ZIPEngine().list(url: fixture("zip64.zip"), password: nil)
        XCTAssertEqual(entries.count, 1)
        let destination = try temporary()
        let result = try await ZIPEngine().extract(url: fixture("zip64.zip"), password: nil,
            options: ExtractionOptions(destination: destination, indexes: nil)) { _ in }
        XCTAssertEqual(result.completed, 1)
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
