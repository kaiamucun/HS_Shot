import AppKit
import XCTest
@testable import HSShot

final class CaptureCountdownTests: XCTestCase {
    @MainActor func testZeroAndInvalidDelaysDoNotStartCountdown() async throws {
        try await CaptureCountdown.wait(seconds: 0)
        for seconds in [-1, Double.nan, Double.infinity, 3_601] {
            do {
                try await CaptureCountdown.wait(seconds: seconds)
                XCTFail("Invalid delay accepted")
            } catch CaptureError.invalidDelay {}
        }
    }

    @MainActor func testLabelCountsDownAndDelayIsNotRoundedUpToAWholeSecond() async throws {
        _ = NSApplication.shared
        let panel = CaptureCountdown.Panel()
        defer { panel.close() }
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        let start = ContinuousClock.now
        try await panel.count(seconds: 1.06) {
            XCTAssertEqual(panel.label.stringValue, L("撮影まで %@ 秒", "2"))
        }
        let elapsed = start.duration(to: .now)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(1_055))
        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertEqual(panel.label.stringValue, L("撮影まで %@ 秒", "1"))
    }

    @MainActor func testActiveCountdownFollowsLanguageChanges() async throws {
        _ = NSApplication.shared
        let language = AppLanguage.shared
        let initial = language.selection
        defer { language.selection = initial }
        language.selection = .japanese
        let panel = CaptureCountdown.Panel()
        defer { panel.close() }
        try await panel.count(seconds: 0.01) {
            XCTAssertEqual(panel.label.stringValue, "撮影まで 1 秒")
            language.selection = .english
            XCTAssertEqual(panel.cancelButton.title, "Cancel")
            XCTAssertEqual(panel.label.stringValue, "Capture in 1s")
        }
    }

    @MainActor func testButtonAndParentTaskBothCancelTheWait() async throws {
        _ = NSApplication.shared
        for pressButton in [true, false] {
            let panel = CaptureCountdown.Panel()
            defer { panel.close() }
            let wait = Task { try await panel.count(seconds: 10) }
            defer { wait.cancel() }
            let deadline = ContinuousClock.now + .seconds(2)
            while panel.label.stringValue.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
            XCTAssertEqual(panel.label.stringValue, L("撮影まで %@ 秒", "10"))
            let start = ContinuousClock.now
            if pressButton {
                panel.cancelButton.performClick(nil)
            } else {
                wait.cancel()
            }
            do {
                try await wait.value
                XCTFail("Cancelled countdown must never proceed to capture")
            } catch is CancellationError {}
            XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        }
    }
}
