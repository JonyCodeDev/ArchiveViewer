import Foundation
import UniformTypeIdentifiers

struct ArchiveEntry: Identifiable, Hashable, Sendable {
    let id: Int
    let path: String
    let unpackedSize: UInt64
    let packedSize: UInt64?
    let dictionarySize: UInt64
    let isDirectory: Bool
    let encrypted: Bool
    let redirected: Bool
    let modificationDate: Date?
    var components: [String] { path.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init) }
    init(_ raw: UREntry) {
        id = raw.index; path = raw.path; unpackedSize = raw.unpackedSize
        packedSize = raw.split ? nil : raw.packedSize; dictionarySize = raw.dictionarySize
        isDirectory = raw.directory; encrypted = raw.encrypted; redirected = raw.redirected; modificationDate = raw.modificationDate
    }
    init(_ raw: ZPEntry) {
        id = raw.index; path = raw.path; unpackedSize = raw.unpackedSize
        packedSize = raw.isSplit ? nil : raw.packedSize; dictionarySize = 0
        isDirectory = raw.isDirectory; encrypted = raw.isEncrypted; redirected = raw.isRedirected; modificationDate = raw.modificationDate
    }
    init(_ raw: SZEntry) {
        id = raw.index; path = raw.path; unpackedSize = raw.unpackedSize
        packedSize = raw.isSolidContinuation ? nil : raw.packedSize; dictionarySize = raw.dictionarySize
        isDirectory = raw.isDirectory; encrypted = raw.isEncrypted; redirected = raw.isRedirected; modificationDate = raw.modificationDate
    }
}
struct ArchiveProgress: Sendable {
    var path = ""
    var phase = "extract"
    var processed: UInt64 = 0
    var total: UInt64 = 0
    var completed = 0
    init() {}
    init(_ raw: URProgress) { path = raw.path; phase = raw.phase; processed = raw.processedBytes; total = raw.totalBytes; completed = raw.completedFiles }
    init(_ raw: ZPProgress) { path = raw.path; phase = raw.phase; processed = raw.processedBytes; total = raw.totalBytes; completed = raw.completedFiles }
    init(_ raw: SZProgress) { path = raw.path; phase = raw.phase; processed = raw.processedBytes; total = raw.totalBytes; completed = raw.completedFiles }
    var fraction: Double? { phase == "extract" && total > 0 ? min(Double(processed)/Double(total), 1) : nil }
}
struct ExtractionResult: Sendable { let completed: Int; let skipped: Int }
enum ExistingFilePolicy: Int, Sendable { case ask = 0, replace = 1, skip = 2 }
struct ExtractionOptions: Sendable {
    let destination: URL
    let indexes: IndexSet?
    var outputPaths: [Int: String]? = nil
    var policy: ExistingFilePolicy = .ask
    var dictionaryLimit: UInt64 = 1 << 30
}
struct ArchiveFailure: Error, Sendable {
    let code: Int
    let detail: String
    let required: UInt64
    let completed: Int
    init(_ error: Error) {
        let ns = error as NSError
        code = ns.domain == URErrorDomain || ns.domain == ZPErrorDomain || ns.domain == SZErrorDomain ? ns.code : (error is CancellationError ? 11 : 17)
        detail = ns.userInfo["detail"] as? String ?? ""
        required = (ns.userInfo["required"] as? NSNumber)?.uint64Value ?? 0
        completed = (ns.userInfo["completed"] as? NSNumber)?.intValue ?? 0
    }
}
protocol ArchiveEngine: Sendable {
    func list(url: URL, password: String?, dictionaryLimit: UInt64) async throws -> [ArchiveEntry]
    func extract(url: URL, password: String?, options: ExtractionOptions, progress: @escaping @Sendable (ArchiveProgress) -> Void) async throws -> ExtractionResult
}
extension ArchiveEngine {
    func list(url: URL, password: String?) async throws -> [ArchiveEntry] {
        try await list(url: url, password: password, dictionaryLimit: 1 << 30)
    }
}
enum ArchiveKind: String, Sendable {
    case rar, zip, sevenZip
    static let contentTypes: [UTType] = [UTType(filenameExtension: "rar") ?? .data, .zip,
                                         UTType(filenameExtension: "7z") ?? .data,
                                         UTType(filenameExtension: "001") ?? .data]
    static func detect(_ url: URL) -> ArchiveKind? {
        if url.lastPathComponent.range(of: #"(?i)\.7z\.\d{3,}$"#, options: .regularExpression) != nil { return .sevenZip }
        return switch url.pathExtension.lowercased() {
        case "rar": .rar
        case "zip": .zip
        case "7z": .sevenZip
        default: nil
        }
    }
    var engine: any ArchiveEngine {
        switch self { case .rar: UnRAREngine(); case .zip: ZIPEngine(); case .sevenZip: SevenZipEngine() }
    }
    var engineLabel: String {
        switch self {
        case .rar: "UnRAR 7.23"
        case .zip: "minizip-ng \(ZIPBridge.version())"
        case .sevenZip: "7-Zip \(SevenZipBridge.version())"
        }
    }
}

private enum ArchiveWorker {
    static let queue = DispatchQueue(label: "io.github.jonycodedev.archiveviewer.archive", qos: .userInitiated)
}
// Only the atomic cancellation token crosses executors. Foundation values returned
// by the synchronous bridge are converted before resuming the Swift continuation.
private final class CancellationToken: @unchecked Sendable {
    let raw = URCancellation()
    func cancel() { raw.cancel() }
}
final class UnRAREngine: ArchiveEngine, Sendable {
    func list(url: URL, password: String?, dictionaryLimit: UInt64) async throws -> [ArchiveEntry] {
        _ = dictionaryLimit
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ArchiveWorker.queue.async {
                    do { continuation.resume(returning: try URBridge.listURL(url, password: password, cancellation: token.raw).map(ArchiveEntry.init)) }
                    catch { continuation.resume(throwing: ArchiveFailure(error)) }
                }
            }
        } onCancel: { token.cancel() }
    }
    func extract(url: URL, password: String?, options: ExtractionOptions, progress: @escaping @Sendable (ArchiveProgress) -> Void) async throws -> ExtractionResult {
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ArchiveWorker.queue.async {
                    do {
                        let result = try URBridge.extractURL(url, destination: options.destination, indexes: options.indexes, outputPaths: options.outputPaths.map { Dictionary(uniqueKeysWithValues: $0.map { (NSNumber(value: $0.key), $0.value) }) }, password: password, overwrite: options.policy.rawValue, dictionaryLimit: options.dictionaryLimit, cancellation: token.raw) { raw in progress(ArchiveProgress(raw)) }
                        continuation.resume(returning: ExtractionResult(completed: result.completedFiles, skipped: result.skippedFiles))
                    } catch { continuation.resume(throwing: ArchiveFailure(error)) }
                }
            }
        } onCancel: { token.cancel() }
    }
}

