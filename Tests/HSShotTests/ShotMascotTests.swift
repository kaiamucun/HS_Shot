import AppKit
import XCTest
@testable import HSShot

final class ShotMascotTests: XCTestCase {
    @MainActor
    func testMenuBarIconKeepsTheMascotAndAddsAnUpdateBadge() throws {
        _ = NSApplication.shared
        let icon = WacoIcon.image(side: 18)
        let badged = WacoIcon.image(side: 18, hasUpdate: true)
        XCTAssertEqual(icon.size, NSSize(width: 18, height: 18))
        XCTAssertFalse(icon.isTemplate)
        let plain = try XCTUnwrap(icon.tiffRepresentation)
        XCTAssertNotEqual(plain, try XCTUnwrap(badged.tiffRepresentation))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: plain))
        let face = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        XCTAssertGreaterThan(face.redComponent, face.blueComponent)
    }

    @MainActor
    func testMascotIsBundledAtRetinaResolutionWithTransparentBackground() throws {
        let image = try XCTUnwrap(ShotMascot.artwork)
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertGreaterThanOrEqual(pixels.height, 2 * 106)
        let bitmap = NSBitmapImageRep(cgImage: pixels)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)).alphaComponent, 0)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: pixels.width / 2, y: pixels.height / 2)).alphaComponent, 0.9)
    }
}
