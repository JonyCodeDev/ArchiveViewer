import SwiftUI
import UniformTypeIdentifiers
import Observation

@MainActor @Observable final class ArchiveBrowserModel {
    enum State { case empty, loading, loaded, extracting, cancelling }
    enum Dialog: String, Identifiable { case extraction, password, conflict, dictionary, error; var id: String { rawValue } }
    var state = State.empty
    var archiveURL: URL?
    var entries: [ArchiveEntry] = []
    var current: [String] = []
    var selection = Set<String>()
    var progress = ArchiveProgress()
    var result: ExtractionResult?
    var failure: ArchiveFailure?
    var dialog: Dialog?
    var passwordInput = ""
    var destinationPath = ""
    var extractionSelected = false
    var cancelled = false
    private(set) var sort = BrowserSort()
    var archiveKind: ArchiveKind?
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var engine: any ArchiveEngine = UnRAREngine()
    @ObservationIgnored private var options: ExtractionOptions?
    @ObservationIgnored private var retryExtraction = false
    @ObservationIgnored private var listingDictionaryLimit: UInt64 = 1 << 30
    @ObservationIgnored private var operationID = UUID()
    @ObservationIgnored var dragExport: DragExportSession?
    @ObservationIgnored private var dragAnswer: CheckedContinuation<Bool, Never>?
    var dragDestination: URL?
    var dragPolicy = ExistingFilePolicy.ask
    var dragPassword: String? { password }
    func beginDrag(items: [BrowserItem]) -> DragExportSession? {
        guard !busy, dialog == nil, archiveURL != nil, !items.isEmpty else { return nil }
        do {
            let session = try DragExportSession(model: self, roots: items, password: password, engine: engine)
            return session
        } catch { handle(error); return nil }
    }
    func activateDragExport(_ session: DragExportSession? = nil) { if let session { dragExport = session }; dragDestination = nil; state = .extracting; result = nil; progress = ArchiveProgress(); cancelled = false }
    func dragDecision(_ value: ArchiveFailure) async -> Bool {
        guard !Task.isCancelled else { return false }
        failure = value; passwordInput = ""
        dialog = value.code == 13 ? .conflict : value.code == 9 ? .dictionary : .password
        return await withCheckedContinuation { dragAnswer = $0 }
    }
    private func answerDrag(_ accept: Bool) {
        let answer = dragAnswer; dragAnswer = nil; dialog = nil; answer?.resume(returning: accept)
    }
    func finishDragExport(_ session: DragExportSession) { guard dragExport === session else { return }; if dragAnswer != nil { answerDrag(false) }; dragExport = nil; state = .loaded }
    var busy: Bool { state == .loading || state == .extracting || state == .cancelling }
    var canExtractAll: Bool { archiveURL != nil && state == .loaded && dialog == nil && !entries.isEmpty }
    var canExtractSelected: Bool { canExtractAll && !selection.isEmpty }
    var children: [BrowserItem] { ArchiveTree.children(entries, at: current, sort: sort) }
    func selectSortColumn(_ column: BrowserSort.Column) {
        sort = BrowserSort(column: column, ascending: sort.column != column || !sort.ascending)
    }
    var selectedIndexes: IndexSet { ArchiveTree.selection(entries, paths: selection) }
    var canRetryPassword: Bool { password != nil || entries.contains(where: \.encrypted) }
    var totalSize: UInt64 { entries.filter { !$0.isDirectory }.reduce(0) { let (value, overflow) = $0.addingReportingOverflow($1.unpackedSize); return overflow ? UInt64.max : value } }
    func openPanel() {
        guard !busy, dialog == nil else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ArchiveKind.contentTypes
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL) {
        guard !busy, dialog == nil else { return }
        dragExport?.cancel()
        let resolved = url.resolvingSymlinksInPath()
        guard let kind = ArchiveKind.detect(resolved) else { return }
        archiveKind = kind
        engine = kind.engine
        switch kind {
        case .rar: archiveURL = ExtractionDestinationResolver.firstVolume(resolved)
        case .sevenZip: archiveURL = ExtractionDestinationResolver.firstSevenZipVolume(resolved)
        case .zip: archiveURL = resolved
        }
        dragDestination = nil
        password = nil; entries = []; current = []; selection = []; result = nil; cancelled = false
        options = nil; retryExtraction = false; listingDictionaryLimit = 1 << 30; load()
    }
    var engineLabel: String { archiveKind?.engineLabel ?? "UnRAR 7.23 · minizip-ng \(ZIPBridge.version()) · 7-Zip \(SevenZipBridge.version())" }
    private func load() {
        guard let url = archiveURL else { return }
        state = .loading; dialog = nil; failure = nil
        operation = Task {
            do { entries = try await engine.list(url: url, password: password, dictionaryLimit: listingDictionaryLimit); state = .loaded }
            catch { handle(error) }
        }
    }
    func enter(_ item: BrowserItem) {
        guard item.isDirectory, !busy else { return }
        current = item.components; selection = []
    }
    func up() { if !current.isEmpty { current.removeLast(); selection = [] } }
    func navigate(_ path: [String]) { current = path; selection = [] }
    func selectAll() { selection = Set(children.map(\.id)) }
    func prepareExtraction(selected: Bool, choose: Bool = false) {
        guard let url = archiveURL, selected ? canExtractSelected : canExtractAll else { return }
        let indexes = selected ? selectedIndexes : nil
        if let indexes, indexes.isEmpty { return }

        var extractionOptions = ExtractionOptions(
            destination: ExtractionDestinationResolver.destination(archive: url, entries: entries),
            indexes: indexes, dictionaryLimit: listingDictionaryLimit
        )
        if selected {
            do { extractionOptions.outputPaths = try SelectionOutputPlan.paths(entries: entries, selection: selection) }
            catch { handle(error); return }
        }
        dragDestination = nil
        extractionSelected = selected
        options = extractionOptions
        destinationPath = extractionOptions.destination.path
        if choose { chooseDestination() }
        dialog = .extraction
    }
    func chooseDestination() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: destinationPath).deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { destinationPath = url.resolvingSymlinksInPath().path }
    }
    func startExtraction() {
        guard dialog == .extraction, destinationPath.hasPrefix("/"), let existing = options else { return }
        options = ExtractionOptions(destination: URL(fileURLWithPath: destinationPath), indexes: existing.indexes, outputPaths: existing.outputPaths, dictionaryLimit: existing.dictionaryLimit)
        retryExtraction = true; extract()
    }
    private func extract() {
        guard let url = archiveURL, let options else { return }
        state = .extracting; dialog = nil; progress = ArchiveProgress(); result = nil; cancelled = false; failure = nil
        let id = UUID(); operationID = id
        let engine = engine
        let password = password
        operation = Task { [weak self] in
            do {
                let extractionResult = try await engine.extract(url: url, password: password, options: options) { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.operationID == id, self.state == .extracting else { return }
                        self.progress = value
                    }
                }
                guard let self, self.operationID == id else { return }
                self.result = extractionResult
                self.state = .loaded
            } catch { self?.handle(error) }
        }
    }
    private func handle(_ error: Error) {
        let value = error as? ArchiveFailure ?? ArchiveFailure(error)
        failure = value; state = entries.isEmpty && archiveURL == nil ? .empty : .loaded
        switch value.code {
        case 3, 4: passwordInput = ""; dialog = .password
        case 9: dialog = .dictionary
        case 13 where retryExtraction && options?.policy == .ask:
            // Internal duplicate paths remain errors after selecting a policy;
            // the engine never silently merges them.
            dialog = .conflict
        case 11: cancelled = true; result = ExtractionResult(completed: value.completed, skipped: 0)
        default: dialog = .error
        }
    }
    func retryPassword() {
        password = passwordInput; passwordInput = ""
        if dragExport != nil { answerDrag(true); return }
        if retryExtraction { extract() } else { load() }
    }
    func changePassword() { passwordInput = ""; dialog = .password }
    func retryPolicy(_ policy: ExistingFilePolicy) { if dragExport != nil { dragPolicy = policy; answerDrag(true); return }; options?.policy = policy; extract() }
    func allowDictionary() {
        guard let failure, failure.required > 0 else { return }
        if dragExport != nil { answerDrag(true); return }
        if retryExtraction { options?.dictionaryLimit = failure.required; extract() }
        else { listingDictionaryLimit = failure.required; load() }
    }
    func cancel() { guard busy else { return }; state = .cancelling; answerDrag(false); dragExport?.cancel(); operation?.cancel() }
    func dismissDialog() { if dragExport != nil { answerDrag(false); dragExport?.cancel() }; passwordInput = ""; dialog = nil }
    func reveal() {
        if let destination = dragDestination ?? options?.destination { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: destination.path) }
    }
}
