import XCTest
import SwiftUI
@testable import ArchiveViewer

@MainActor final class PresentationTests: XCTestCase {
    func preferences() -> AppPreferences {
        let previous = UserDefaults.standard.object(forKey: "interfaceLanguage")
        addTeardownBlock { if let previous { UserDefaults.standard.set(previous, forKey: "interfaceLanguage") } else { UserDefaults.standard.removeObject(forKey: "interfaceLanguage") } }
        return AppPreferences()
    }
    func testLocalizationResourcesAndSwitching() throws {
        let prefs = preferences()
        prefs.language = .chinese; XCTAssertEqual(prefs.text("openShort"), "打开")
        XCTAssertEqual(prefs.text("extractAllToolbar"), "全部解压")
        XCTAssertEqual(prefs.text("extractSelectedToolbar"), "解压所选")
        prefs.language = .english; XCTAssertEqual(prefs.text("openShort"), "Open")
        XCTAssertEqual(prefs.text("extractAllToolbar"), "Extract All")
        XCTAssertEqual(prefs.text("extractSelectedToolbar"), "Extract Selected")
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Localizations", withExtension: "json"))
        let map = try JSONDecoder().decode([String:[String]].self, from: Data(contentsOf: url))
        for (key, values) in map { XCTAssertEqual(values.count, 2, key); XCTAssertTrue(values.allSatisfy { !$0.isEmpty }, key) }
    }
    func testExtractionToolbarAssetsAreTemplateImages() throws {
        for name in ["ExtractAllToolbar", "ExtractSelectedToolbar"] {
            let image = try XCTUnwrap(NSImage(named: NSImage.Name(name)))
            XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
            XCTAssertTrue(image.isTemplate)
        }
    }
    func testExtractionCommandsRequireLoadedArchiveAndValidSelection() {
        let model = ArchiveBrowserModel()
        XCTAssertFalse(model.canExtractAll)
        XCTAssertFalse(model.canExtractSelected)

        model.archiveURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        model.state = .loaded
        XCTAssertFalse(model.canExtractAll)
        XCTAssertFalse(model.canExtractSelected)
        model.prepareExtraction(selected: false)
        XCTAssertNil(model.dialog)

        let entry = UREntry()
        entry.path = "file.txt"
        model.entries = [ArchiveEntry(entry)]
        XCTAssertTrue(model.canExtractAll)
        XCTAssertFalse(model.canExtractSelected)
        model.prepareExtraction(selected: true)
        XCTAssertNil(model.dialog)

        model.selection = ["missing.txt"]
        model.prepareExtraction(selected: true)
        XCTAssertNil(model.dialog)
        model.selection = ["file.txt"]
        for state in [ArchiveBrowserModel.State.loading, .extracting, .cancelling] {
            model.state = state
            XCTAssertFalse(model.canExtractAll)
            XCTAssertFalse(model.canExtractSelected)
        }
        model.state = .loaded
        XCTAssertTrue(model.canExtractSelected)
        model.prepareExtraction(selected: true)
        XCTAssertEqual(model.dialog, .extraction)
        XCTAssertTrue(model.extractionSelected)
        XCTAssertFalse(model.canExtractAll)
        XCTAssertFalse(model.canExtractSelected)
        model.prepareExtraction(selected: false)
        XCTAssertTrue(model.extractionSelected)

        model.dismissDialog()
        model.startExtraction()
        XCTAssertEqual(model.state, .loaded)
        model.selection = []
        XCTAssertFalse(model.canExtractSelected)
        model.prepareExtraction(selected: false)
        XCTAssertEqual(model.dialog, .extraction)
        XCTAssertFalse(model.extractionSelected)
    }
    func testLanguageDoesNotResetBrowserState() throws {
        let prefs = preferences(); let model = ArchiveBrowserModel()
        model.current = ["folder"]; model.selection = ["folder/file"]; model.state = .extracting
        prefs.language = .chinese; prefs.language = .english
        XCTAssertEqual(model.current, ["folder"]); XCTAssertEqual(model.selection, ["folder/file"]); XCTAssertEqual(model.state, .extracting)
    }
    func testBrowserSortTogglesAndPersistsAcrossDirectoryChanges() {
        let model = ArchiveBrowserModel()
        XCTAssertEqual(model.sort, BrowserSort(column: .name, ascending: true))

        model.selectSortColumn(.name)
        XCTAssertEqual(model.sort, BrowserSort(column: .name, ascending: false))
        model.selectSortColumn(.size)
        XCTAssertEqual(model.sort, BrowserSort(column: .size, ascending: true))
        model.selectSortColumn(.size)
        XCTAssertEqual(model.sort, BrowserSort(column: .size, ascending: false))

        model.navigate(["folder"])
        XCTAssertEqual(model.sort, BrowserSort(column: .size, ascending: false))
        model.up()
        XCTAssertEqual(model.sort, BrowserSort(column: .size, ascending: false))
        model.selectSortColumn(.name)
        XCTAssertEqual(model.sort, BrowserSort(column: .name, ascending: true))
    }
    func testNativeViewRendersInBothLanguages() throws {
        let prefs = preferences()
        for language in [AppLanguage.chinese, .english] {
            prefs.language = language
            let model = ArchiveBrowserModel()
            let view = ContentView(model: model).environment(prefs).environment(\.locale, prefs.locale).frame(width: 980, height: 620)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 980, height: 620)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 10000)
            try png.write(to: URL(fileURLWithPath: "/private/tmp/ArchiveViewer-welcome-\(language.rawValue).png"))
            window.orderOut(nil)
        }
    }

    func testBundleDeclaresRARDocumentAndFullIcon() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(Bundle.main.bundleIdentifier, "io.github.jonycodedev.archiveviewer")
        XCTAssertEqual(info["CFBundleIconFile"] as? String, "ArchiveViewer.icns")
        let documentTypes = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let rarType = try XCTUnwrap(documentTypes.first)
        XCTAssertEqual(rarType["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(rarType["CFBundleTypeIconFile"] as? String, "ArchiveViewer.icns")
        XCTAssertEqual(rarType["LSItemContentTypes"] as? [String], ["io.github.jonycodedev.archiveviewer.rar-archive"])
        XCTAssertTrue((rarType["CFBundleTypeExtensions"] as? [String])?.contains("rar") == true)
        let zipType = try XCTUnwrap(documentTypes.first { ($0["CFBundleTypeExtensions"] as? [String])?.contains("zip") == true })
        XCTAssertEqual(zipType["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(zipType["LSHandlerRank"] as? String, "Alternate")
        XCTAssertEqual(zipType["LSItemContentTypes"] as? [String], ["public.zip-archive"])
        let sevenZipType = try XCTUnwrap(documentTypes.first { ($0["CFBundleTypeExtensions"] as? [String])?.contains("7z") == true })
        XCTAssertEqual(sevenZipType["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(sevenZipType["CFBundleTypeIconFile"] as? String, "ArchiveViewer.icns")
        XCTAssertEqual(sevenZipType["LSItemContentTypes"] as? [String], ["io.github.jonycodedev.archiveviewer.7z-archive"])
        XCTAssertFalse(documentTypes.contains { ($0["CFBundleTypeExtensions"] as? [String])?.contains("001") == true })

        let declarations = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        XCTAssertEqual(declarations.first?["UTTypeIdentifier"] as? String, "io.github.jonycodedev.archiveviewer.rar-archive")
        XCTAssertTrue(declarations.contains { ($0["UTTypeIdentifier"] as? String) == "io.github.jonycodedev.archiveviewer.7z-archive" })

        let iconURL = try XCTUnwrap(Bundle.main.url(forResource: "ArchiveViewer", withExtension: "icns"))
        let icon = try XCTUnwrap(NSImage(contentsOf: iconURL))
        XCTAssertTrue(icon.representations.contains { $0.pixelsWide >= 1024 && $0.pixelsHigh >= 1024 })
    }
}

extension PresentationTests {
    func testNativeMenuTitlesFollowLanguage() throws {
        let prefs = preferences()
        let menu = try XCTUnwrap(NSApplication.shared.mainMenu)
        prefs.language = .chinese
        NativeMenuLocalization.apply(prefs)
        XCTAssertFalse(menu.items.contains { $0.submenu?.title == "File" })
        prefs.language = .english
        NativeMenuLocalization.apply(prefs)
        XCTAssertFalse(menu.items.contains { $0.submenu?.title == "文件" })
    }
}
