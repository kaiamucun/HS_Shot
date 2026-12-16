import XCTest
@testable import HSShot

@MainActor final class PrivacyAccessTests: XCTestCase {
    func testRefreshIsReadOnlyAndNotifiesOnlyOnAccessibilityTransitions() {
        var system = Set<PrivacyPane>()
        var changes = [Bool]()
        let access = PrivacyAccess(check: { system.contains($0) },
                                   requestScreen: { XCTFail("Unexpected screen prompt"); return false },
                                   openURL: { _ in XCTFail("Unexpected Settings launch"); return false })
        access.accessibilityChanged = { changes.append($0) }
        XCTAssertTrue(access.granted.isEmpty)
        system.insert(.screenRecording)
        access.refresh()
        XCTAssertEqual(access.granted, [.screenRecording])
        system.insert(.accessibility)
        access.refresh()
        access.refresh()
        XCTAssertEqual(access.granted, [.screenRecording, .accessibility])
        system.remove(.screenRecording)
        access.refresh()
        XCTAssertEqual(access.granted, [.accessibility])
        system.removeAll()
        access.refresh()
        XCTAssertEqual(changes, [true, false])
        XCTAssertTrue(access.granted.isEmpty)
    }

    func testOpensCorrectPaneEvenWhenAlreadyAllowed() {
        var urls = [String]()
        let access = PrivacyAccess(check: { _ in true },
                                   requestScreen: { XCTFail("Already granted"); return false },
                                   openURL: { urls.append($0.absoluteString); return true })
        access.open(.accessibility)
        access.open(.screenRecording)
        XCTAssertEqual(urls, [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ])
    }

    func testFirstRequestAndRetryAreSeparateFromOpeningAccessibility() {
        var requests = 0
        var urls = [URL]()
        var allowed = false
        let access = PrivacyAccess(check: { $0 == .screenRecording && allowed },
                                   requestScreen: { requests += 1; return allowed },
                                   openURL: { urls.append($0); return true })
        access.open(.accessibility)
        XCTAssertEqual(requests, 0)
        access.open(.screenRecording)
        XCTAssertEqual(requests, 1)
        access.open(.screenRecording, requestIfNeeded: false)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(urls, [PrivacyPane.accessibility.settingsURL, PrivacyPane.screenRecording.settingsURL,
                              PrivacyPane.screenRecording.settingsURL])
        XCTAssertTrue(access.granted.isEmpty)
        allowed = true
        access.refresh()
        XCTAssertEqual(access.granted, [.screenRecording])
    }

    func testNewScreenGrantIsVisibleWithoutAnotherPrompt() {
        var allowed = false
        let access = PrivacyAccess(check: { $0 == .screenRecording && allowed },
                                   requestScreen: { allowed = true; return true },
                                   openURL: { _ in XCTFail("No extra window after approval"); return false })
        access.open(.screenRecording)
        XCTAssertEqual(access.granted, [.screenRecording])
    }

    func testFailedDeepLinkProvidesManualRoute() {
        var urls = [URL]()
        let access = PrivacyAccess(check: { _ in false },
                                   requestScreen: { XCTFail("Unexpected prompt"); return false },
                                   openURL: { urls.append($0); return false })
        XCTAssertFalse(access.open(.accessibility))
        XCTAssertEqual(urls.map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security"
        ])
    }

    func testAccessibilityNameMatchesMacOSPrivacyPane() {
        let pane = PrivacyPane.accessibility
        for (major, minor) in [(14, 0), (26, 4), (27, 0), (27, 2), (27, 3)] {
            let os = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            let expected = major == 27 && minor < 3 ? L("デバイスの制御とデータへのアクセス") : L("アクセシビリティ")
            XCTAssertEqual(pane.title(on: os), expected)
        }
    }

    func testOnlyScreenPermissionErrorsOfferScreenSettings() {
        XCTAssertTrue(WorkspaceIssue(CaptureError.permissionDenied).needsScreenAccess)
        XCTAssertTrue(WorkspaceIssue(RecordingError.permissionDenied).needsScreenAccess)
        XCTAssertFalse(WorkspaceIssue(CaptureError.failed("permissionDenied")).needsScreenAccess)
        XCTAssertFalse(WorkspaceIssue(RecordingError.noDisplay).needsScreenAccess)
        XCTAssertFalse(WorkspaceIssue(LibraryError.missingFile).needsScreenAccess)
        XCTAssertFalse(WorkspaceIssue(message: CaptureError.permissionDenied.localizedDescription).needsScreenAccess)
    }
}
