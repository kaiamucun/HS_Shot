import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import HSShot

final class PastePreviewTests: XCTestCase {
    @MainActor func testPreviewSelectionOnlyCopiesDisplayedTextAndRejectsStaleRows() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let suite = "HSShot.PreviewTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        }
        defaults.set(true, forKey: "clipboard.temporary")
        let vault = LocalVault(directory: directory.appendingPathComponent("vault"), key: SymmetricKey(size: .bits256))
        let store = ClipboardStore(vault: vault, defaults: defaults, pasteboard: board,
                                   currentSource: { "org.example.dummy" }, recognize: { _ in "" })
        let library = try LibraryStore(root: directory.appendingPathComponent("images"))
        let panel = PastePanelController(model: AppModel(library: library, recognizeForSearch: { _ in "" }),
                                         store: store, snippets: SnippetStore(vault: vault),
                                         shortcuts: PasteShortcuts(defaults: defaults), board: { board })
        store.start()
        defer { panel.stop() }
        let item = ClipItem(kind: .text, text: "東京 今日のご案内\n詳細はこちら。東京駅にて開催します。")
        store.insert(item)
        panel.query = "東京"
        panel.selection.focus(item.id)
        let host = NSHostingView(rootView: PastePreview(row: .clip(item), library: library, controller: panel))
        let size = NSSize(width: 475, height: 275)
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        func findText(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, !text.isEditable { return text }
            for child in view.subviews {
                if let text = findText(child) { return text }
            }
            return nil
        }
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            if findText(host) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let view = try XCTUnwrap(findText(host))
        XCTAssertEqual(view.string, item.text)
        XCTAssertGreaterThan(view.frame.width, 100)
        XCTAssertGreaterThan(view.frame.height, 5)
        XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1)
        XCTAssertLessThanOrEqual(host.fittingSize.height, size.height + 1)
        XCTAssertNotNil(view.textStorage?.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        let range = (item.text as NSString).range(of: "東京駅")
        XCTAssertNotNil(view.textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil))
        view.setSelectedRange(range)
        view.copy(nil)
        XCTAssertEqual(board.string(forType: .string), "東京駅")
        XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        let change = board.changeCount
        store.remove([item.id])
        view.copy(nil)
        XCTAssertEqual(board.changeCount, change)
    }

    func testLiteralSearchReturnsOriginalUTF16RangesWithJapaneseAndEmoji() {
        let value = "🪴  café / ＣＡＦＥ / cafe\u{301}（東京）"
        let matches = PastePreviewMatches(text: value, query: "CAFE")
        let source = value as NSString
        XCTAssertEqual(matches.ranges.map(source.substring(with:)), ["café", "ＣＡＦＥ", "cafe\u{301}"])
        XCTAssertEqual(matches.ranges.first?.location, 4)
        XCTAssertFalse(matches.truncated)
        XCTAssertTrue(PastePreviewMatches(text: value, query: "").ranges.isEmpty)
        XCTAssertEqual(PastePreviewMatches(text: "東京 (.*) 文字", query: "(.*)").ranges.count, 1)
    }

    func testNonOverlappingMatchesAndExactLimit() {
        let exact = PastePreviewMatches(text: "xxxxx", query: "xx", limit: 2)
        XCTAssertEqual(exact.ranges, [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
        XCTAssertFalse(exact.truncated)
        let over = PastePreviewMatches(text: String(repeating: "東京", count: 502), query: "東京")
        XCTAssertTrue(over.truncated)
        XCTAssertEqual(over.ranges.count, 500)
        XCTAssertNil(over.page(at: 500).current)
    }

    func testLongPasteShowsEachHitWithoutSplittingComposedCharacters() throws {
        let padding = String(repeating: "ぎ👨‍👩‍👧‍👧🇯🇵", count: 3_000)
        let source = "開始 画像" + padding + "画像" + padding + "画像"
        let matches = PastePreviewMatches(text: source, query: "画像")
        XCTAssertEqual(matches.ranges.count, 3)
        for index in matches.ranges.indices {
            let page = matches.page(at: index, maximum: 100)
            XCTAssertTrue(page.partial)
            XCTAssertLessThanOrEqual(page.text.utf16.count, 100)
            XCTAssertFalse(page.text.contains("\u{FFFD}"))
            let active = try XCTUnwrap(page.current)
            XCTAssertEqual((page.text as NSString).substring(with: active), "画像")
            XCTAssertEqual(page.ranges, [active])
        }
    }

    func testFilesImagesAndRenderedCapturesUseOnlySearchableContent() {
        let files = ClipItem(kind: .files, files: [URL(fileURLWithPath: "/tmp/tests/甲.txt"), URL(fileURLWithPath: "/tmp/tests/乙.pdf")])
        let paths = PasteEntry.clip(files).previewText(query: "乙", renderedText: { _ in nil })
        XCTAssertEqual(paths, "/tmp/tests/甲.txt\n/tmp/tests/乙.pdf")
        var clip = ClipItem(kind: .image)
        clip.ocr = "OCRの結果"
        XCTAssertEqual(PasteEntry.clip(clip).previewText(query: "OCR", renderedText: { _ in nil }), clip.ocr)
        var item = CaptureItem(id: UUID(), title: "東京の撮影", filename: "test.png", kind: .image,
                               createdAt: Date(), width: 8, height: 8, byteCount: 100, isFavorite: false)
        func blocked(_ item: CaptureItem) {
            XCTAssertEqual(PasteEntry.capture(item).previewText(query: "東京") { _ in
                XCTFail("Protected, unknown or draft pixels should not be indexed for previews")
                return "秘密"
            }, "")
        }
        blocked(item)
        item.isProtectedSource = true
        blocked(item)
        item.isProtectedSource = false
        item.isDraft = true
        blocked(item)
        item.isDraft = false
        XCTAssertEqual(PasteEntry.capture(item).previewText(query: "東京") { _ in "東京駅" }, "東京の撮影\n\n東京駅")
        XCTAssertEqual(PasteEntry.capture(item).previewText(query: "駅") { _ in "東京駅" }, "東京駅")
    }
}