private final class ZIPCancellationToken: @unchecked Sendable {
    let raw = ZPCancellation()
    func cancel() { raw.cancel() }
}

final class ZIPEngine: ArchiveEngine, Sendable {
    func list(url: URL, password: String?, dictionaryLimit: UInt64) async throws -> [ArchiveEntry] {
        _ = dictionaryLimit
        let token = ZIPCancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ArchiveWorker.queue.async {
                    do { continuation.resume(returning: try ZIPBridge.listURL(url, password: password, cancellation: token.raw).map(ArchiveEntry.init)) }
                    catch { continuation.resume(throwing: ArchiveFailure(error)) }
                }
            }
        } onCancel: { token.cancel() }
    }
    func extract(url: URL, password: String?, options: ExtractionOptions, progress: @escaping @Sendable (ArchiveProgress) -> Void) async throws -> ExtractionResult {
        let token = ZIPCancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ArchiveWorker.queue.async {
                    do {
                        let paths = options.outputPaths.map { Dictionary(uniqueKeysWithValues: $0.map { (NSNumber(value: $0.key), $0.value) }) }
                        let result = try ZIPBridge.extractURL(url, destination: options.destination, indexes: options.indexes, outputPaths: paths, password: password, overwrite: options.policy.rawValue, dictionaryLimit: options.dictionaryLimit, cancellation: token.raw) { raw in progress(ArchiveProgress(raw)) }
                        continuation.resume(returning: ExtractionResult(completed: result.completedFiles, skipped: result.skippedFiles))
                    } catch { continuation.resume(throwing: ArchiveFailure(error)) }
                }
            }
        } onCancel: { token.cancel() }
    }
}

