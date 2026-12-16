import AppKit
import XCTest
@testable import HSShot

@MainActor
final class AreaRetakeTests: XCTestCase {
    private final class Camera: ScreenshotCapturing {
        var calls: [(mode: CaptureMode, delay: Double, target: AreaTarget, purpose: CapturePurpose)] = []
        var next: CaptureService.CapturedFile?
        var error: Error?

        func captureFile(_ mode: CaptureMode, delay: Double, target: AreaTarget,
                         purpose: CapturePurpose) async throws -> CaptureService.CapturedFile? {
            calls.append((mode, delay, target, purpose))
            if let error { throw error }
            defer { next = nil }
            return next
        }
    }

    private func capture(in root: URL, display: CGDirectDisplayID, color: NSColor = .red) throws -> CaptureService.CapturedFile {
        let context = try XCTUnwrap(EditorRenderer.context(width: 160, height: 120))
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let file = root.appendingPathComponent(UUID().uuidString + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
        return .init(url: file, region: CaptureRegion(displayID: display, pointSize: CGSize(width: 600, height: 500),
            pixelSize: CGSize(width: 1200, height: 1000), pixelRect: CGRect(x: 257, y: 319, width: 160, height: 120)))
    }

    private func withCamera(_ body: (AppModel, Camera, URL) async throws -> Void) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let camera = Camera()
        let library = try LibraryStore(root: root.appendingPathComponent("Library"))
        let board = NSPasteboard.withUniqueName()
        board.setString("existing content", forType: .string)
        let model = AppModel(library: library, captureService: camera, capturePasteboard: board, recognizeForSearch: { _ in "" })
        let original = (model.autoCopy, model.showQuickAccess, model.captureDelay)
        model.autoCopy = false
        model.showQuickAccess = true
        model.captureDelay = 3
        let clipboard = board.changeCount
        defer {
            (model.autoCopy, model.showQuickAccess, model.captureDelay) = original
            XCTAssertEqual(board.changeCount, clipboard)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        }
        try await body(model, camera, root)
    }

    private func waitForCapture(_ model: AppModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isBusy && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(model.isBusy)
    }

    func testEachPreviewRetainsItsOwnAreaAndRecapturesAreNewItems() async throws {
        try await withCamera { model, camera, root in
            var previews: [QuickAccessPreviewState] = []
            model.showQuickPanel = { previews.append(QuickAccessPreviewState(item: $0, retake: $1)) }
            model.recaptureLastArea()
            XCTAssertTrue(camera.calls.isEmpty)
            for display: CGDirectDisplayID in [42, 99] {
                camera.next = try capture(in: root, display: display)
                model.capture(.area)
                model.recaptureLastArea() // Ignore overlapping requests.
                try await waitForCapture(model)
            }
            let first = try XCTUnwrap(previews.first)
            let firstArea = try XCTUnwrap(first.retake)
            let latest = try XCTUnwrap(model.lastArea)
            XCTAssertEqual(camera.calls.count, 2)
            XCTAssertEqual(camera.calls.first?.target, .select(previous: nil))
            XCTAssertEqual(camera.calls.last?.target, .select(previous: firstArea.region))
            XCTAssertEqual(latest.region.displayID, 99)
            XCTAssertEqual(firstArea.region.displayID, 42)
            XCTAssertEqual(firstArea.dimensions, "160 × 120 px")
            camera.next = try capture(in: root, display: 99)
            model.recaptureLastArea()
            try await waitForCapture(model)
            XCTAssertEqual(camera.calls.last?.target, .fixed(latest.region))
            camera.next = try capture(in: root, display: 42, color: .green)
            model.recapture(first)
            try await waitForCapture(model)
            XCTAssertEqual(camera.calls.last?.target, .fixed(firstArea.region))
            XCTAssertEqual(camera.calls.last?.delay, 3)
            XCTAssertEqual(camera.calls.last?.purpose, .standard)
            XCTAssertEqual(model.lastArea?.region, firstArea.region)
            XCTAssertEqual(Set(previews.map { $0.item.id }).count, 4)
            XCTAssertEqual(try LibraryStore(root: model.library.root).items.count, 4)
            XCTAssertNil(AppModel(library: model.library, recognizeForSearch: { _ in "" }).lastArea)
        }
    }

    func testCancelErrorNonAreaAndOCRDoNotReplaceTheLastSuccessfulArea() async throws {
        try await withCamera { model, camera, root in
            var restoration: [Bool] = []
            model.restoreAfterCapture = { restoration.append($0) }
            camera.next = try capture(in: root, display: 10)
            model.capture(.area)
            try await waitForCapture(model)
            let last = try XCTUnwrap(model.lastArea)
            model.capture(.area, purpose: .textRecognition)
            try await waitForCapture(model)
            XCTAssertEqual(camera.calls.last?.target, .select(previous: nil))
            let window = try capture(in: root, display: 20)
            camera.next = .init(url: window.url, region: nil)
            model.capture(.window)
            try await waitForCapture(model)
            model.recaptureLastArea() // Cancelled.
            try await waitForCapture(model)
            XCTAssertNil(model.errorMessage)
            camera.error = CaptureError.failed("ディスプレイが見つかりません")
            model.recaptureLastArea()
            try await waitForCapture(model)
            XCTAssertEqual(restoration, [false, true, false, true, true])
            XCTAssertEqual(model.lastArea, last)
            XCTAssertEqual(model.library.items.count, 2)
            XCTAssertTrue(model.errorMessage?.contains("ディスプレイ") == true)
            model.scrollingActive = true
            model.recaptureLastArea()
            XCTAssertFalse(model.isBusy)
        }
    }

