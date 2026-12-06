// TEST DATA ONLY: expands an existing RAR4 STORE header into a sparse zero-file
// fixture. This does not implement a compression algorithm and is not in the App.
import Foundation
import zlib
let args = CommandLine.arguments
let template = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let output = URL(fileURLWithPath: args[2])
let size = UInt64(args.count > 3 ? args[3] : "10737418363")!
func u16(_ data: Data, _ at: Int) -> Int { Int(data[at]) | Int(data[at+1]) << 8 }
func put16(_ value: Int, _ data: inout Data, _ at: Int) { data[at] = UInt8(truncatingIfNeeded: value); data[at+1] = UInt8(truncatingIfNeeded: value >> 8) }
func put32(_ value: UInt64, _ data: inout Data, _ at: Int) { for i in 0..<4 { data[at+i] = UInt8(truncatingIfNeeded: value >> (8*i)) } }
let mainEnd = 7 + u16(template, 12)
let firstEnd = mainEnd + u16(template, mainEnd+5)
var header = template.subdata(in: mainEnd..<firstEnd)
precondition(header[25] == 0x30, "Template must use STORE")
var crc: uLong = 0
let chunk = Data(repeating: 0, count: 8 * 1024 * 1024)
var remaining = size
while remaining > 0 {
    let count = Int(min(remaining, UInt64(chunk.count)))
    crc = chunk.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt(count)) }
    remaining -= UInt64(count)
}
let nameLength = u16(header, 26)
header.replaceSubrange(32..<(32+nameLength), with: Data("large.bin".utf8))
header.insert(contentsOf: [UInt8](repeating: 0, count: 8), at: 32)
put16(u16(header, 3) | 0x0100, &header, 3)
put16(header.count, &header, 5)
put16(9, &header, 26)
put32(size, &header, 7); put32(size, &header, 11)
put32(size >> 32, &header, 32); put32(size >> 32, &header, 36)
put32(UInt64(crc), &header, 16)
let hc = header.dropFirst(2).withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
put16(Int(hc), &header, 0)
var end = Data([0, 0, 0x7b, 0, 0x40, 7, 0])
let ec = end.dropFirst(2).withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }; put16(Int(ec), &end, 0)
FileManager.default.createFile(atPath: output.path, contents: nil)
let handle = try FileHandle(forWritingTo: output)
try handle.write(contentsOf: template.prefix(mainEnd)); try handle.write(contentsOf: header)
try handle.seek(toOffset: UInt64(mainEnd + header.count) + size)
try handle.write(contentsOf: end); try handle.close()
print("Sparse STORE fixture: \(size) bytes, payload CRC32 \(String(crc, radix: 16)); \(output.path)")
