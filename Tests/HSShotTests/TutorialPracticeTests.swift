import XCTest
@testable import HSShot

final class TutorialPracticeTests: XCTestCase {
    private let region = TutorialRegion(size: CGSize(width: 500, height: 200))

    func testDragAroundMascotCanStartAtEitherCornerAndResizesWithPreview() throws {
        let guide = region.displayed(TutorialRegion.example)
        let end = CGPoint(x: guide.maxX, y: guide.maxY)
        let result = try XCTUnwrap(region.selection(from: end, to: guide.origin))
        XCTAssertEqual(region.selection(from: guide.origin, to: end), result)
        let small = TutorialRegion(size: CGSize(width: 250, height: 100)).displayed(result)
        XCTAssertEqual(small.minX, guide.minX / 2, accuracy: 0.001)
        XCTAssertEqual(small.maxY, guide.maxY / 2, accuracy: 0.001)
    }

    func testAllowsSlightOverlapButNotSmallOrOffCenterSelections() {
        XCTAssertNotNil(region.selection(from: CGPoint(x: 200, y: 50), to: CGPoint(x: 300, y: 150)))
        XCTAssertNil(region.selection(from: CGPoint(x: 230, y: 80), to: CGPoint(x: 270, y: 120)))
        XCTAssertNil(region.selection(from: .zero, to: CGPoint(x: 280, y: 200)))
        XCTAssertNil(region.selection(from: CGPoint(x: 160, y: 70), to: CGPoint(x: 340, y: 180)))
    }

    func testSelectionIsClippedToTheSceneAndRejectsEmptyDrags() {
        XCTAssertEqual(region.selection(from: CGPoint(x: -40, y: -20), to: CGPoint(x: 600, y: 250)),
                       CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertNil(region.selection(from: .zero, to: .zero))
        XCTAssertNil(TutorialRegion(size: .zero).selection(from: .zero, to: CGPoint(x: 1, y: 1)))
    }
}