private final class SevenZipCancellationToken: @unchecked Sendable {
    let raw = SZCancellation()
    func cancel() { raw.cancel() }
}

final class SevenZipEngine: ArchiveEngine, Sendable {
    func list(url: URL, password: String?, dictionaryLimit: UInt64) async throws -> [ArchiveEntry] {
        let token = SevenZipCancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ArchiveWorker.queue.async {
                    do { continuation.resume(returning: try SevenZipBridge.listURL(url, password: password, dictionaryLimit: dictionaryLimit, cancellation: token.raw).map(ArchiveEntry.init)) }
                    catch { continuation.resume(throwing: ArchiveFailure(error)) }
                }
            }
        } onCancel: { token.cancel() }
    }
    func extract(url: URL, password: String?, options: ExtractionOptions, progress: @escaping @Sendable (ArchiveProgress) -> Void) async throws -> ExtractionResult {
        let token = SevenZipCancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ArchiveWorker.queue.async {
                    do {
                        let paths = options.outputPaths.map { Dictionary(uniqueKeysWithValues: $0.map { (NSNumber(value: $0.key), $0.value) }) }
                        let result = try SevenZipBridge.extractURL(url, destination: options.destination, indexes: options.indexes, outputPaths: paths, password: password, overwrite: options.policy.rawValue, dictionaryLimit: options.dictionaryLimit, cancellation: token.raw) { raw in progress(ArchiveProgress(raw)) }
                        continuation.resume(returning: ExtractionResult(completed: result.completedFiles, skipped: result.skippedFiles))
                    } catch { continuation.resume(throwing: ArchiveFailure(error)) }
                }
            }
        } onCancel: { token.cancel() }
    }
}

struct BrowserItem: Identifiable, Hashable {
    var id: String { components.joined(separator: "/") }
    let components: [String]
    let isDirectory: Bool
    let entry: ArchiveEntry?
    var name: String { components.last ?? "" }
    var unpackedSize: UInt64? { isDirectory ? nil : entry?.unpackedSize }
    var packedSize: UInt64? { isDirectory ? nil : entry?.packedSize }
    var modificationDate: Date? { entry?.modificationDate }
}

struct BrowserSort: Equatable {
    enum Column: String { case name, size, packed, modified }

    var column: Column = .name
    var ascending = true

