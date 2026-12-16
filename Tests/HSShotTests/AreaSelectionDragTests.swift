import XCTest
import CoreGraphics
@testable import HSShot

final class AreaSelectionDragTests: XCTestCase {
    private let points = CGSize(width: 100, height: 80)
    private let pixels = CGSize(width: 200, height: 160)

    func testDragMatchesUnconstrainedRetinaCropAndTooltip() {
        let start = CGPoint(x: 5.25, y: 8.75)
        let end = CGPoint(x: 34.25, y: 28.25)
        var drag = AreaSelectionDrag(start: start, pointSize: points, pixelSize: pixels)
        XCTAssertNil(drag.pixelRect)
        drag.setMoving(true)
        XCTAssertFalse(drag.isMoving)
        drag.update(to: end, square: false)
        XCTAssertEqual(drag.pixelRect, AreaSelectionGeometry.pixelRect(from: start, to: end, pointSize: points, pixelSize: pixels))
        XCTAssertEqual(drag.cornerPixel, CGPoint(x: 68, y: 56))
        XCTAssertEqual(drag.pointRect, CGRect(x: 5, y: 8.5, width: 29.5, height: 20))
        drag.update(to: CGPoint(x: -100, y: 400), square: false)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 0, y: 17, width: 11, height: 143))
        XCTAssertEqual(drag.cornerPixel, CGPoint(x: 0, y: 159))
    }

    func testSquareClampsAtEachEdgeAndRestoresRectangleWhenReleased() {
        var drag = AreaSelectionDrag(start: CGPoint(x: 25, y: 15), pointSize: points, pixelSize: pixels)
        drag.square = true
        XCTAssertNil(drag.pixelRect)
        drag.update(to: CGPoint(x: 120, y: 30), square: true)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 50, y: 30, width: 130, height: 130))
        XCTAssertEqual(drag.cornerPixel, CGPoint(x: 179, y: 159))
        drag.update(to: CGPoint(x: -2, y: 12), square: true)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 20, y: 0, width: 30, height: 30))
        XCTAssertEqual(drag.cornerPixel, CGPoint(x: 20, y: 0))
        drag.square = false
        XCTAssertEqual(drag.pixelRect, CGRect(x: 0, y: 24, width: 50, height: 6))
    }

    func testSquareUsesNativePixelsAtFractionalPositionsAndDifferentAxisScales() {
        let scaled = CGSize(width: 300, height: 160)
        var drag = AreaSelectionDrag(start: CGPoint(x: 25.2, y: 15.25), pointSize: points, pixelSize: scaled)
        drag.update(to: CGPoint(x: 20.1, y: 21.1), square: true)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 60, y: 30, width: 16, height: 16))
    }

    func testSquareCanStartOnTheBottomEdge() {
        var drag = AreaSelectionDrag(start: CGPoint(x: 10, y: 80), pointSize: points, pixelSize: pixels)
        drag.update(to: CGPoint(x: 30, y: 80), square: true)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 20, y: 120, width: 40, height: 40))
        XCTAssertEqual(drag.cornerPixel, CGPoint(x: 59, y: 120))
    }

    func testMovingPreservesPixelSizeAtDisplayEdgesAndResumesResizeWithoutJump() {
        var drag = AreaSelectionDrag(start: CGPoint(x: 30, y: 25), pointSize: points, pixelSize: pixels)
        drag.update(to: CGPoint(x: 10, y: 55), square: false)
        drag.setMoving(true)
        drag.update(to: CGPoint(x: 110, y: -100), square: false)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 160, y: 0, width: 40, height: 60))
        XCTAssertEqual(drag.cornerPixel, CGPoint(x: 160, y: 59))
        drag.setMoving(true)
        drag.update(to: CGPoint(x: -50, y: 90), square: false)
        let clamped = CGRect(x: 0, y: 100, width: 40, height: 60)
        XCTAssertEqual(drag.pixelRect, clamped)
        drag.setMoving(false)
        XCTAssertEqual(drag.pixelRect, clamped)
        drag.update(to: CGPoint(x: -48, y: 85), square: false)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 4, y: 100, width: 36, height: 50))
    }

    func testSpaceMovesSquareWithSubpointMotionAndNoAccumulatedRounding() {
        var drag = AreaSelectionDrag(start: CGPoint(x: 10, y: 20), pointSize: points, pixelSize: pixels)
        drag.update(to: CGPoint(x: 15, y: 45), square: true)
        drag.setMoving(true)
        for i in 1...10 {
            drag.update(to: CGPoint(x: 15 + CGFloat(i) * 0.1, y: 45), square: true)
        }
        XCTAssertEqual(drag.pixelRect, CGRect(x: 22, y: 40, width: 50, height: 50))
        drag.setMoving(false)
        XCTAssertEqual(drag.pixelRect, CGRect(x: 22, y: 40, width: 50, height: 50))
    }

    func testLoupeStaysInsideDisplayEvenWhenDraggingOutside() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        for x in [-200, 0, 500, 999, 1200] {
            for y in [-200, 0, 300, 599, 800] {
                let cursor = CGPoint(x: x, y: y)
                for enabled in [true, false] {
                    let frame = AreaSelectionLoupe.frame(near: cursor, in: bounds, magnified: enabled)
                    XCTAssertTrue(bounds.insetBy(dx: 8, dy: 8).contains(frame))
                    XCTAssertFalse(frame.contains(cursor))
                }
            }
        }
    }

    func testLoupeKeepsEdgePixelCenteredWithoutStretchingIt() {
        let corner = AreaSelectionLoupe.sample(at: .zero, imageSize: pixels)
        XCTAssertEqual(corner.source, CGRect(x: 0, y: 0, width: 8, height: 8))
        XCTAssertEqual(corner.destination, CGRect(x: 56, y: 56, width: 64, height: 64))
        let opposite = AreaSelectionLoupe.sample(at: CGPoint(x: 199, y: 159), imageSize: pixels)
        XCTAssertEqual(opposite.source, CGRect(x: 192, y: 152, width: 8, height: 8))
        XCTAssertEqual(opposite.destination, CGRect(x: 0, y: 0, width: 64, height: 64))
    }
}
