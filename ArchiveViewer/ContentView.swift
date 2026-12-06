import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppPreferences.self) private var preferences
    @State private var dropTargeted = false
    @Bindable var model: ArchiveBrowserModel
    var body: some View {
        VStack(spacing: 0) {
            if model.archiveURL == nil { welcome }
            else {
                pathBar
                Divider()
                if model.state == .loading {
                    VStack(spacing: 12) { ProgressView(); Text(preferences.text("loading")).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { fileTable }
                if model.state == .extracting || model.state == .cancelling { extractionProgress }
                if let result = model.result { completion(result) }
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 780, minHeight: 480)
        .background(.background)
        .onDrop(of: [.fileURL], delegate: ArchiveDropTarget(model: model, targeted: $dropTargeted))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3).padding(5).allowsHitTesting(false)
                Text(preferences.text("dropArchive")).padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).allowsHitTesting(false)
            }
        }
        .navigationTitle(model.archiveURL?.lastPathComponent ?? "ArchiveViewer")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.openPanel() } label: { Label(preferences.text("openShort"), systemImage: "folder.badge.plus") }
                    .help(preferences.text("open")).disabled(model.busy).accessibilityIdentifier("openArchive")
            }
            ToolbarItem(placement: .primaryAction) {
                let title = preferences.text("extractAllToolbar")
                Button { model.prepareExtraction(selected: false) } label: {
                    Label(title, image: "ExtractAllToolbar").labelStyle(.iconOnly)
                }
                .help(title)
                .disabled(!model.canExtractAll)
                .accessibilityIdentifier("extractAll")
            }
            ToolbarItem(placement: .primaryAction) {
                let title = preferences.text("extractSelectedToolbar")
                Button { model.prepareExtraction(selected: true) } label: {
                    Label(title, image: "ExtractSelectedToolbar").labelStyle(.iconOnly)
                }
                .help(title)
                .disabled(!model.canExtractSelected)
                .accessibilityIdentifier("extractSelected")
            }
        }
        .sheet(item: $model.dialog) { dialog in OperationSheet(model: model, dialog: dialog).environment(preferences).environment(\.locale, preferences.locale) }
        .onDisappear { model.cancel() }
    }
    private var welcome: some View {
        VStack(spacing: 20) {
            Image(systemName: "archivebox.fill").font(.system(size: 62, weight: .light)).foregroundStyle(.tint)
                .padding(26).background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 30))
            VStack(spacing: 8) {
                Text(preferences.text("emptyTitle")).font(.system(size: 25, weight: .semibold))
                Text(preferences.text("emptyDetail")).foregroundStyle(.secondary)
            }
            Button(preferences.text("open")) { model.openPanel() }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut("o")
            Text(preferences.text("formats")).font(.caption).foregroundStyle(.tertiary).padding(.top, 12)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var pathBar: some View {
        HStack(spacing: 10) {
            Button { model.up() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).disabled(model.current.isEmpty || model.busy).help(preferences.text("up"))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Button { model.navigate([]) } label: { Label(model.archiveURL?.lastPathComponent ?? preferences.text("root"), systemImage: "archivebox") }
                    ForEach(Array(model.current.enumerated()), id: \.offset) { index, component in
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        Button(component) { model.navigate(Array(model.current.prefix(index + 1))) }
                    }
                }.buttonStyle(.plain).disabled(model.busy)
            }
        }.padding(.horizontal, 18).padding(.vertical, 11)
    }
    private var fileTable: some View {
        let rows = model.children
        return ArchiveFileTable(model: model, preferences: preferences, rows: rows, sort: model.sort)
            .overlay { if rows.isEmpty { Text(preferences.text("emptyFolder")).foregroundStyle(.secondary).allowsHitTesting(false) } }
    }
    private var extractionProgress: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(preferences.text(model.state == .cancelling ? "cancelling" : model.progress.phase == "dependency" ? "dependency" : model.progress.phase == "publish" ? "publish" : "extracting")).font(.headline)
                Spacer()
                if let fraction = model.progress.fraction { Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
                Button(preferences.text("cancel")) { model.cancel() }.disabled(model.state == .cancelling)
            }
            if let fraction = model.progress.fraction { ProgressView(value: fraction) } else { ProgressView().controlSize(.small) }
            Text(model.progress.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }.padding(18).background(.bar)
    }
    private func completion(_ result: ExtractionResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: model.cancelled ? "stop.circle" : "checkmark.circle.fill").foregroundStyle(model.cancelled ? Color.secondary : .green)
            VStack(alignment: .leading, spacing: 3) {
                Text(preferences.text(model.cancelled ? "cancelSummary" : "finished")).fontWeight(.medium)
                Text("\(preferences.text("completedFiles")): \(result.completed) · \(preferences.text("skippedFiles")): \(result.skipped)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(preferences.text("reveal")) { model.reveal() }
            Button { model.result = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help(preferences.text("close"))
        }.padding(14).background(.green.opacity(model.cancelled ? 0 : 0.06))
    }
    private var statusBar: some View {
        HStack {
            Text("\(model.children.count) \(preferences.text("items"))")
            if !model.selection.isEmpty { Text("· \(model.selection.count) \(preferences.text("selected"))") }
            Spacer()
            Text(preferences.bytes(model.totalSize))
            Text("· \(model.engineLabel)")
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 9)
    }
}
