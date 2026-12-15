import SwiftUI
import XCTest
@testable import HSShot

final class PasteLengthFilterTests: XCTestCase {
    func testDefaultIncludesAllKindsAndClearingRestoresNonTextItems() {
        var filter = PasteLengthFilter()
        XCTAssertFalse(filter.isActive)
        for kind in ClipKind.allCases {
            XCTAssertTrue(filter.includes(ClipItem(kind: kind)))
        }
        var image = ClipItem(kind: .image)
        image.ocr = "東京"
        let file = ClipItem(kind: .files, files: [URL(fileURLWithPath: "/tmp/東京")])
        filter = PasteLengthFilter(maximum: 100)
        XCTAssertTrue(filter.isActive)
        XCTAssertFalse(filter.includes(image))
        XCTAssertFalse(filter.includes(file))
        filter = PasteLengthFilter()
        XCTAssertTrue(filter.includes(image))
        XCTAssertTrue(filter.includes(file))
    }

    func testInclusiveBoundsCountWholeCharactersIncludingWhitespace() {
        let value = "東京👨‍👩‍👧‍👧🇯🇵か\u{3099} \n"
        let exact = PasteLengthFilter(minimum: 7, maximum: 7)
        XCTAssertTrue(exact.includes(ClipItem(kind: .text, text: value)))
        XCTAssertFalse(exact.includes(ClipItem(kind: .text, text: String(value.dropLast()))))
        XCTAssertFalse(exact.includes(ClipItem(kind: .text, text: value + "。")))
        XCTAssertTrue(exact.includes(ClipItem(kind: .color, text: "#A0B0C0")))
        let url = ClipItem(kind: .url, text: "https://例.jp")
        XCTAssertTrue(PasteLengthFilter(minimum: 12).includes(url))
        XCTAssertFalse(PasteLengthFilter(maximum: 11).includes(url))
        XCTAssertTrue(PasteLengthFilter(maximum: 12).includes(url))
    }

    func testNumericInputsSupportOpenBoundsFullWidthDigitsAndRejectInvalidRanges() {
        XCTAssertEqual(PasteLengthFilter(minimumText: "", maximumText: ""), PasteLengthFilter())
        XCTAssertEqual(PasteLengthFilter(minimumText: " ３ ", maximumText: ""), PasteLengthFilter(minimum: 3))
        XCTAssertEqual(PasteLengthFilter(minimumText: "", maximumText: "0"), PasteLengthFilter(maximum: 0))
        XCTAssertEqual(PasteLengthFilter(minimumText: "20", maximumText: "20"),
                       PasteLengthFilter(minimum: 20, maximum: 20))
        XCTAssertNil(PasteLengthFilter(minimumText: "21", maximumText: "20"))
        for text in ["-3", "0.1", "10字", String(PasteLengthFilter.limit + 1), String(repeating: "9", count: 30)] {
            XCTAssertNil(PasteLengthFilter(minimumText: text, maximumText: ""))
            XCTAssertNil(PasteLengthFilter(minimumText: "", maximumText: text))
        }
    }

    func testTextLengthUpdatesAfterEditingAndDecodingPlainStringArchives() throws {
        var item = ClipItem(kind: .text, text: "原文")
        let original = item
        item.text.append("🙋🏽‍♀️")
        XCTAssertEqual(original.textCount, 2)
        XCTAssertEqual(item.textCount, 3)
        let encoded = try PropertyListEncoder().encode(item)
        let fields = try XCTUnwrap(PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any])
        XCTAssertEqual(fields["text"] as? String, item.text)
        XCTAssertNil(fields["textCount"])
        let decoded = try PropertyListDecoder().decode(ClipItem.self, from: encoded)
        XCTAssertEqual(decoded, item)
        XCTAssertTrue(PasteLengthFilter(minimum: 3, maximum: 3).includes(decoded))
    }

    @MainActor func testButtonFitsNarrowToolbarWithLongBounds() {
        _ = NSApplication.shared
        for filter in [PasteLengthFilter(), PasteLengthFilter(minimum: 100_000, maximum: 1_000_000)] {
            let host = NSHostingView(rootView: PasteLengthButton(filter: .constant(filter)))
            XCTAssertLessThanOrEqual(host.fittingSize.width, 90)
        }
    }
}
