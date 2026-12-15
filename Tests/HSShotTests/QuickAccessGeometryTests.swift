import XCTest
import AppKit
@testable import HSShot

final class QuickAccessGeometryTests: XCTestCase {
    private func nextPanel(in frame: CGRect, occupied: [CGRect],
                           file: StaticString = #filePath, line: UInt = #line) -> CGRect {
        let origin = QuickAccessGeometry.nextOrigin(in: frame, occupied: occupied.map(\.origin))
        let panel = CGRect(origin: origin, size: QuickAccessGeometry.panelSize(for: .zero))
        XCTAssertTrue(frame.contains(panel), file: file, line: line)
        XCTAssertFalse(occupied.contains(where: { $0.intersects(panel) }), file: file, line: line)
        return panel
    }

    func testFourConsecutiveCapturesFormOneVerticalColumn() {
        let frame = CGRect(x: 0, y: 60, width: 1512, height: 889)
        var panels: [CGRect] = []
        for _ in 0..<4 {
            let next = nextPanel(in: frame, occupied: panels)
            XCTAssertEqual(next.minX, frame.minX + 20)
            XCTAssertEqual(next.minY, panels.last.map { $0.maxY + 12 } ?? frame.minY + 20)
            panels.append(next)
        }
    }

    func testRepeatedShotsStaySeparateAfterEvictionOrClosingAnOlderPanel() {
        let frame = CGRect(x: -1440, y: 60, width: 1440, height: 900)
        var panels: [CGRect] = []
        for _ in 0..<12 {
            if panels.count == QuickAccessGeometry.capacity { panels.removeFirst() }
            let next = nextPanel(in: frame, occupied: panels)
            XCTAssertEqual(next.minX, frame.minX + 20)
            panels.append(next)
        }
        let closed = panels.remove(at: 1)
        XCTAssertEqual(nextPanel(in: frame, occupied: panels), closed)
    }

    func testPreviewsGrowUpFromBottomLeftAndWrapRightOnShortScreen() {
        let frame = CGRect(x: 1512, y: -450, width: 800, height: 400)
        let first = nextPanel(in: frame, occupied: [])
        let second = nextPanel(in: frame, occupied: [first])
        let third = nextPanel(in: frame, occupied: [first, second])
        let fourth = nextPanel(in: frame, occupied: [first, second, third])
        XCTAssertEqual(first.origin, CGPoint(x: frame.minX + 20, y: frame.minY + 20))
        XCTAssertEqual(second.minX, first.minX)
        XCTAssertGreaterThan(second.minY, first.maxY)
        XCTAssertGreaterThan(third.minX, first.maxX)
        XCTAssertEqual(third.minY, first.minY)
        XCTAssertEqual(fourth.minX, third.minX)
        XCTAssertEqual(fourth.minY, second.minY)
    }

    func testNewPreviewAvoidsPartiallyMovedPanel() {
        let frame = CGRect(x: 0, y: 60, width: 1440, height: 900)
        let first = nextPanel(in: frame, occupied: [])
        let moved = first.offsetBy(dx: 72, dy: 60)
        _ = nextPanel(in: frame, occupied: [moved])
    }

    func testTightDisplayCanUseTheMargins() {
        let frame = CGRect(x: -220, y: 0, width: 220, height: 315)
        let first = nextPanel(in: frame, occupied: [])
        _ = nextPanel(in: frame, occupied: [first])
    }

    func testLandscapeCaptureUsesTheFixedPreviewFrame() {
        let size = QuickAccessGeometry.panelSize(for: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(size.width, 210, accuracy: 0.001)
        XCTAssertEqual(size.height, 150, accuracy: 0.001)
    }

    func testVeryWideCaptureUsesTheSameFixedPreviewFrame() {
        let size = QuickAccessGeometry.panelSize(for: CGSize(width: 8000, height: 100))
        XCTAssertEqual(size, CGSize(width: 210, height: 150))
    }

    func testTallCaptureUsesTheSameFixedPreviewFrame() {
        let size = QuickAccessGeometry.panelSize(for: CGSize(width: 100, height: 8000))
        XCTAssertEqual(size, CGSize(width: 210, height: 150))
    }

    func testInvalidImageDimensionsDoNotChangeTheFixedPreviewFrame() {
        for size in [CGSize.zero, CGSize(width: -1, height: 100), CGSize(width: CGFloat.infinity, height: 100), CGSize(width: 100, height: CGFloat.nan)] {
            XCTAssertEqual(QuickAccessGeometry.panelSize(for: size), CGSize(width: 210, height: 150))
        }
    }
}
