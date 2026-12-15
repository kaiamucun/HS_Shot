import AppKit
import XCTest
@testable import HSShot

final class EditorTests: XCTestCase {
    private func fixture(width: Int = 80, height: Int = 60) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.systemRed.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    @MainActor func testLanguageSwitchUpdatesOpenEditorWithoutChangingAnnotations() throws {
        _ = NSApplication.shared
        let language = AppLanguage.shared
        let initial = language.selection
        defer { language.selection = initial }
        language.selection = .japanese
        let base = NSImage(cgImage: fixture(width: 480, height: 300), size: .zero)
        let document = try XCTUnwrap(EditorDocument(image: base))
        XCTAssertEqual(document.text, "テキスト")
        document.add(EditorAnnotation(tool: .text, points: [CGPoint(x: 170, y: 130)], color: .white, width: 2, text: "テキスト"))
        let revision = document.revision
        XCTAssertEqual(document.status, "テキストを追加しました")
        let controller = EditorWindowController(document: document, title: "Example", forSharing: true,
                                                onSave: { _ in XCTFail("Unrequested save") }, onClose: {})
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        let host = try XCTUnwrap(window.contentView)
        window.setContentSize(window.minSize)

        func render() throws -> Data {
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
            XCTAssertLessThanOrEqual(host.fittingSize.width, window.minSize.width + 1)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            if let path = ProcessInfo.processInfo.environment["HSSHOT_RENDER_TEST_DIR"], !path.isEmpty {
                let root = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try png.write(to: root.appendingPathComponent("editor-" + language.resolved.rawValue + ".png"))
            }
            return png
        }

        let japanese = try render()
        language.selection = .english
        XCTAssertNotEqual(try render(), japanese)
        XCTAssertEqual(document.text, "Text")
        XCTAssertEqual(document.status, "Text added.")
        XCTAssertEqual(document.autosaveStatus, "Changes are saved automatically")
        XCTAssertEqual(EditorTool.redact.title, "Redact")
        XCTAssertEqual(LF("%@ 個の注釈", 1), "1 annotation")
        XCTAssertEqual(LF("%@ 個の注釈", 2), "2 annotations")
        XCTAssertEqual(document.state.annotations.first?.text, "テキスト")

        document.text = "Text"
        language.selection = .japanese
        XCTAssertEqual(document.text, "Text", "The user entered this exact value")
        XCTAssertEqual(document.status, "テキストを追加しました")
        XCTAssertEqual(document.revision, revision)
        document.undo()
        XCTAssertTrue(document.state.annotations.isEmpty)
    }

    func testExportPreservesPhysicalPixelsWithCropAndPadding() throws {
        let result = try XCTUnwrap(EditorRenderer.render(base: fixture(width: 160, height: 120), annotations: [], crop: CGRect(x: 30, y: 20, width: 90, height: 70), padding: 12, background: .navy))
        XCTAssertEqual(result.width, 114)
        XCTAssertEqual(result.height, 94)
    }

