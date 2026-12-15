import Combine
import Foundation
import XCTest
@testable import HSShot

final class AppLanguageTests: XCTestCase {
    func testSystemPreferenceAndSavedOverride() throws {
        let suite = "Waco.LanguageTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }

        func launch(_ preferences: [String]) -> AppLanguage {
            AppLanguage(defaults: defaults, preferredLanguages: preferences)
        }

        let language = launch(["fr-CA", "en-GB", "ja-JP"])
        XCTAssertEqual(language.selection, .system)
        XCTAssertTrue(language.isEnglish)
        XCTAssertFalse(launch(["ja-JP", "en"]).isEnglish)
        XCTAssertFalse(launch(["fr-CA"]).isEnglish)

        var events = [AppLanguage.Selection]()
        let observer = NotificationCenter.default.publisher(for: AppLanguage.didChange, object: language)
            .sink { _ in events.append(language.selection) }
        defer { observer.cancel() }

        language.selection = .japanese
        XCTAssertEqual(launch(["en-US"]).resolved, .japanese)
        language.selection = .english
        language.selection = .english
        XCTAssertEqual(launch(["ja-JP"]).resolved, .english)
        language.selection = .system
        XCTAssertEqual(launch(["ja"]).selection, .system)
        XCTAssertEqual(events, [.japanese, .english, .system])
    }

    @MainActor func testSwitchingUsesTheSelectedLanguageAndKeepsUserTextLiteral() throws {
        let previous = AppLanguage.shared.selection
        defer { AppLanguage.shared.selection = previous }
        let userText = "abc %@ %1$@ 50% 田中"
        for selection in [AppLanguage.Selection.japanese, .english, .japanese] {
            AppLanguage.shared.selection = selection
            let english = selection == .english
            XCTAssertEqual(LibrarySection.home.title, english ? "Home" : "ホーム")
            XCTAssertEqual(PasteTab.history.title, english ? "Clipboard History" : "コピー履歴")
            XCTAssertEqual(EditorTool.redact.title, english ? "Redact" : "塗りつぶし秘匿")
            XCTAssertEqual(ShotMascot.name, english ? "Wankoro" : "わんころ")
            XCTAssertEqual(L("%@ — 編集済み", userText), userText + (english ? " — Edited" : " — 編集済み"))
            XCTAssertEqual(L("%@件中 %@件選択", "5", "2"), english ? "2 of 5 selected" : "5件中 2件選択")
            XCTAssertEqual(LF("%@件", 1), english ? "1 item" : "1件")
            XCTAssertEqual(LF("%@件", 0), english ? "0 items" : "0件")
            XCTAssertEqual(LF("%@件", 5), english ? "5 items" : "5件")
            XCTAssertEqual(try SnippetTemplate(L("{{input name=\"宛名\" default=\"ご担当者\"}}")).render(),
                           english ? "Team" : "ご担当者")
        }
    }

    func testBundledTranslationsCoverEveryLiteralAndCount() throws {
        let url = try XCTUnwrap(WacoStrings.english?.url(forResource: "Localizable", withExtension: "strings"))
        let entries = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let catalog = try XCTUnwrap(entries as? [String: String])
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/HSShot")
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in source.matches(of: #/\b(LF?)\("((?:[^"\\]|\\.)*)"/#) {
                let key = try JSONDecoder().decode(String.self, from: Data("\"\(match.2)\"".utf8))
                let keys = match.1 == "LF" ? [key, key + ".plural"] : [key]
                for entry in keys {
                    XCTAssertFalse(catalog[entry]?.isEmpty ?? true, "\(file.lastPathComponent) • \(entry)")
                }
            }
        }
        let labels = LibrarySection.allCases.map(\.rawValue) + PasteTab.allCases.map(\.rawValue)
            + PasteSeparator.allCases.map(\.rawValue)
        for label in labels { XCTAssertNotNil(catalog[label], label) }
        for (key, translation) in catalog {
            let expected = key.matches(of: #/%@/#).count
            let placeholders = translation.matches(of: #/%(?:(\d+)\$)?@/#)
            XCTAssertEqual(placeholders.count, expected, key)
            let indices = placeholders.enumerated().map { index, match in
                match.1.flatMap { Int($0) } ?? index + 1
            }
            XCTAssertEqual(indices.sorted(), Array(1..<(expected + 1)), key)
            XCTAssertFalse(translation.contains(#/[ぁ-んァ-ヶ一-龠]/#), key)
        }
    }
}
