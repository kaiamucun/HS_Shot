import AppKit
import Carbon
import XCTest
@testable import HSShot

final class TutorialInputTests: XCTestCase {
    private func local(_ code: Int, _ flags: NSEvent.ModifierFlags = [.command, .shift],
                       repeated: Bool = false, binding: Int = 1, registered: Bool = false,
                       conflicts: Set<String> = [], recording: Bool = false) -> TutorialInput.Action {
        TutorialInput.local(code: code, flags: flags, repeated: repeated,
                            history: PasteAction.history.bindings[binding], historyRegistered: registered,
                            captureConflicts: conflicts, recording: recording)
    }

    func testLocalHistorySupportsAnOffOrAlternativeGlobalShortcutWithoutDuplicates() {
        XCTAssertEqual(local(kVK_ANSI_V), .history)
        XCTAssertEqual(local(kVK_ANSI_V, [.command, .shift, .capsLock]), .history)
        XCTAssertEqual(local(kVK_ANSI_V, repeated: true), .consume)
        XCTAssertEqual(local(kVK_ANSI_V, registered: true), .consume)
        XCTAssertEqual(local(kVK_ANSI_V, binding: 2), .pass)
        XCTAssertEqual(local(kVK_ANSI_V, [.option, .command], binding: 2), .history)
        XCTAssertEqual(local(kVK_ANSI_V, [.control, .option, .command], binding: 3), .history)
        XCTAssertEqual(local(kVK_ANSI_V, [.command]), .pass)
        XCTAssertEqual(local(kVK_ANSI_V, [.command, .option, .shift]), .pass)
        for key in [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_Return, kVK_Escape, kVK_Space] {
            XCTAssertEqual(local(key, []), .pass)
        }
    }

    func testRegisteredActionsOnlyDivertInTheFocusedGuide() {
        var input = TutorialInput()
        for (index, digit) in ["2", "6", "7", "8", "9"].enumerated() {
            let id = UInt32(index + 1)
            XCTAssertEqual(input.carbon(id: id, pressed: true, focused: true, recording: false), .capture(digit))
            XCTAssertEqual(input.carbon(id: id, pressed: true, focused: false, recording: false), .consume)
            XCTAssertEqual(input.carbon(id: id, pressed: false, focused: false, recording: false), .pass)
            XCTAssertEqual(input.carbon(id: id, pressed: true, focused: false, recording: false), .pass)
        }
        for action in [PasteAction.resume, .sampler] {
            XCTAssertEqual(input.carbon(id: action.rawValue, pressed: true, focused: true, recording: false), .consume)
            XCTAssertEqual(input.carbon(id: action.rawValue, pressed: true, focused: false, recording: false), .pass)
        }
    }

    func testHistoryReleasesReachTheSameRepeatFilterAcrossFocusChanges() {
        var input = TutorialInput()
        var gesture = HistoryKeyGesture()
        let id = PasteAction.history.rawValue
        for focus in [true, false] {
            XCTAssertEqual(input.carbon(id: id, pressed: true, focused: focus, recording: false), focus ? .history : .pass)
            XCTAssertTrue(gesture.receive(pressed: true, at: 1))
            XCTAssertFalse(gesture.receive(pressed: true, at: 1))
            XCTAssertEqual(input.carbon(id: id, pressed: false, focused: !focus, recording: false), .pass)
            XCTAssertFalse(gesture.receive(pressed: false, at: 1))
        }
    }

    func testLocalCaptureFallbackDoesNotDuplicateCarbonOrBlockStoppingARecording() {
        for (id, code, digit) in TutorialInput.captures {
            XCTAssertEqual(local(code), .consume)
            XCTAssertEqual(local(code, conflicts: [digit]), .capture(digit))
            XCTAssertEqual(local(code, repeated: true, conflicts: [digit]), .consume)
            XCTAssertEqual(local(code, [.command], conflicts: [digit]), .pass)
            if id == 5 {
                XCTAssertEqual(local(code, conflicts: [digit], recording: true), .stopRecording)
            }
        }
        var input = TutorialInput()
        XCTAssertEqual(input.carbon(id: 5, pressed: true, focused: true, recording: true), .stopRecording)
        XCTAssertEqual(input.carbon(id: 5, pressed: true, focused: true, recording: false), .consume)
    }
}
