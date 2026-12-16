import AppKit
import XCTest
@testable import HSShot

@MainActor
final class AnnotationPrecisionTests: XCTestCase {
    private func canvas(_ annotation: EditorAnnotation) throws -> AnnotationCanvas {
        _ = NSApplication.shared
        let context = try XCTUnwrap(EditorRenderer.context(width: 160, height: 120))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        let image = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: CGSize(width: 80, height: 60))
        let document = try XCTUnwrap(EditorDocument(image: image))
        document.add(annotation)
        document.select(annotation.id)
        let canvas = AnnotationCanvas(document: document)
        canvas.frame = CGRect(x: 0, y: 0, width: 384, height: 304)
        return canvas
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in canvas: AnnotationCanvas, clicks: Int = 1) throws -> NSEvent {
        let rect = canvas.imageRect
        let scale = rect.width / CGFloat(canvas.document.base.width)
        let location = CGPoint(x: rect.minX + point.x * scale, y: rect.minY + point.y * scale)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
    }

    private func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }

    func testEveryBoxCornerResizesInOneUndoStepEvenWhenDrawnBackwards() throws {
        for tool in [EditorTool.rectangle, .ellipse, .highlight, .redact, .pixelate] {
            for x in [40, 120] {
                for y in [30, 90] {
                    let shape = EditorAnnotation(tool: tool, points: [CGPoint(x: 120, y: 30), CGPoint(x: 40, y: 90)],
                                                 color: .white, width: 6)
                    let canvas = try canvas(shape)
                    let document = canvas.document
                    canvas.zoom = .quadruple
                    canvas.pan(by: CGPoint(x: 5, y: 5))
                    let revision = document.revision
                    let start = CGPoint(x: x, y: y)
                    let end = CGPoint(x: x == 40 ? 35 : 125, y: y == 30 ? 25 : 95)
                    canvas.mouseDown(with: try mouse(.leftMouseDown, start, in: canvas))
                    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: x + 2, y: y + 2), in: canvas))
                    canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, in: canvas))
                    XCTAssertEqual(document.revision, revision)
                    canvas.mouseUp(with: try mouse(.leftMouseUp, end, in: canvas))
                    XCTAssertEqual(document.revision, revision + 1)
                    XCTAssertEqual(document.selectedAnnotation?.id, shape.id)
                    let expected = CGRect(x: x == 40 ? 35 : 40, y: y == 30 ? 25 : 30, width: 85, height: 65)
                    XCTAssertEqual(document.selectedAnnotation?.rect, expected)
                    document.undo()
                    XCTAssertEqual(document.selectedAnnotation?.points, shape.points)
                    document.redo()
                    XCTAssertEqual(document.selectedAnnotation?.rect, expected)
                }
            }
        }
    }

    func testResizedRedactionStaysOpaqueAndSurvivesCroppedDraftRestore() throws {
        let shape = EditorAnnotation(tool: .redact, points: [CGPoint(x: 40, y: 30), CGPoint(x: 100, y: 70)], color: .clear, width: 1)
        let canvas = try canvas(shape)
        let document = canvas.document
        document.crop(to: CGRect(x: 20, y: 20, width: 120, height: 90))
        document.setPadding(4)
        canvas.zoom = .double
        canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 70), in: canvas))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 30, y: 100), in: canvas))
        canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 30, y: 100), in: canvas))
        let restored = try EditorProject(document: document, sourceTitle: "fixture", snapshot: document.autosaveSnapshot).restore()
        XCTAssertEqual(restored.state.annotations.first?.rect, CGRect(x: 30, y: 30, width: 70, height: 70))
        XCTAssertEqual(restored.state.annotations.first?.id, shape.id)
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(restored.exportedImage()?.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        XCTAssertEqual(bitmap.pixelsWide, 128)
        XCTAssertEqual(bitmap.pixelsHigh, 98)
        let covered = try XCTUnwrap(bitmap.colorAt(x: 19, y: 19)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(covered.redComponent, 0, accuracy: 0.01)
        XCTAssertEqual(covered.alphaComponent, 1, accuracy: 0.01)
        let outside = try XCTUnwrap(bitmap.colorAt(x: 90, y: 19)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(outside.redComponent, 0.9)
    }

    func testEdgeHandleCanBeGrabbedOutsideImageAndEscapeDiscardsChange() throws {
        let shape = EditorAnnotation(tool: .pixelate, points: [CGPoint(x: 0, y: 120), CGPoint(x: 60, y: 40)], color: .black, width: 2)
        let canvas = try canvas(shape)
        let revision = canvas.document.revision
        for cancel in [true, false] {
            canvas.document.select(shape.id)
            canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: -1, y: 121), in: canvas))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 10, y: 80), in: canvas))
            if cancel { canvas.keyDown(with: try key(53)) }
            canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 10, y: 80), in: canvas))
            XCTAssertEqual(canvas.document.revision, revision + (cancel ? 0 : 1))
            XCTAssertEqual(canvas.document.state.annotations.first?.rect, cancel ? shape.rect : CGRect(x: 10, y: 40, width: 50, height: 40))
        }
    }

    func testCollapsedResizeDoesNotRemoveMaskAndOvershootClampsToImage() throws {
        let shape = EditorAnnotation(tool: .redact, points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 60)], color: .clear, width: 1)
        let canvas = try canvas(shape)
        let revision = canvas.document.revision
        for end in [CGPoint(x: 10, y: 30), CGPoint(x: 200, y: 160)] {
            canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 80, y: 60), in: canvas))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, in: canvas))
            canvas.mouseUp(with: try mouse(.leftMouseUp, end, in: canvas))
        }
        XCTAssertEqual(canvas.document.revision, revision + 1)
        XCTAssertEqual(canvas.document.selectedAnnotation?.rect, CGRect(x: 10, y: 10, width: 150, height: 110))
        canvas.document.undo()
        XCTAssertEqual(canvas.document.selectedAnnotation?.rect, shape.rect)
    }

    func testPixelateResizePreviewCannotRevealAlreadyRedactedPixels() throws {
        let mosaic = EditorAnnotation(tool: .pixelate, points: [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 40)], color: .white, width: 3)
        let canvas = try canvas(mosaic)
        canvas.document.add(EditorAnnotation(tool: .redact, points: [CGPoint(x: 55, y: 35), CGPoint(x: 105, y: 85)],
                                             color: .clear, width: 1))
        canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 40), in: canvas))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 100), in: canvas))
        let context = try XCTUnwrap(EditorRenderer.context(width: 384, height: 304))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        canvas.draw(canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let preview = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let covered = try XCTUnwrap(preview.colorAt(x: 192, y: 152)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(covered.redComponent, 0, accuracy: 0.01)
        XCTAssertEqual(covered.alphaComponent, 1, accuracy: 0.01)
        let mosaicPixel = try XCTUnwrap(preview.colorAt(x: 130, y: 152)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(mosaicPixel.redComponent, 0.9)
    }

    func testArrowsMoveByPhysicalPixelsAndClampAtEdgesWithoutAddingEmptyUndoSteps() throws {
        let shape = EditorAnnotation(tool: .pen, points: [CGPoint(x: 4, y: 4), CGPoint(x: 12, y: 60), CGPoint(x: 42, y: 80)],
                                     color: .red, width: 3)
        let canvas = try canvas(shape)
        canvas.zoom = .half
        let document = canvas.document
        canvas.keyDown(with: try key(124, [.numericPad, .function]))
        canvas.keyDown(with: try key(126, .shift))
        XCTAssertEqual(document.selectedAnnotation?.points, shape.points.map { CGPoint(x: $0.x + 1, y: $0.y + 10) })
        canvas.keyDown(with: try key(125))
        canvas.keyDown(with: try key(123, .shift))
        XCTAssertEqual(document.selectedAnnotation?.points.first, CGPoint(x: 0, y: 13))
        let revision = document.revision
        canvas.keyDown(with: try key(123))
        XCTAssertEqual(document.revision, revision)
        document.undo()
        XCTAssertEqual(document.selectedAnnotation?.points.first, CGPoint(x: 5, y: 13))
        document.redo()
        XCTAssertEqual(document.selectedAnnotation?.points.first, CGPoint(x: 0, y: 13))
    }

    func testArrowWhileInlineEditingDoesNotMoveText() throws {
        let shape = EditorAnnotation(tool: .text, points: [CGPoint(x: 20, y: 40)], color: .red, width: 3, text: "テスト")
        let canvas = try canvas(shape)
        canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 22, y: 42), in: canvas, clicks: 2))
        let field = try XCTUnwrap(canvas.subviews.first as? NSTextField)
        XCTAssertFalse(canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveLeft(_:))))
        canvas.keyDown(with: try key(124))
        XCTAssertEqual(canvas.document.selectedAnnotation?.points, shape.points)
    }
}
