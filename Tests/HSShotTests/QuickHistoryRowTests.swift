import SwiftUI
import XCTest
@testable import HSShot

final class QuickHistoryRowTests: XCTestCase {
    func testQuickTitleShowsMatchingTextBeyondTheFirstLineWithoutChangingTheCopy() {
        let value = String(repeating: "🐕‍🦺散歩", count: 1000) + "\nTokyo\n駅で集合"
        let row = PasteEntry.clip(ClipItem(kind: .text, text: value))
        let title = row.quickTitle(matching: " tokyo ")
        let text = String(title.characters)
        XCTAssertTrue(text.hasPrefix("…"))
        XCTAssertTrue(text.hasSuffix("Tokyo 駅で集合"))
        XCTAssertFalse(text.contains("\n"))
        XCTAssertLessThan(text.count, 100)
        let hits = title.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        XCTAssertEqual(hits.map { String(title[$0.range].characters) }, ["Tokyo"])
        XCTAssertEqual(String(row.quickTitle(matching: " ").characters), row.title)
        XCTAssertEqual(row.previewText(query: "", renderedText: { _ in nil }), value)
    }

    func testQuickTitleFindsOCRAndLaterFilePaths() {
        var image = ClipItem(kind: .image)
        image.ocr = String(repeating: "画像", count: 300) + " 受付番号 24"
        let ocr = PasteEntry.clip(image).quickTitle(matching: "受付番号")
        XCTAssertTrue(String(ocr.characters).contains("受付番号 24"))

        let files = ClipItem(kind: .files, files: [URL(fileURLWithPath: "/tmp/one"),
                                                  URL(fileURLWithPath: "/tmp/報告書/二件目.pdf")])
        let path = PasteEntry.clip(files).quickTitle(matching: "報告書")
        XCTAssertTrue(String(path.characters).contains("報告書/二件目.pdf"))
    }
}
