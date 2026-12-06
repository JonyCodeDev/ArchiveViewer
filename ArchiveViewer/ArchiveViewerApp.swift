import SwiftUI
@main
struct ArchiveViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var preferences = AppPreferences()
    @State private var model = ArchiveBrowserModel()
    var body: some Scene {
        Window("ArchiveViewer", id: "main") {
            ContentView(model: model).environment(preferences).environment(\.locale, preferences.locale)
                .onOpenURL { model.open($0) }
                .task { delegate.preferences = preferences; delegate.model = model; NativeMenuLocalization.apply(preferences) }
                .onChange(of: preferences.language) { _, _ in NativeMenuLocalization.apply(preferences) }
        }.defaultSize(width: 980, height: 620)
        .commands { ArchiveCommands(model: model, preferences: preferences) }
        Settings { SettingsView().environment(preferences).environment(\.locale, preferences.locale) }
        Window(preferences.text("about"), id: "about") { AboutView().environment(preferences) }.windowResizability(.contentSize)
    }
}
struct ArchiveCommands: Commands {
    let model: ArchiveBrowserModel
    let preferences: AppPreferences
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appInfo) { Button(preferences.text("about")) { openWindow(id: "about") } }
        CommandGroup(replacing: .appSettings) { Button(preferences.text("settings")) { openSettings() }.keyboardShortcut(",") }
        CommandGroup(replacing: .newItem) { Button(preferences.text("open")) { openWindow(id: "main"); model.openPanel() }.keyboardShortcut("o").disabled(model.busy) }
        CommandMenu(preferences.text("archive")) {
            Button(preferences.text("extractAll")) { model.prepareExtraction(selected: false) }.keyboardShortcut("e").disabled(!model.canExtractAll)
            Button(preferences.text("extractSelected")) { model.prepareExtraction(selected: true) }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!model.canExtractSelected)
            Button(preferences.text("extractTo")) { model.prepareExtraction(selected: false, choose: true) }.disabled(!model.canExtractAll)
            Divider()
            Button(preferences.text("selectAll")) { model.selectAll() }.disabled(model.busy || model.entries.isEmpty)
            Button(preferences.text("up")) { model.up() }.keyboardShortcut(.upArrow, modifiers: .command).disabled(model.busy || model.current.isEmpty)
            Button(preferences.text("cancelOperation")) { model.cancel() }.keyboardShortcut(".").disabled(!model.busy)
        }
    }
}
struct SettingsView: View {
    @Environment(AppPreferences.self) private var preferences
    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Picker(preferences.text("language"), selection: $preferences.language) {
                Text(preferences.text("system")).tag(AppLanguage.system)
                Text("简体中文").tag(AppLanguage.chinese)
                Text("English").tag(AppLanguage.english)
            }
            Text(preferences.text("languageHelp")).font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped).padding(10).frame(width: 430, height: 170).navigationTitle(preferences.text("settingsTitle"))
    }
}
struct AboutView: View {
    @Environment(AppPreferences.self) private var preferences
    @State private var showLicense = false
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 88, height: 88)
            Text("ArchiveViewer").font(.title.weight(.semibold))
            Text(preferences.text("aboutDetail")).foregroundStyle(.secondary)
            Text("1.0 (7) · arm64 · UnRAR 7.23 / API \(URBridge.apiVersion()) · minizip-ng \(ZIPBridge.version()) · 7-Zip \(SevenZipBridge.version())").font(.caption).foregroundStyle(.secondary)
            Button(preferences.text("license")) { showLicense.toggle() }
            if showLicense {
                ScrollView { Text(license).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 240)
            }
        }.padding(28).frame(width: 460)
    }
    private var license: String {
        let resources = [("UnRAR", "UnRAR-license"), ("minizip-ng", "Minizip-license"),
                         ("7-Zip", "SevenZip-license"), ("GNU LGPL 2.1", "SevenZip-LGPL")]
        return resources.map { title, name in
            let value = Bundle.main.url(forResource: name, withExtension: "txt")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "License resource unavailable"
            return "\(title)\n\n\(value)"
        }.joined(separator: "\n\n────────\n\n")
    }
}
