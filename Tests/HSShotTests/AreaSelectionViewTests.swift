import AppKit
import XCTest
@testable import HSShot

@MainActor
final class AreaSelectionViewTests: XCTestCase {
    private func snapshot() throws -> AreaSelectionSession.DisplaySnapshot {
        _ = NSApplication.shared
        let context = try XCTUnwrap(EditorRenderer.context(width: 1440, height: 840))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 1440, height: 840))
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 200, y: 420, width: 800, height: 200))
        context.setFillColor(NSColor.systemGreen.cgColor)
        context.fill(CGRect(x: 200, y: 220, width: 800, height: 200))
        return .init(displayID: 42, frame: CGRect(x: -720, y: 0, width: 720, height: 420), image: try XCTUnwrap(context.makeImage()))
    }

    private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat,
                       flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 420 - y), modifierFlags: flags, timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }

    func testPreviousAreaUsesExactNativePixelsAndRejectsIncompatibleRegions() throws {
        let display = try snapshot()
        let rect = CGRect(x: 201, y: 219, width: 799, height: 403)
        let valid = CaptureRegion(displayID: 42, pointSize: display.frame.size, pixelSize: display.pixelSize, pixelRect: rect)
        var result: SelectedArea?
        let view = AreaSelectionView(snapshot: display, previousRegion: valid) { result = $0 }
        view.acceptPreviousSelection(at: CGPoint(x: 240, y: 210), repeating: false)
        XCTAssertNil(result, "Pointer is on another screen")
        view.acceptPreviousSelection(at: CGPoint(x: -240, y: 210), repeating: true)
        XCTAssertNil(result, "Return was already held")
        view.acceptPreviousSelection(at: CGPoint(x: -240, y: 210), repeating: false)
        XCTAssertEqual(result?.region, valid)
        XCTAssertEqual(result?.image.width, 799)
        XCTAssertEqual(result?.image.height, 403)
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(result?.image))
        let top = try XCTUnwrap(bitmap.colorAt(x: 10, y: 5)?.usingColorSpace(.deviceRGB))
        let bottom = try XCTUnwrap(bitmap.colorAt(x: 10, y: 396)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(top.blueComponent, top.greenComponent)
        XCTAssertGreaterThan(bottom.greenComponent, bottom.blueComponent)

        let invalid = [
            CaptureRegion(displayID: 9, pointSize: valid.pointSize, pixelSize: valid.pixelSize, pixelRect: rect),
            CaptureRegion(displayID: 42, pointSize: valid.pixelSize, pixelSize: valid.pixelSize, pixelRect: rect),
            CaptureRegion(displayID: 42, pointSize: valid.pointSize, pixelSize: valid.pointSize, pixelRect: rect),
        ] + [CGRect.zero, rect.offsetBy(dx: -220, dy: 0), rect.offsetBy(dx: 0, dy: 0.5)].map {
            CaptureRegion(displayID: 42, pointSize: valid.pointSize, pixelSize: valid.pixelSize, pixelRect: $0)
        }
        for region in invalid {
            let incompatible = AreaSelectionView(snapshot: display, previousRegion: region) { _ in XCTFail("Unexpected crop") }
            incompatible.acceptPreviousSelection(at: CGPoint(x: -240, y: 210), repeating: false)
        }
        result = nil
        view.clearPreviousSelection()
        view.acceptPreviousSelection(at: CGPoint(x: -240, y: 210), repeating: false)
        XCTAssertNil(result)
    }

    func testPreviousSelectionArrowsMoveInNativePixelsWithinDisplayAndRequireConfirmation() throws {
        let display = try snapshot()
        let initial = CGRect(x: 5, y: 8, width: 1431, height: 821)
        let region = try XCTUnwrap(display.selection(pixelRect: initial)?.region)
        var result: SelectedArea?
        let view = AreaSelectionView(snapshot: display, previousRegion: region) { result = $0 }
        view.movePreviousSelection(key: 123, shift: true)
        view.movePreviousSelection(key: 124, shift: false)
        view.movePreviousSelection(key: 125, shift: true)
        view.movePreviousSelection(key: 126, shift: false)
        XCTAssertNil(result)
        view.acceptPreviousSelection(at: CGPoint(x: -240, y: 210), repeating: false)
        XCTAssertEqual(result?.region.pixelRect, CGRect(x: 1, y: 17, width: 1431, height: 821))
        XCTAssertEqual(region.pixelRect, initial)
    }

    func testFreshDragSupersedesReturnAndShortcutShiftDoesNotConstrain() throws {
        let display = try snapshot()
        let region = try XCTUnwrap(display.selection(pixelRect: CGRect(x: 10, y: 10, width: 50, height: 30))?.region)
        var result: SelectedArea?
        let view = AreaSelectionView(snapshot: display, previousRegion: region) { result = $0 }
        view.mouseDown(with: try mouse(.leftMouseDown, x: 100, y: 100, flags: [.command, .shift]))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 240, y: 175, flags: .shift))
        view.acceptPreviousSelection(at: CGPoint(x: -240, y: 210), repeating: false)
        XCTAssertNil(result)
        view.mouseUp(with: try mouse(.leftMouseUp, x: 260, y: 175, flags: .shift))
        XCTAssertEqual(result?.region.pixelRect, CGRect(x: 200, y: 200, width: 320, height: 150))
    }

    func testShiftAndSpaceRepositionSquareAndEscapeCancels() throws {
        let display = try snapshot()
        func key(_ type: NSEvent.EventType, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        var result: SelectedArea?
        let view = AreaSelectionView(snapshot: display, previousRegion: nil) { result = $0 }
        view.mouseDown(with: try mouse(.leftMouseDown, x: 100, y: 100))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 200, y: 175))
        view.updateModifiers(.shift)
        view.keyDown(with: try key(.keyDown, 49))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 240, y: 195))
        view.keyUp(with: try key(.keyUp, 49))
        view.mouseUp(with: try mouse(.leftMouseUp, x: 240, y: 195))
        XCTAssertEqual(result?.region.pixelRect, CGRect(x: 280, y: 240, width: 200, height: 200))

        var cancelled = false
        let other = AreaSelectionView(snapshot: display, previousRegion: result?.region) { cancelled = $0 == nil }
        other.mouseDown(with: try mouse(.leftMouseDown, x: 50, y: 50))
        other.keyDown(with: try key(.keyDown, 53))
        XCTAssertTrue(cancelled)
    }

    func testLoupeAndPreviousOutlineRenderWithoutAffectingCapturedPixels() throws {
        let display = try snapshot()
        let region = try XCTUnwrap(display.selection(pixelRect: CGRect(x: 180, y: 200, width: 840, height: 440))?.region)
        var result: SelectedArea?
        let view = AreaSelectionView(snapshot: display, previousRegion: region) { result = $0 }
        view.onDragStart = { [weak view] in view?.clearPreviousSelection() }
        let panel = NSPanel(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = view

        func render(_ name: String) throws -> Data {
            XCTAssertFalse(panel.isVisible)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            if let path = ProcessInfo.processInfo.environment["HSSHOT_RENDER_TEST_DIR"], !path.isEmpty {
                let root = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try png.write(to: root.appendingPathComponent("area-" + name + ".png"))
            }
            return png
        }

        view.mouseMoved(with: try mouse(.mouseMoved, x: 380, y: 210))
        let idle = try render("repeat")
        view.toggleLoupe()
        let plain = try render("plain")
        XCTAssertNotEqual(plain, idle)
        view.toggleLoupe()
        view.mouseDown(with: try mouse(.leftMouseDown, x: 90, y: 100))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 500, y: 210))
        let active = try render("drag")
        XCTAssertNotEqual(idle, active)
        view.mouseUp(with: try mouse(.leftMouseUp, x: 500, y: 210))
        let output = try XCTUnwrap(result?.image)
        XCTAssertEqual(output.width, 820)
        XCTAssertEqual(output.height, 220)
        let expected = try XCTUnwrap(display.image.cropping(to: CGRect(x: 180, y: 200, width: 820, height: 220)))
        XCTAssertEqual(NSBitmapImageRep(cgImage: output).tiffRepresentation, NSBitmapImageRep(cgImage: expected).tiffRepresentation)
    }
}