    func testSharingCannotBecomeAnUnprotectedSuggestionOrAutoCopy() async throws {
        try await withCamera { model, camera, root in
            model.autoCopy = true
            model.showQuickPanel = { _, _ in XCTFail("Never preview the protected original") }
            for attempt in 0...1 {
                camera.next = try capture(in: root, display: 15)
                if attempt == 0 { model.capture(.area, purpose: .sharing) }
                else { model.recaptureLastArea() }
                try await waitForCapture(model)
                let area = try XCTUnwrap(model.lastArea)
                XCTAssertTrue(area.forSharing)
                XCTAssertNil(area.suggestion(for: .standard))
                XCTAssertEqual(area.suggestion(for: .sharing), area.region)
                XCTAssertEqual(camera.calls.last?.purpose, .sharing)
                let preview = try XCTUnwrap(model.activeEditorPreviews.values.first)
                XCTAssertEqual(preview.retake, area)
                XCTAssertEqual(preview.item.isProtectedSource, true)
                try editor(for: preview).close()
            }
            XCTAssertEqual(model.library.items.count, 2)
        }
    }

    func testRetakeReusesEditableAnnotationsOnNewPixelsWithIndependentUndoAndProtectedDraft() async throws {
        try await withCamera { model, camera, root in
            var preview: QuickAccessPreviewState?
            model.showQuickPanel = { preview = QuickAccessPreviewState(item: $0, retake: $1) }
            camera.next = try capture(in: root, display: 15)
            model.capture(.area)
            try await waitForCapture(model)
            let old = try XCTUnwrap(preview)
            let doc = try old.prepareDocument(using: model.library)
            let mask = EditorAnnotation(tool: .redact, points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 60)],
                                        color: .clear, width: 1)
            doc.add(mask)
            doc.crop(to: CGRect(x: 5, y: 5, width: 130, height: 100))
            doc.setPadding(8)
            let edited = try model.saveEditedImage(XCTUnwrap(doc.exportedImage()), original: old.item, document: doc, updating: old)
            let previousFile = model.library.url(for: edited)
            let bytes = try Data(contentsOf: previousFile)
            model.autoCopy = true
            camera.next = try capture(in: root, display: 15, color: .green)
            model.recapture(old)
            try await waitForCapture(model)

            XCTAssertEqual(camera.calls.last?.purpose, .sharing)
            let fresh = try XCTUnwrap(model.activeEditorPreviews.values.first)
            let controller = try editor(for: fresh)
            defer { controller.close() }
            XCTAssertEqual(fresh.item.isProtectedSource, true)
            XCTAssertEqual(fresh.retake?.region, old.retake?.region)
            let copy = try XCTUnwrap(fresh.document)
            XCTAssertFalse(doc === copy)
            XCTAssertEqual(copy.state.annotations.first?.id, mask.id)
            XCTAssertEqual(copy.state.crop, doc.state.crop)
            XCTAssertEqual(copy.state.padding, 8)
            copy.undo()
            XCTAssertTrue(copy.state.annotations.isEmpty)
            XCTAssertNil(copy.state.crop)
            copy.redo()
            try controller.flushAutosave()
            XCTAssertEqual(fresh.item.isDraft, true)
            XCTAssertEqual(fresh.item.isProtectedSource, true)
            XCTAssertFalse(fresh.item.availableToPastePanel)
            let restored = try XCTUnwrap(model.library.editableProject(for: fresh.item)).restore()
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(restored.exportedImage()?.cgImage(forProposedRect: nil, context: nil, hints: nil)))
            XCTAssertEqual(bitmap.pixelsWide, 146)
            XCTAssertEqual(bitmap.pixelsHigh, 116)
            // Image annotations count from the bottom, bitmap rows from the top.
            // Crop starts at 5 and padding adds 8, so mask y=20...60 becomes rows 53..<93.
            for row in [52, 53, 72, 92, 93] {
                let pixel = try XCTUnwrap(bitmap.colorAt(x: 45, y: row)?.usingColorSpace(.deviceRGB))
                XCTAssertEqual(pixel.greenComponent, (53..<93).contains(row) ? 0 : 1, accuracy: 0.01)
                XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
            }
            try controller.completeEditing()
            XCTAssertEqual(preview?.item.isProtectedSource, false)
            XCTAssertEqual(preview?.retake?.forSharing, true)
            XCTAssertEqual(try Data(contentsOf: previousFile), bytes)
            XCTAssertEqual(old.item, edited)
        }
    }

    private func editor(for preview: QuickAccessPreviewState) throws -> EditorWindowController {
        try XCTUnwrap(NSApp.windows.first { $0.title == "\(preview.originalItem.title) — Waco" && $0.isVisible }?.delegate as? EditorWindowController)
    }
}
