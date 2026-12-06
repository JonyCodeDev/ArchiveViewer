import AppKit

// SwiftUI localizes app-defined commands through AppPreferences. AppKit owns
// standard menu titles; update those by action, without replacing responders.
@MainActor enum NativeMenuLocalization {
    private static var applying = false
    static func apply(_ preferences: AppPreferences) {
        guard !applying, let menu = NSApplication.shared.mainMenu else { return }
        applying = true
        defer { applying = false }
        let chinese = preferences.isChinese
        let actions: [String: (String, String)] = [
            "hide:": ("隐藏 ArchiveViewer", "Hide ArchiveViewer"),
            "hideOtherApplications:": ("隐藏其他", "Hide Others"),
            "unhideAllApplications:": ("显示全部", "Show All"),
            "terminate:": ("退出 ArchiveViewer", "Quit ArchiveViewer"),
            "performClose:": ("关闭窗口", "Close Window"),
            "undo:": ("撤销", "Undo"), "redo:": ("重做", "Redo"),
            "cut:": ("剪切", "Cut"), "copy:": ("复制", "Copy"),
            "paste:": ("粘贴", "Paste"), "selectAll:": ("全选", "Select All"),
            "performMiniaturize:": ("最小化", "Minimize"),
            "performZoom:": ("缩放", "Zoom"), "arrangeInFront:": ("前置全部窗口", "Bring All to Front")
        ]
        let titles = [("文件", "File"), ("编辑", "Edit"), ("显示", "View"), ("窗口", "Window"), ("帮助", "Help"), ("服务", "Services")]
        func visit(_ menu: NSMenu) {
            for pair in titles where menu.title == pair.0 || menu.title == pair.1 { if menu.title != (chinese ? pair.0 : pair.1) { menu.title = chinese ? pair.0 : pair.1 } }
            for item in menu.items {
                if let action = item.action, let pair = actions[NSStringFromSelector(action)] { if item.title != (chinese ? pair.0 : pair.1) { item.title = chinese ? pair.0 : pair.1 } }
                for pair in titles where item.title == pair.0 || item.title == pair.1 { if item.title != (chinese ? pair.0 : pair.1) { item.title = chinese ? pair.0 : pair.1 } }
                if let submenu = item.submenu { visit(submenu) }
            }
        }
        visit(menu)
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor weak var preferences: AppPreferences?
    @MainActor weak var model: ArchiveBrowserModel?
    private var selectionMonitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "ArchiveViewer", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = icon
        }
        selectionMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers == "a",
                      let window = NSApp.keyWindow, window.identifier?.rawValue == "main",
                      window.attachedSheet == nil, !(window.firstResponder is NSTextView),
                      let model = self?.model, !model.busy else { return false }
                model.selectAll()
                return true
            }
            return handled ? nil : event
        }
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification, NSWindow.didBecomeKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(menuOpened(_:)), name: name, object: nil)
        }
    }
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.busy else { return .terminateNow }
        model.cancel()
        Task { @MainActor in
            while model.busy { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    @MainActor private var menuUpdatePending = false
    @MainActor @objc private func menuOpened(_ notification: Notification) {
        guard !menuUpdatePending else { return }
        menuUpdatePending = true
        Task { @MainActor [weak self] in
            await Task.yield() // AppKit may populate standard items lazily.
            if let preferences = self?.preferences { NativeMenuLocalization.apply(preferences) }
            self?.menuUpdatePending = false
        }
    }
}
