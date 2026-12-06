import AppKit
import UniformTypeIdentifiers

@MainActor final class DragExportSession {
    struct Request {
        let root: BrowserItem
        let url: URL
        let completion: PromiseCompletion
    }
    let roots: [BrowserItem]
    private let archive: URL
    private let paths: [Int: String]
    private let entries: [ArchiveEntry]
    private var password: String?
    private weak var model: ArchiveBrowserModel?
    private var requests: [String: Request] = [:]
    private var completed = Set<String>()
    private var task: Task<Void, Never>?
    private var deliveryTimeout: Task<Void, Never>?
    private var ended = false
    private var terminalError: Error?
    private var providers: [String: NSFilePromiseProvider] = [:]
    private var delegates: [PromiseDelegate] = []
    private let engine: any ArchiveEngine

    init(model: ArchiveBrowserModel, roots: [BrowserItem], password: String?, engine: any ArchiveEngine) throws {
        self.engine = engine
        self.model = model; self.roots = roots; self.password = password
        archive = model.archiveURL!; entries = model.entries
        paths = try SelectionOutputPlan.paths(entries: entries, selection: Set(roots.map(\.id)))
        for root in roots {
            let delegate = PromiseDelegate(session: self, root: root)
            delegates.append(delegate)
            providers[root.id] = NSFilePromiseProvider(fileType: root.isDirectory ? UTType.folder.identifier : (UTType(filenameExtension: (root.name as NSString).pathExtension) ?? .data).identifier, delegate: delegate)
        }
    }
    func provider(for item: BrowserItem) -> NSFilePromiseProvider? { providers[item.id] }
    func dragEnded(operation: NSDragOperation) {
        if operation.isEmpty && task == nil { finish(CancellationError()) }
        else if task == nil { armDeliveryTimeout() }
    }
    private func armDeliveryTimeout() {
        deliveryTimeout?.cancel()
        deliveryTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.cancel()
        }
    }
    func cancel() {
        task?.cancel()
        if task == nil { finish(CancellationError()) }
    }
    func receive(root: BrowserItem, url: URL, completion: @escaping @Sendable (Error?) -> Void) {
        guard !ended else { completion(terminalError ?? CancellationError()); return }
        guard requests[root.id] == nil else { completion(CocoaError(.fileWriteUnknown)); return }
        deliveryTimeout?.cancel(); deliveryTimeout = nil
        model?.dragDestination = url.deletingLastPathComponent()
        requests[root.id] = Request(root: root, url: url, completion: PromiseCompletion(completion))
        if requests.count == roots.count, task == nil {
            deliveryTimeout?.cancel(); deliveryTimeout = nil
            task = Task { await run() }
        } else {
            armDeliveryTimeout()
        }
    }
    private func run() async {
        do {
            let destinations = Set(requests.values.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
            guard destinations.count == 1, let destinationPath = destinations.first else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            var outputPaths: [Int: String] = [:]
            for request in requests.values {
                let rootName = request.root.name
                for (index, path) in paths where path == rootName || path.hasPrefix(rootName + "/") {
                    outputPaths[index] = request.url.lastPathComponent + String(path.dropFirst(rootName.count))
                }
            }
            guard outputPaths.count == paths.count else { throw CocoaError(.fileWriteUnknown) }

            // Finder has now supplied the actual destination and any collision-adjusted
            // names. Reuse the same mapped extraction path as “Extract Selected”; the
            // bridge already stages and safely publishes every file into this directory.
            var options = ExtractionOptions(
                destination: URL(fileURLWithPath: destinationPath, isDirectory: true),
                indexes: IndexSet(outputPaths.keys),
                outputPaths: outputPaths
            )
            var extractionResult: ExtractionResult?
            while true {
                try Task.checkCancellation()
                do {
                    extractionResult = try await engine.extract(url: archive, password: password, options: options) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, !self.ended else { return }; self.model?.progress = progress
                        }
                    }
                    break
                } catch {
                    let failure = error as? ArchiveFailure ?? ArchiveFailure(error)
                    guard let model, [3, 4, 9, 13].contains(failure.code) else { throw error }
                    guard await model.dragDecision(failure) else { throw CancellationError() }
                    switch failure.code {
                    case 3, 4:
                        password = model.dragPassword
                        // A retry can encounter files completed before the password error.
                        options.policy = .replace
                    case 9:
                        options.dictionaryLimit = failure.required
                    case 13:
                        options.policy = model.dragPolicy
                    default:
                        break
                    }
                }
            }
            guard let result = extractionResult else { throw CocoaError(.fileWriteUnknown) }
            completed = Set(roots.map(\.id))
            for request in requests.values { request.completion.call(nil) }
            model?.result = result
            finish(nil)
        } catch {
            let failure = error as? ArchiveFailure ?? ArchiveFailure(error)
            model?.cancelled = failure.code == 11
            if failure.code == 11 { model?.result = ExtractionResult(completed: failure.completed, skipped: 0) }
            else { model?.failure = failure; model?.dialog = .error }
            finish(error)
        }
    }
    private func finish(_ error: Error?) {
        guard !ended else { return }
        ended = true; terminalError = error
        deliveryTimeout?.cancel(); deliveryTimeout = nil
        for request in requests.values where !completed.contains(request.root.id) { request.completion.call(error ?? CancellationError()) }
        password = nil
        model?.finishDragExport(self)
        task = nil; providers.removeAll(); delegates.removeAll(); requests.removeAll()
    }
}

final class PromiseCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let body: @Sendable (Error?) -> Void
    init(_ body: @escaping @Sendable (Error?) -> Void) { self.body = body }
    func call(_ error: Error?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        lock.unlock()
        body(error)
    }
}

private final class PromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let session: DragExportSession
    private let root: BrowserItem
    private let queue = OperationQueue()
    @MainActor init(session: DragExportSession, root: BrowserItem) { self.session = session; self.root = root; super.init(); queue.maxConcurrentOperationCount = 1 }
    @MainActor func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { root.name }
    @MainActor func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }
    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping @Sendable (Error?) -> Void) {
        Task { @MainActor in session.receive(root: root, url: url, completion: completionHandler) }
    }
}
