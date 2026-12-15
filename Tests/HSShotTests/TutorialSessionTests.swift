import Foundation
import XCTest
@testable import HSShot

@MainActor
final class TutorialSessionTests: XCTestCase {
    private func preferences() throws -> (defaults: UserDefaults, name: String) {
        let name = "HSShot-tutorial-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return (defaults, name)
    }

    private func launch(_ defaults: UserDefaults, fixture: Bool = false, hasLibrary: Bool = false,
                        permission: Bool = false) -> TutorialSession {
        let session = TutorialSession(defaults: defaults)
        session.start(isFixture: fixture, hasLibrary: hasLibrary, screenPermission: permission)
        return session
    }

    func testFirstLaunchWalksAllPagesAndCompletionPersists() throws {
        let defaults = try preferences().defaults
        let session = launch(defaults)
        XCTAssertEqual(session.step, .welcome)
        session.back()
        XCTAssertEqual(session.step, .welcome)
        for expected in [TutorialStep.clipboard, .snippet, .capture, .editing, .permission, .shortcuts] {
            session.next()
            XCTAssertEqual(session.step, expected)
        }
        session.next()
        XCTAssertNil(session.step)
        XCTAssertNil(launch(defaults).step)
    }

    func testDismissAndClosedNavigationDoNotReopenOrCreateProgress() throws {
        let defaults = try preferences().defaults
        let session = launch(defaults)
        session.go(to: .editing)
        XCTAssertEqual(session.step, .editing)
        session.dismiss()
        XCTAssertNil(session.step)
        session.next()
        XCTAssertNil(session.step)
        session.back()
        XCTAssertNil(session.step)
        session.go(to: .shortcuts)
        XCTAssertNil(session.step)
        XCTAssertNil(launch(defaults, permission: true).step)
    }

    func testExistingLibrarySuppressesOnboardingEvenAfterLibraryIsEmptied() throws {
        let defaults = try preferences().defaults
        XCTAssertNil(launch(defaults, hasLibrary: true).step)
        let empty = launch(defaults)
        XCTAssertNil(empty.step)
        empty.replay()
        XCTAssertEqual(empty.step, .welcome)
    }

    func testInterruptedFirstRunResumesAfterDirectNavigationAndBack() throws {
        let defaults = try preferences().defaults
        let session = launch(defaults)
        session.go(to: .clipboard)
        let restored = launch(defaults)
        XCTAssertEqual(restored.step, .clipboard)
        restored.back()
        XCTAssertEqual(restored.step, .welcome)
        XCTAssertEqual(launch(defaults, permission: true).step, .welcome)
    }

    func testPermissionPageOnlyAdvancesOnRestartWhenAccessWasGranted() throws {
        let defaults = try preferences().defaults
        let session = launch(defaults)
        session.go(to: .permission)
        XCTAssertEqual(session.step, .permission)
        XCTAssertEqual(launch(defaults).step, .permission)
        XCTAssertEqual(launch(defaults, permission: true).step, .shortcuts)
    }

    func testInterruptedOldPermissionStepResumesAtFirstPractice() throws {
        let defaults = try preferences().defaults
        defaults.set("permission", forKey: "tutorial.progress")
        XCTAssertEqual(launch(defaults, permission: true).step, .clipboard)
        XCTAssertEqual(defaults.string(forKey: "tutorial.progress"), "clipboard")
    }

    func testManualReplayStartsAtWelcomeAndIsNeverAutoResumed() throws {
        let defaults = try preferences().defaults
        launch(defaults).dismiss()
        let session = launch(defaults)
        XCTAssertNil(session.step)
        session.replay()
        XCTAssertEqual(session.step, .welcome)
        session.go(to: .shortcuts)
        XCTAssertEqual(session.step, .shortcuts)
        session.replay()
        XCTAssertEqual(session.step, .welcome)
        session.next()
        XCTAssertEqual(session.step, .clipboard)
        XCTAssertNil(launch(defaults, permission: true).step)
    }

