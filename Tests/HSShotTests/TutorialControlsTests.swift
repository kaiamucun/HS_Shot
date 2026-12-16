import AppKit
import SwiftUI
import XCTest
@testable import HSShot

final class TutorialControlsTests: XCTestCase {
    @MainActor func testKeyActionsInGuideWindow() throws {
        _ = NSApplication.shared
        let name = "HSShot.TutorialControlsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = TutorialSession(defaults: defaults)
        session.start(isFixture: false, hasLibrary: false, screenPermission: false)
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: TutorialView.size),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Guide(session: session))
        window.contentView = host
        func press(_ chars: String, _ code: UInt16) throws {
            host.layoutSubtreeIfNeeded()
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
            XCTAssertTrue(window.performKeyEquivalent(with: event), "Key \(code) ignored")
        }
        try press("\r", 36)
        XCTAssertEqual(session.step, .clipboard)
        try press("\u{f701}", 125)
        XCTAssertEqual(session.history.selection.cursor, session.history.items[1].id)
        try press("\r", 36)
        XCTAssertEqual(session.history.reply, session.history.items[1].text)
        XCTAssertEqual(session.step, .clipboard)
        try press("\r", 36)
        XCTAssertEqual(session.step, .snippet)
        try press("\r", 36)
        XCTAssertEqual(session.step, .capture)
        session.pressCapture("2")
        try press("\u{1b}", 53)
        XCTAssertEqual(session.step, .capture)
        XCTAssertFalse(session.captureArmed)
        try press(" ", 49)
        XCTAssertNotNil(session.captureSelection)
        try press("\u{1b}", 53)
        XCTAssertNil(session.step)

        // Permissions are optional. Return advances without a prompt or opening Settings.
        session.replay()
        session.go(to: .permission)
        try press("\r", 36)
        XCTAssertEqual(session.step, .shortcuts)
    }

    private struct Guide: View {
        @ObservedObject var session: TutorialSession
        var body: some View {
            if let step = session.step {
                TutorialView(step: step, session: session,
                    privacy: PrivacyAccess(check: { _ in false },
                        requestScreen: { XCTFail("Unexpected permission prompt"); return false },
                        openURL: { _ in XCTFail("Unexpected launch"); return false }),
                    openPasteSettings: { XCTFail("Unexpected settings panel") })
            }
        }
    }
}
