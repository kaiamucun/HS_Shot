import AppKit
import XCTest
@testable import HSShot

final class ShotMascotTests: XCTestCase {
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
