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
        for expected in [TutorialStep.permission, .capture, .editing, .clipboard, .shortcuts] {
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
        XCTAssertEqual(restored.step, .editing)
        XCTAssertEqual(launch(defaults, permission: true).step, .editing)
    }

    func testPermissionPageOnlyAdvancesOnRestartWhenAccessWasGranted() throws {
        let defaults = try preferences().defaults
        let session = launch(defaults)
        session.next()
        XCTAssertEqual(session.step, .permission)
        XCTAssertEqual(launch(defaults).step, .permission)
        XCTAssertEqual(launch(defaults, permission: true).step, .capture)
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
        XCTAssertEqual(session.step, .permission)
        XCTAssertNil(launch(defaults, permission: true).step)
    }

    func testFixturePreservesFreshInstallWithoutWritingPreferences() throws {
        let (defaults, name) = try preferences()
        let fixture = launch(defaults, fixture: true, hasLibrary: true, permission: true)
        XCTAssertNil(fixture.step)
        XCTAssertTrue(defaults.persistentDomain(forName: name)?.isEmpty ?? true)
        XCTAssertEqual(launch(defaults).step, .welcome)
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
