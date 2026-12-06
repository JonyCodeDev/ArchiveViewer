import SwiftUI
import Observation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, chinese = "zh-Hans", english = "en"
    var id: String { rawValue }
}
@MainActor @Observable final class AppPreferences {
    var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "interfaceLanguage")
            // Let SwiftUI rebuild its menus before updating AppKit-owned titles.
            Task { @MainActor [weak self] in
                await Task.yield()
                if let self { NativeMenuLocalization.apply(self) }
            }
        }
    }
    private let strings: [String: [String]]
    init() {
        language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "system") ?? .system
        if let url = Bundle.main.url(forResource: "Localizations", withExtension: "json"),
           let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) { strings = decoded }
        else { strings = [:] }
    }
    var isChinese: Bool { language == .chinese || (language == .system && Locale.preferredLanguages.first?.hasPrefix("zh") == true) }
    var locale: Locale { Locale(identifier: isChinese ? "zh_Hans" : "en") }
    func text(_ key: String) -> String { strings[key]?[isChinese ? 0 : 1] ?? key }
    func bytes(_ size: UInt64) -> String {
        return Int64(clamping: size).formatted(.byteCount(style: .file).locale(locale))
    }
}
