import AppKit
import XCTest
@testable import HSShot

final class LibraryTextIndexTests: XCTestCase {
    @MainActor
    func testExistingImageAndNewCapturesAreSearchableByRenderedTextAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(root: root)
        let existing = try library.add(image: renderedImage("請求番号 2026"), title: "月曜日")
        let model = AppModel(library: library)
        let query = "2026"
        model.search = query
        try await waitForIndex(model)

        XCTAssertEqual(model.filteredItems.map(\.id), [existing.id])
        model.search = "請求"
        XCTAssertEqual(model.filteredItems.map(\.id), [existing.id])
        model.section = .favorites
        XCTAssertTrue(model.filteredItems.isEmpty)
        try library.toggleFavorite(existing.id)
        XCTAssertEqual(model.filteredItems.map(\.id), [existing.id])

        model.section = .all
        let added = try library.add(image: renderedImage("ORDER 8012"), title: "火曜日")
        try await waitForIndex(model)
        model.search = "order"
        XCTAssertEqual(model.filteredItems.map(\.id), [added.id])
        model.search = "月曜"
        XCTAssertEqual(model.filteredItems.map(\.id), [existing.id])

        let restored = AppModel(library: try LibraryStore(root: root)) { _ in
            XCTFail("A restart should reuse completed OCR for unchanged images")
            return ""
        }
        restored.search = query
        try await waitForIndex(restored)
        XCTAssertEqual(restored.filteredItems.map(\.id), [existing.id])
    }

    @MainActor
    func testDraftReplacementSearchesOnlyVisiblePixelsAndPurgesPreviousCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(root: root)
        let image = try renderedImage("PRIVATE 8091")
        let document = try XCTUnwrap(EditorDocument(image: image))
        let project = try EditorProject(document: document, sourceTitle: "原稿")
        let draft = try library.saveDraft(image: image, project: project, title: "下書き")
        let model = AppModel(library: library)
        model.search = "8091"
        try await waitForIndex(model)
        XCTAssertEqual(model.filteredItems.map(\.id), [draft.id])

        let revised = try library.saveDraft(image: renderedImage("APPROVED 4302"), project: project,
                                            title: "下書き", replacing: draft.id)
        // The editable project still contains the first original, but only the replacement PNG is visible.
        XCTAssertEqual(draft.id, revised.id)
        XCTAssertTrue(model.filteredItems.isEmpty)
        try await waitForIndex(model)
        XCTAssertTrue(model.filteredItems.isEmpty)
        model.search = "4302"
        XCTAssertEqual(model.filteredItems.map(\.id), [draft.id])
        try library.delete(draft.id)
        XCTAssertTrue(model.filteredItems.isEmpty)
        let caches = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".ocr-search-v1").path)
        XCTAssertTrue(caches.isEmpty)
    }

    @MainActor
    func testLateOCRResultCannotRepopulateDeletedCaptureOrReplacedDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(root: root)
        let image = try renderedImage("OLD")
        let document = try XCTUnwrap(EditorDocument(image: image))
        let project = try EditorProject(document: document, sourceTitle: "原稿")
        let draft = try library.saveDraft(image: image, project: project, title: "下書き")
        let began = expectation(description: "original OCR began")
        let gate = OCRGate()
        let model = AppModel(library: library) { url in
            guard url.lastPathComponent == draft.filename else { return "公開版" }
            return await gate.wait(afterStarting: began)
        }
        model.search = "機密"
        await fulfillment(of: [began], timeout: 5)
        let latest = try library.saveDraft(image: image, project: project, title: "下書き", replacing: draft.id)
        await gate.resume()
        try await waitForIndex(model)

        XCTAssertTrue(model.filteredItems.isEmpty)
        model.search = "公開版"
        XCTAssertEqual(model.filteredItems.map(\.id), [latest.id])
        let cacheDirectory = root.appendingPathComponent(".ocr-search-v1")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path), [latest.filename + ".txt"])

        let added = try library.add(image: image, title: "一時的")
        try library.delete(added.id)
        try await waitForIndex(model)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path), [latest.filename + ".txt"])
    }

    @MainActor private func waitForIndex(_ model: AppModel) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while model.textIndex.isIndexing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.textIndex.isIndexing, "OCR did not complete")
    }

    @MainActor private func renderedImage(_ text: String) throws -> NSImage {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 720, pixelsHigh: 120,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 720, height: 120).fill()
        (text as NSString).draw(at: NSPoint(x: 30, y: 30),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 42), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: .zero)
    }
}

private actor OCRGate {
    var completion: CheckedContinuation<String, Never>?
    func wait(afterStarting began: XCTestExpectation) async -> String {
        await withCheckedContinuation { continuation in
            completion = continuation
            began.fulfill()
        }
    }
    func resume() {
        completion?.resume(returning: "機密")
        completion = nil
    }
}
