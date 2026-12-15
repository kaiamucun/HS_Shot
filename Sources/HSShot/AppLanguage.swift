import SwiftUI
import os

/// Language is independent of the Mac's regional formats and saved content.
/// SwiftUI tracks reads through L() even in separate NSHostingViews.
@Observable final class AppLanguage {
    enum Selection: String, CaseIterable {
        case system, japanese = "ja", english = "en"

        var title: String {
            switch self {
            case .system: L("Macの設定に合わせる")
            case .japanese: "日本語"
            case .english: "English"
            }
        }
    }

    static let shared = AppLanguage()
    static let didChange = Notification.Name("WacoLanguageDidChange")
    private static let key = "interfaceLanguage"
    private let defaults: UserDefaults
    private let systemLanguage: Selection
    // LocalizedError descriptions can also be requested by background tasks.
    private let choice: OSAllocatedUnfairLock<Selection>

    init(defaults: UserDefaults = .standard, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.defaults = defaults
        systemLanguage = preferredLanguages.lazy.compactMap {
            Locale.Language(identifier: $0).languageCode?.identifier
        }.compactMap(Selection.init(rawValue:)).first ?? .japanese
        choice = OSAllocatedUnfairLock(initialState: Selection(rawValue: defaults.string(forKey: Self.key) ?? "") ?? .system)
    }

    var selection: Selection {
        get {
            access(keyPath: \.selection)
            return choice.withLock { $0 }
        }
        set {
            guard selection != newValue else { return }
            withMutation(keyPath: \.selection) {
                choice.withLock { $0 = newValue }
                if newValue == .system { defaults.removeObject(forKey: Self.key) }
                else { defaults.set(newValue.rawValue, forKey: Self.key) }
            }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    var resolved: Selection {
        let current = selection
        return current == .system ? systemLanguage : current
    }
    var isEnglish: Bool { resolved == .english }
    var locale: Locale { Locale(identifier: resolved.rawValue) }
}

enum WacoStrings {
    static let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module

    // Japanese source strings are the fallback. Load the selected translation
    // explicitly so an in-app change never depends on Bundle.main's language.
    static let english = bundle.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:))

    static func text(_ key: String, arguments: [String], plural: Bool = false) -> String {
        let template: String
        if AppLanguage.shared.isEnglish, let english {
            template = english.localizedString(forKey: plural ? key + ".plural" : key, value: key, table: nil)
        } else {
            template = key
        }
        guard !arguments.isEmpty else { return template }
        // Substitute once. Percent signs in labels, paths and user text are literal.
        var next = 0
        return template.replacing(#/%(?:(\d+)\$)?@/#) { match in
            let index = match.1.flatMap { Int($0) }.map { $0 - 1 } ?? next
            next += 1
            return arguments.indices.contains(index) ? arguments[index] : String(match.0)
        }
    }
}

func L(_ key: String, _ arguments: String...) -> String {
    WacoStrings.text(key, arguments: arguments)
}

func LF(_ key: String, _ count: Int) -> String {
    WacoStrings.text(key, arguments: [String(count)], plural: count != 1)
}

struct LanguageMenu: View {
    @Bindable private var language = AppLanguage.shared

    var body: some View {
        Menu {
            Picker(L("表示言語"), selection: $language.selection) {
                ForEach(AppLanguage.Selection.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            Label(language.resolved.title, systemImage: "globe")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.system(size: 12, weight: .medium))
        .help(L("表示言語"))
        .accessibilityLabel(L("表示言語"))
        .accessibilityValue(language.resolved.title)
    }
}