    func testLessonsStayInMemoryAndDoNotLeakAcrossReplays() throws {
        let (defaults, name) = try preferences()
        let session = launch(defaults)
        session.go(to: .clipboard)
        session.history.move(1)
        session.history.paste()
        XCTAssertEqual(session.history.reply, session.history.items[1].text)
        session.next()
        session.recipient = .tanaka
        session.captureSelection = TutorialRegion.example
        session.editTool = .redact
        session.back()
        let exercises: [TutorialStep] = [.clipboard, .snippet, .capture, .editing]
        XCTAssertTrue(exercises.allSatisfy(session.practiced))
        XCTAssertEqual(defaults.persistentDomain(forName: name) as? [String: String],
                       ["tutorial.progress": "clipboard"])
        let resumed = launch(defaults)
        XCTAssertEqual(resumed.step, .clipboard)
        XCTAssertFalse(exercises.contains(where: resumed.practiced))
        session.dismiss()
        XCTAssertFalse(exercises.contains(where: session.practiced))
        session.replay()
        session.history.paste()
        session.replay()
        XCTAssertNil(session.history.reply)
    }

    func testSwitchingLanguageKeepsPracticeSelectionsAndRefreshesExamples() throws {
        let language = AppLanguage.shared
        let previous = language.selection
        defer { language.selection = previous }
        language.selection = .japanese
        let session = launch(try preferences().defaults)
        session.go(to: .clipboard)
        let clips = session.history.items
        session.chooseHistory(clips[1].id, multiple: true)
        session.chooseHistory(clips[0].id, multiple: true)
        session.pasteExample()
        XCTAssertEqual(session.history.reply, "明日は15時に集合です。\nお疲れさまです！")
        session.go(to: .snippet)
        session.recipient = .tanaka
        let example = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 14)))
        XCTAssertEqual(try session.recipient?.invitation(at: example), "田中さん、3月14日の撮影会のご案内です。")
        XCTAssertEqual(TutorialShortcut.all.first?.title, "範囲を選択")

        language.selection = .english
        XCTAssertEqual(session.step, .snippet)
        XCTAssertEqual(session.history.items.map(\.id), clips.map(\.id))
        XCTAssertEqual(session.history.reply, "Let’s meet tomorrow at 3 PM.\nHi everyone!")
        XCTAssertEqual(try session.recipient?.invitation(at: example), "Hi Alex, join us for a photo session on 3/14!")
        XCTAssertEqual(TutorialShortcut.all.first?.title, "Select Area")

        language.selection = .japanese
        XCTAssertEqual(session.history.items, clips)
        XCTAssertEqual(session.history.reply, clips[1].text + "\n" + clips[0].text)
    }

    func testSamplePasteUsesSelectedOrderAndCanBeRetried() {
        var history = TutorialHistory()
        let clips = history.items
        history.select(clips[2].id, multiple: true)
        history.select(clips[0].id, multiple: true)
        history.paste()
        XCTAssertEqual(history.reply, clips[2].text + "\n" + clips[0].text)
        history.select(clips[2].id, multiple: true)
        XCTAssertNil(history.reply)
        history.paste()
        XCTAssertEqual(history.reply, clips[0].text)
        history.select(clips[1].id, multiple: false)
        XCTAssertTrue(history.selection.order.isEmpty)
        history.paste()
        XCTAssertEqual(history.reply, clips[1].text)
        history.select(clips[0].id, multiple: true)
        history.move(1)
        XCTAssertTrue(history.selection.order.isEmpty)
        history.paste()
        XCTAssertEqual(history.reply, clips[1].text)
    }

    func testFixturePreservesFreshInstallWithoutWritingPreferences() throws {
        let (defaults, name) = try preferences()
        let fixture = launch(defaults, fixture: true, hasLibrary: true, permission: true)
        XCTAssertNil(fixture.step)
        XCTAssertTrue(defaults.persistentDomain(forName: name)?.isEmpty ?? true)
        XCTAssertEqual(launch(defaults).step, .welcome)
    }

    func testRepeatingVAndReleasingAllModifiersPastesOnlyTheSelectedSample() throws {
        let (defaults, name) = try preferences()
        let session = launch(defaults)
        session.next()
        XCTAssertEqual(session.historyBinding.name, "⌘⇧V")
        session.changeModifiers([.command, .shift, .capsLock])
        XCTAssertEqual(session.held, [.shift, .command])
        session.pressHistory()
        XCTAssertTrue(session.historyOpen)
        XCTAssertEqual(session.history.selection.cursor, session.history.items.first?.id)
        session.pressHistory()
        session.pressHistory()
        XCTAssertEqual(session.history.selection.cursor, session.history.items.last?.id)
        session.changeModifiers(.shift)
        XCTAssertNil(session.history.reply)
        session.changeModifiers([])
        XCTAssertEqual(session.history.reply, session.history.items.last?.text)
        XCTAssertEqual(session.taps, 0)
        XCTAssertTrue(session.held.isEmpty)
        session.pressHistory()
        XCTAssertNil(session.history.reply)
        for _ in session.history.items { session.pressHistory() }
        session.changeModifiers([])
        XCTAssertEqual(session.history.reply, session.history.items.first?.text)
        XCTAssertEqual(defaults.persistentDomain(forName: name) as? [String: String],
                       ["tutorial.progress": "clipboard"])
    }

    func testSingleTapLeavesHistoryOpenAndInterruptionsNeverAutoPaste() throws {
        let session = launch(try preferences().defaults)
        session.next()
        for _ in 0..<2 {
            session.pressHistory()
            session.changeModifiers([])
            XCTAssertTrue(session.historyOpen)
            XCTAssertNil(session.history.reply)
        }
        session.pressHistory()
        session.pressHistory()
        session.changeModifiers(.command)
        session.changeModifiers([.command, .shift])
        session.changeModifiers([])
        XCTAssertNil(session.history.reply)
        for interrupt in [session.cancelHeldKeys, session.cancelOrDismiss, session.next] {
            session.pressHistory()
            session.pressHistory()
            interrupt()
            session.changeModifiers([])
            XCTAssertNil(session.history.reply)
            XCTAssertEqual(session.taps, 0)
        }
        XCTAssertEqual(session.step, .snippet)
        let cursor = session.history.selection.cursor
        session.pressHistory()
        XCTAssertEqual(session.taps, 0)
        XCTAssertEqual(session.history.selection.cursor, cursor)
    }

    func testCaptureAndOCRRespondOnlyOnTheirPagesAndResetOnReplay() throws {
        let session = launch(try preferences().defaults)
        session.pressCapture("2")
        XCTAssertFalse(session.captureArmed)
        session.go(to: .capture)
        for digit in ["6", "7", "8", "9"] { session.pressCapture(digit) }
        XCTAssertFalse(session.captureArmed)
        XCTAssertNil(session.editTool)
        session.pressCapture("2")
        XCTAssertTrue(session.captureArmed)
        session.cancelOrDismiss()
        XCTAssertEqual(session.step, .capture)
        XCTAssertFalse(session.captureArmed)
        session.pressCapture("2")
        session.captureSelection = TutorialRegion.example
        session.next()
        session.pressCapture("8")
        XCTAssertEqual(session.editTool, .text)
        session.replay()
        XCTAssertFalse(session.captureArmed)
        XCTAssertNil(session.editTool)
        XCTAssertNil(session.captureSelection)
    }

    func testFixtureCannotConsumeOrAdvanceInterruptedProgress() throws {
        let (defaults, name) = try preferences()
        launch(defaults).go(to: .permission)
        let before = try XCTUnwrap(defaults.persistentDomain(forName: name)) as NSDictionary
        let fixture = launch(defaults, fixture: true, permission: true)
        XCTAssertNil(fixture.step)
        let after = try XCTUnwrap(defaults.persistentDomain(forName: name)) as NSDictionary
        XCTAssertEqual(after, before)
        XCTAssertEqual(launch(defaults).step, .permission)
    }
}
