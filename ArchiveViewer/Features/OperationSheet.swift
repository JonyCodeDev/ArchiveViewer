import SwiftUI
struct OperationSheet: View {
    @Environment(AppPreferences.self) private var preferences
    @Bindable var model: ArchiveBrowserModel
    let dialog: ArchiveBrowserModel.Dialog
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(preferences.text(title), systemImage: symbol).font(.title2.weight(.semibold))
            switch dialog {
            case .extraction:
                Text(preferences.text(model.extractionSelected ? "selectionHelp" : "allHelp")).foregroundStyle(.secondary)
                Text(preferences.text("destinationHelp"))
                HStack {
                    TextField(preferences.text("destinationPath"), text: $model.destinationPath).textFieldStyle(.roundedBorder)
                    Button(preferences.text("choose")) { model.chooseDestination() }
                }
                Text(preferences.text("safeHelp")).font(.caption).foregroundStyle(.secondary)
            case .password:
                if model.failure?.code == 4 { Text(preferences.text("wrongPassword")).foregroundStyle(.red) }
                SecureField(preferences.text("password"), text: $model.passwordInput).textFieldStyle(.roundedBorder).onSubmit { model.retryPassword() }
                Text(preferences.text("passwordHelp")).font(.caption).foregroundStyle(.secondary)
            case .conflict:
                Text(preferences.text("conflictHelp"))
                detail
            case .dictionary:
                Text(preferences.text("dictionaryHelp"))
                Text("\(preferences.text("required")): \(preferences.bytes(model.failure?.required ?? 0))").fontWeight(.semibold)
            case .error:
                Text(preferences.text("error\(model.failure?.code ?? 17)"))
                detail
                if let failure = model.failure, failure.completed > 0 { Text("\(preferences.text("completedFiles")): \(failure.completed)").foregroundStyle(.secondary) }
            }
            HStack {
                if dialog == .error, model.failure?.code == 2, model.canRetryPassword { Button(preferences.text("changePassword")) { model.changePassword() } }
                Spacer()
                Button(preferences.text(dialog == .error ? "close" : "cancel")) { model.dismissDialog() }.keyboardShortcut(.cancelAction)
                switch dialog {
                case .extraction: Button(preferences.text("extract")) { model.startExtraction() }.keyboardShortcut(.defaultAction).disabled(!model.destinationPath.hasPrefix("/"))
                case .password: Button(preferences.text("unlock")) { model.retryPassword() }.keyboardShortcut(.defaultAction)
                case .conflict:
                    Button(preferences.text("skip")) { model.retryPolicy(.skip) }
                    Button(preferences.text("replace"), role: .destructive) { model.retryPolicy(.replace) }
                case .dictionary: Button(preferences.text("allow")) { model.allowDictionary() }.disabled(model.failure?.required == 0)
                case .error: EmptyView()
                }
            }
        }.padding(26).frame(width: 530).fixedSize(horizontal: false, vertical: true).interactiveDismissDisabled()
    }
    @ViewBuilder private var detail: some View {
        if let detail = model.failure?.detail, !detail.isEmpty { Text(detail).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(4) }
    }
    private var title: String {
        switch dialog { case .extraction: "destination"; case .password: "passwordTitle"; case .conflict: "conflictTitle"; case .dictionary: "dictionaryTitle"; case .error: "errorTitle" }
    }
    private var symbol: String {
        switch dialog { case .extraction: "square.and.arrow.down"; case .password: "lock"; case .conflict: "doc.on.doc"; case .dictionary: "memorychip"; case .error: "exclamationmark.triangle" }
    }
}