    func precedes(_ lhs: BrowserItem, _ rhs: BrowserItem) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }

        let valueOrder: Bool?
        switch column {
        case .name: return namesPrecede(lhs, rhs, ascending: ascending)
        case .size: valueOrder = valuesPrecede(lhs.unpackedSize, rhs.unpackedSize)
        case .packed: valueOrder = valuesPrecede(lhs.packedSize, rhs.packedSize)
        case .modified: valueOrder = valuesPrecede(lhs.modificationDate, rhs.modificationDate)
        }
        return valueOrder ?? namesPrecede(lhs, rhs, ascending: true)
    }

    private func namesPrecede(_ lhs: BrowserItem, _ rhs: BrowserItem, ascending: Bool) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order == .orderedSame { return lhs.id < rhs.id }
        return order == (ascending ? .orderedAscending : .orderedDescending)
    }

    private func valuesPrecede<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> Bool? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?) where lhs != rhs: return ascending ? lhs < rhs : lhs > rhs
        case (_?, nil): return true
        case (nil, _?): return false
        default: return nil
        }
    }
}
enum ArchiveTree {
    static func children(_ entries: [ArchiveEntry], at current: [String], sort: BrowserSort = .init()) -> [BrowserItem] {
        var items: [String: BrowserItem] = [:]
        for entry in entries {
            let parts = entry.components
            guard parts.count > current.count, Array(parts.prefix(current.count)) == current else { continue }
            let child = Array(parts.prefix(current.count + 1)); let path = child.joined(separator: "/")
            let direct = parts.count == child.count
            let value = BrowserItem(components: child, isDirectory: !direct || entry.isDirectory, entry: direct ? entry : nil)
            if items[path] == nil || direct { items[path] = value }
        }
        return items.values.sorted(by: sort.precedes)
    }
    static func selection(_ entries: [ArchiveEntry], paths: Set<String>) -> IndexSet {
        let components = paths.map { $0.split(separator: "/").map(String.init) }
        return IndexSet(entries.filter { e in components.contains { Array(e.components.prefix($0.count)) == $0 } }.map(\.id))
    }
}
enum ExtractionDestinationResolver {
    static func stem(_ url: URL) -> String {
        let filename = url.lastPathComponent
        if filename.range(of: #"(?i)\.7z\.\d{3,}$"#, options: .regularExpression) != nil {
            return filename.replacingOccurrences(of: #"(?i)\.7z\.\d{3,}$"#, with: "", options: .regularExpression)
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.replacingOccurrences(of: #"(?i)\.part\d+$"#, with: "", options: .regularExpression)
    }
    static func destination(archive: URL, entries: [ArchiveEntry]) -> URL {
        let name = stem(archive)
        let roots = Set(entries.compactMap { $0.components.first })
        let nested = entries.allSatisfy { $0.components.count > 1 || $0.isDirectory }
        let parent = archive.deletingLastPathComponent().resolvingSymlinksInPath()
        return roots == [name] && nested ? parent : parent.appendingPathComponent(name, isDirectory: true)
    }
    static func firstVolume(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard let range = name.range(of: #"(?i)\.part\d+\.rar$"#, options: .regularExpression) else {
            if name.range(of: #"(?i)\.r\d\d$"#, options: .regularExpression) != nil {
                let first = url.deletingPathExtension().appendingPathExtension("rar")
                return FileManager.default.fileExists(atPath: first.path) ? first : url
            }
            return url
        }
        let suffix = String(name[range]); let digits = suffix.filter(\.isNumber)
        let replacement = ".part" + String(repeating: "0", count: max(0, digits.count - 1)) + "1.rar"
        let candidate = url.deletingLastPathComponent().appendingPathComponent(name.replacingCharacters(in: range, with: replacement))
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : url
    }
    static func firstSevenZipVolume(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard let range = name.range(of: #"(?i)\.7z\.\d{3,}$"#, options: .regularExpression) else { return url }
        let suffix = String(name[range]); let width = suffix.split(separator: ".").last?.count ?? 3
        let first = name.replacingCharacters(in: range, with: ".7z." + String(repeating: "0", count: max(0, width - 1)) + "1")
        let candidate = url.deletingLastPathComponent().appendingPathComponent(first)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : url
    }
}

// A selection is rebased at each selected root; directory descendants retain structure.
enum SelectionOutputPlan {
    static func paths(entries: [ArchiveEntry], selection: Set<String>) throws -> [Int: String] {
        let roots = try selection.map { try URBridge.validatedComponents($0) }
            .sorted { $0.count < $1.count }
        var result: [Int: String] = [:]
        for entry in entries {
            let parts = try URBridge.validatedComponents(entry.path)
            if let root = roots.first(where: { Array(parts.prefix($0.count)) == $0 }) {
                result[entry.id] = parts.dropFirst(root.count - 1).joined(separator: "/")
            }
        }
        return result
    }
}