    func testSolidRedactionExportsOpaqueBlackPixels() throws {
        let annotation = EditorAnnotation(tool: .redact, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 50)], color: .clear, width: 1)
        let result = try XCTUnwrap(EditorRenderer.render(base: fixture(), annotations: [annotation], crop: nil, padding: 0, background: .transparent))
        let bitmap = NSBitmapImageRep(cgImage: result)
        let color = try XCTUnwrap(bitmap.colorAt(x: 35, y: 30)?.usingColorSpace(.deviceRGB))
        XCTAssertLessThan(color.redComponent, 0.01)
        XCTAssertLessThan(color.greenComponent, 0.01)
        XCTAssertLessThan(color.blueComponent, 0.01)
        XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.001)
    }

    func testRedactionRemainsOpaqueAfterLaterAnnotationsAndPNGRoundTrip() throws {
        let redaction = EditorAnnotation(tool: .redact, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 50)], color: .clear, width: 1)
        let highlight = EditorAnnotation(tool: .highlight, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 50)], color: .white, width: 5)
        let result = try XCTUnwrap(EditorRenderer.render(base: fixture(), annotations: [redaction, highlight], crop: nil, padding: 0, background: .transparent))
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]))
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
        let color = try XCTUnwrap(decoded.colorAt(x: 35, y: 30)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(color.redComponent, 0, accuracy: 0.001)
        XCTAssertEqual(color.greenComponent, 0, accuracy: 0.001)
        XCTAssertEqual(color.blueComponent, 0, accuracy: 0.001)
        XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.001)
    }

    func testCropUsesBottomLeftCoordinatesWithoutVerticalReversal() throws {
        let context = try XCTUnwrap(EditorRenderer.context(width: 80, height: 60))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 30))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 30, width: 80, height: 30))
        let source = try XCTUnwrap(context.makeImage())
        let output = try XCTUnwrap(EditorRenderer.render(base: source, annotations: [], crop: CGRect(x: 0, y: 0, width: 80, height: 25), padding: 0, background: .transparent))
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: output).colorAt(x: 40, y: 10)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(color.redComponent, 0.99)
        XCTAssertLessThan(color.blueComponent, 0.01)
    }

    func testRendererRejectsEmptyCropAndExcessiveAllocation() {
        XCTAssertNil(EditorRenderer.render(base: fixture(), annotations: [], crop: CGRect(x: 200, y: 200, width: 10, height: 10), padding: 0, background: .transparent))
        XCTAssertNil(EditorRenderer.context(width: 32_768, height: 32_768))
    }


    func testDocumentPreservesRetinaPixelsAndUndoRedoRestoresState() throws {
        try MainActor.assumeIsolated {
            let image = NSImage(cgImage: fixture(width: 160, height: 120), size: NSSize(width: 80, height: 60))
            let document = try XCTUnwrap(EditorDocument(image: image))
            let output = try XCTUnwrap(document.exportedImage()?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertEqual(output.width, 160)
            XCTAssertEqual(output.height, 120)
            document.crop(to: CGRect(x: 10, y: 10, width: 50, height: 40))
            XCTAssertTrue(document.canUndo)
            XCTAssertEqual(document.state.crop?.size, CGSize(width: 50, height: 40))
            document.undo()
            XCTAssertNil(document.state.crop)
            XCTAssertTrue(document.canRedo)
            document.redo()
            XCTAssertEqual(document.state.crop?.size, CGSize(width: 50, height: 40))
        }
    }

    func testInlineTextEnterCommitsAndEscapeCancels() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            document.tool = .text
            let canvas = AnnotationCanvas(document: document)
            canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 200, y: 200), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            canvas.mouseDown(with: event)
            let field = try XCTUnwrap(canvas.subviews.first as? NSTextField)
            field.stringValue = "大切な注釈"
            XCTAssertTrue(canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
            XCTAssertEqual(document.state.annotations.map(\.text), ["大切な注釈"])
            canvas.mouseDown(with: event)
            let cancelled = try XCTUnwrap(canvas.subviews.first as? NSTextField)
            cancelled.stringValue = "取り消す文字"
            XCTAssertTrue(canvas.control(cancelled, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            XCTAssertEqual(document.state.annotations.count, 1)
            XCTAssertTrue(canvas.subviews.isEmpty)
        }
    }


    func testMoveAndDeleteAnnotationsAreUndoableAndRenderAtNewPosition() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            let annotation = EditorAnnotation(tool: .redact, points: [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 40)], color: .black, width: 2)
            document.add(annotation)
            document.select(annotation.id)
            document.moveSelected(by: CGPoint(x: 30, y: 0))
            XCTAssertEqual(document.state.annotations.first?.points.first, CGPoint(x: 40, y: 10))
            let output = try XCTUnwrap(document.exportedImage()?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: output)
            let previous = try XCTUnwrap(bitmap.colorAt(x: 20, y: 35)?.usingColorSpace(.deviceRGB))
            let moved = try XCTUnwrap(bitmap.colorAt(x: 50, y: 35)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(previous.redComponent, 0.9)
            XCTAssertLessThan(moved.redComponent, 0.01)
            document.undo()
            XCTAssertEqual(document.state.annotations.first?.points.first, CGPoint(x: 10, y: 10))
            document.redo()
            XCTAssertEqual(document.state.annotations.first?.points.first, CGPoint(x: 40, y: 10))
            document.removeSelected()
            XCTAssertTrue(document.state.annotations.isEmpty)
            document.undo()
            XCTAssertEqual(document.state.annotations.count, 1)
        }
    }


    func testFailedLibrarySavePropagatesFailureWithoutSuccessStatus() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            let originalStatus = document.status
            var callbackCount = 0
            XCTAssertThrowsError(try document.saveToLibrary { _ in
                callbackCount += 1
                throw NSError(domain: "fixture-disk-full", code: 28)
            })
            XCTAssertEqual(callbackCount, 1)
            XCTAssertEqual(document.status, originalStatus)
            try document.saveToLibrary { _ in callbackCount += 1 }
            XCTAssertEqual(callbackCount, 2)
            XCTAssertEqual(document.status, L("編集した画像を新しい項目としてライブラリに保存しました"))
        }
    }


    func testCanvasDragCreatesOneUndoStepAndDeleteIsUndoable() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            document.add(EditorAnnotation(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 30)], color: .white, width: 2))
            let canvas = AnnotationCanvas(document: document)
            canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            let scale = min(736.0 / 80, 536.0 / 60)
            func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: (800 - 80 * scale) / 2 + point.x * scale, y: (600 - 60 * scale) / 2 + point.y * scale), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 20, y: 20)))
            XCTAssertNotNil(document.selectedAnnotationID)
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 25, y: 20)))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 30, y: 20)))
            canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 30, y: 20)))
            XCTAssertEqual(try XCTUnwrap(document.state.annotations.first?.points.first?.x), 20, accuracy: 0.001)
            document.undo()
            XCTAssertEqual(try XCTUnwrap(document.state.annotations.first?.points.first?.x), 10, accuracy: 0.001)
            document.redo()
            let deletion = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 51))
            canvas.keyDown(with: deletion)
            XCTAssertTrue(document.state.annotations.isEmpty)
            document.undo()
            XCTAssertEqual(document.state.annotations.count, 1)
        }
    }


    func testInlineTextReadsLiveFieldEditorInputWhenEnterCommits() throws {
        try MainActor.assumeIsolated {
            _ = NSApplication.shared
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            document.tool = .text
            let canvas = AnnotationCanvas(document: document)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 200, y: 200), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            canvas.mouseDown(with: event)
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertTrue(editor.isFieldEditor)
            editor.insertText("ここを確認", replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertEqual(document.state.annotations.map(\.text), ["ここを確認"])
            XCTAssertEqual(document.status, L("%@を追加しました", EditorTool.text.title))
            canvas.mouseDown(with: event)
            let cancelled = try XCTUnwrap(window.firstResponder as? NSTextView)
            cancelled.insertText("取り消す文字", replacementRange: cancelled.selectedRange())
            cancelled.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            XCTAssertEqual(document.state.annotations.map(\.text), ["ここを確認"])
            XCTAssertTrue(canvas.subviews.isEmpty)
        }
    }

    @MainActor func testErasingAnExistingTextFieldRemovesItFromDraftAndFinishedImage() throws {
        let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
        let original = EditorAnnotation(tool: .text, points: [CGPoint(x: 10, y: 10)], color: .white, width: 5, text: "表示しない文字")
        document.add(original)
        let canvas = AnnotationCanvas(document: document)
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        canvas.mouseDown(with: try mouse(.leftMouseDown, point: CGPoint(x: 12, y: 12), clicks: 2))
        let field = try XCTUnwrap(canvas.subviews.first as? NSTextField)
        field.stringValue = ""
        canvas.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertTrue(document.autosaveSnapshot.annotations.isEmpty)
        canvas.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        XCTAssertTrue(document.state.annotations.isEmpty)
        document.undo()
        XCTAssertEqual(document.state.annotations.first?.id, original.id)
    }

    func testDoubleClickEditsExistingTextAndEscapePreservesOriginal() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            let original = EditorAnnotation(tool: .text, points: [CGPoint(x: 10, y: 10)], color: .white, width: 5, text: "元の文字")
            document.add(original)
            let canvas = AnnotationCanvas(document: document)
            canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            let event = try mouse(.leftMouseDown, point: CGPoint(x: 12, y: 12), clicks: 2)
            canvas.mouseDown(with: event)
            let cancelled = try XCTUnwrap(canvas.subviews.first as? NSTextField)
            XCTAssertEqual(cancelled.stringValue, "元の文字")
            cancelled.stringValue = "キャンセル"
            _ = canvas.control(cancelled, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            XCTAssertEqual(document.state.annotations.first?.text, "元の文字")
            XCTAssertEqual(document.state.annotations.first?.id, original.id)
            canvas.mouseDown(with: event)
            let field = try XCTUnwrap(canvas.subviews.first as? NSTextField)
            field.stringValue = "修正した文字"
            _ = canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
            XCTAssertEqual(document.state.annotations.count, 1)
            XCTAssertEqual(document.state.annotations.first?.id, original.id)
            XCTAssertEqual(document.state.annotations.first?.text, "修正した文字")
            document.undo()
            XCTAssertEqual(document.state.annotations.first?.text, "元の文字")
            document.redo()
            XCTAssertEqual(document.state.annotations.first?.text, "修正した文字")
        }
    }

    func testSelectedArrowEndpointDragMovesOnlyChosenEndInOneUndoStep() throws {
        try MainActor.assumeIsolated {
            for tool in [EditorTool.arrow, .line] {
                let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
                let annotation = EditorAnnotation(tool: tool, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40)], color: .white, width: 2)
                document.add(annotation)
                document.select(annotation.id)
                let canvas = AnnotationCanvas(document: document)
                canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
                canvas.mouseDown(with: try mouse(.leftMouseDown, point: CGPoint(x: 60, y: 40)))
                canvas.mouseDragged(with: try mouse(.leftMouseDragged, point: CGPoint(x: 62, y: 42)))
                canvas.mouseDragged(with: try mouse(.leftMouseDragged, point: CGPoint(x: 70, y: 50)))
                canvas.mouseUp(with: try mouse(.leftMouseUp, point: CGPoint(x: 70, y: 50)))
                XCTAssertEqual(document.selectedAnnotation?.points.first, CGPoint(x: 10, y: 10))
                XCTAssertEqual(document.selectedAnnotation?.points.last, CGPoint(x: 70, y: 50))
                document.undo()
                XCTAssertEqual(document.selectedAnnotation?.points, annotation.points)
                document.redo()
                XCTAssertEqual(document.selectedAnnotation?.points.last, CGPoint(x: 70, y: 50))
            }
        }
    }

    func testNormalDoubleClickWithTextToolDoesNotDuplicateExistingText() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            let original = EditorAnnotation(tool: .text, points: [CGPoint(x: 10, y: 10)], color: .white, width: 2, text: "元の文字", fontSize: 24)
            document.add(original)
            document.tool = .text
            let canvas = AnnotationCanvas(document: document)
            canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            canvas.mouseDown(with: try mouse(.leftMouseDown, point: CGPoint(x: 12, y: 12)))
            canvas.mouseUp(with: try mouse(.leftMouseUp, point: CGPoint(x: 12, y: 12)))
            canvas.mouseDown(with: try mouse(.leftMouseDown, point: CGPoint(x: 12, y: 12), clicks: 2))
            let field = try XCTUnwrap(canvas.subviews.first as? NSTextField)
            field.stringValue = "修正"
            _ = canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
            XCTAssertEqual(document.state.annotations.count, 1)
            XCTAssertEqual(document.state.annotations.first?.id, original.id)
            XCTAssertEqual(document.state.annotations.first?.text, "修正")
            XCTAssertEqual(document.state.annotations.first?.fontSize, 24)
            XCTAssertEqual(document.state.annotations.first?.width, 2)
            XCTAssertTrue(try XCTUnwrap(document.state.annotations.first?.color).isEqual(NSColor.white))
        }
    }

    func testEndpointHandleRemainsUsableAtImageBoundaryAndEscapeCancelsDrag() throws {
        try MainActor.assumeIsolated {
            let document = try XCTUnwrap(EditorDocument(image: NSImage(cgImage: fixture(), size: NSSize(width: 80, height: 60))))
            let original = EditorAnnotation(tool: .arrow, points: [CGPoint(x: 80, y: 40), CGPoint(x: 30, y: 10)], color: .white, width: 5)
            document.add(original)
            document.select(original.id)
            let canvas = AnnotationCanvas(document: document)
            canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            canvas.mouseDown(with: try mouse(.leftMouseDown, point: CGPoint(x: 80.5, y: 40)))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, point: CGPoint(x: 70, y: 40)))
            canvas.mouseUp(with: try mouse(.leftMouseUp, point: CGPoint(x: 70, y: 40)))
            XCTAssertEqual(document.selectedAnnotation?.points.first, CGPoint(x: 70, y: 40))
            XCTAssertEqual(document.selectedAnnotation?.points.last, CGPoint(x: 30, y: 10))
            canvas.mouseDown(with: try mouse(.leftMouseDown, point: CGPoint(x: 70, y: 40)))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, point: CGPoint(x: 60, y: 30)))
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53))
            canvas.keyDown(with: escape)
            canvas.mouseUp(with: try mouse(.leftMouseUp, point: CGPoint(x: 60, y: 30)))
            XCTAssertEqual(document.state.annotations.first?.points.first, CGPoint(x: 70, y: 40))
            document.undo()
            XCTAssertEqual(document.state.annotations.first?.points, original.points)
        }
    }

    private func mouse(_ type: NSEvent.EventType, point: CGPoint, clicks: Int = 1) throws -> NSEvent {
        let scale = min(736.0 / 80, 536.0 / 60)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: (800 - 80 * scale) / 2 + point.x * scale, y: (600 - 60 * scale) / 2 + point.y * scale), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
    }

}
