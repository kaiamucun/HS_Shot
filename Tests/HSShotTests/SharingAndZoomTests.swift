import AppKit
import XCTest
@testable import HSShot

final class SharingAndZoomTests: XCTestCase {
    @MainActor private func fixture(width: Int = 80, height: Int = 60) throws -> NSImage {
        let context = try XCTUnwrap(EditorRenderer.context(width: width, height: height))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try XCTUnwrap(context.makeImage())
        return NSImage(cgImage: pixels, size: NSSize(width: width, height: height))
    }

    @MainActor func testShareCaptureOpensEditorWithoutCopyingOriginal() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(root: root)
        let item = try library.add(image: fixture(), title: UUID().uuidString)
        let model = AppModel(library: library)
        let previous = model.autoCopy
        model.autoCopy = true
        defer { model.autoCopy = previous }
        let initialClipboard = NSPasteboard.general.changeCount
        model.captureFinished(item, purpose: .sharing)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == "\(item.title) — HS Shot" })
        defer { window.close() }
        XCTAssertTrue(model.activeEditorPreviews.values.contains { $0.item.id == item.id && $0.isEditing })
        XCTAssertEqual(NSPasteboard.general.changeCount, initialClipboard)
    }

    @MainActor func testOnlyFlattenedPNGIsCopiedAfterSuccessfulSave() throws {
        _ = NSApplication.shared
        let document = try XCTUnwrap(EditorDocument(image: fixture()))
        document.add(EditorAnnotation(tool: .redact, points: [CGPoint(x: 5, y: 5), CGPoint(x: 75, y: 55)], color: .clear, width: 1))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Existing clipboard", forType: .string)
        var failSave = true
        var saves = 0
        let controller = EditorWindowController(document: document, title: "共有用", forSharing: true, onSave: { _ in
            if failSave { throw LibraryError.missingFile }
            saves += 1
        }, onClose: {})
        defer { controller.window?.close() }
        XCTAssertThrowsError(try controller.completeEditing(copyTo: board))
        XCTAssertEqual(board.string(forType: .string), "Existing clipboard")
        failSave = false
        try controller.completeEditing(copyTo: board)
        XCTAssertEqual(saves, 1)
        // AppKit can additionally advertise TIFF conversions for a PNG.
        XCTAssertNil(board.string(forType: .string))
        XCTAssertNil(board.data(forType: .fileURL))
        XCTAssertEqual(board.pasteboardItems?.count, 1)
        let bitmap = try XCTUnwrap(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        let color = try XCTUnwrap(bitmap.colorAt(x: 40, y: 30)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(color.redComponent, 0, accuracy: 0.01)
        XCTAssertEqual(color.greenComponent, 0, accuracy: 0.01)
        XCTAssertEqual(color.blueComponent, 0, accuracy: 0.01)
        XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.01)
    }

    @MainActor func testZoomedPanMapsClicksToImagePixelsAndReturnsToFit() throws {
        let document = try XCTUnwrap(EditorDocument(image: fixture(width: 800, height: 1600)))
        let canvas = AnnotationCanvas(document: document)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 450)
        let fit = canvas.imageRect
        canvas.zoom = .actual
        XCTAssertEqual(canvas.imageRect.size, CGSize(width: 800, height: 1600))
        canvas.zoom = .double
        XCTAssertEqual(canvas.imageRect.size, CGSize(width: 1600, height: 3200))
        canvas.pan(by: CGPoint(x: 100_000, y: 100_000))
        XCTAssertEqual(canvas.imageRect.origin, CGPoint(x: 32, y: 32))
        document.tool = .number
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 72, y: 112),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        canvas.mouseDown(with: click)
        XCTAssertEqual(document.state.annotations.first?.points.first, CGPoint(x: 20, y: 40))
        canvas.pan(by: CGPoint(x: -100_000, y: -100_000))
        XCTAssertEqual(canvas.imageRect.maxX, canvas.bounds.maxX - 32)
        XCTAssertEqual(canvas.imageRect.maxY, canvas.bounds.maxY - 32)
        canvas.zoom = .fit
        XCTAssertEqual(canvas.imageRect, fit)
        XCTAssertEqual(document.state.annotations.count, 1)
    }

    @MainActor func testActualSizeUsesBackingPixelsAndOptionDragOnlyPans() throws {
        _ = NSApplication.shared
        let document = try XCTUnwrap(EditorDocument(image: fixture(width: 801, height: 1601)))
        document.tool = .redact
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = AnnotationCanvas(document: document)
        window.contentView = canvas
        defer { window.close() }
        canvas.zoom = .actual
        XCTAssertEqual(canvas.imageRect.height * window.backingScaleFactor, 1601, accuracy: 0.001)
        let pixelOrigin = canvas.convertToBacking(canvas.imageRect.origin)
        XCTAssertEqual(pixelOrigin.x, pixelOrigin.x.rounded(), accuracy: 0.001)
        XCTAssertEqual(pixelOrigin.y, pixelOrigin.y.rounded(), accuracy: 0.001)
        let start = canvas.imageRect.origin.y
        func mouse(_ type: NSEvent.EventType, y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: 200, y: y),
                modifierFlags: [.option], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown, y: 120))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, y: 160))
        canvas.mouseUp(with: try mouse(.leftMouseUp, y: 160))
        XCTAssertEqual(canvas.imageRect.origin.y, start + 40, accuracy: 0.001)
        XCTAssertTrue(document.state.annotations.isEmpty)
        XCTAssertFalse(document.canUndo)
    }
}
