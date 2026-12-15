import Foundation
import XCTest
@testable import HSShot

@MainActor
final class AppUpdateControllerTests: XCTestCase {
    private let current = "1.4.1"
    private let samplePackage = URL(fileURLWithPath: "/fixture/HS-Shot-1.5.0.pkg")

    private func preferences() throws -> UserDefaults {
        let name = "HSShot-controller-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    /// Build a real, validated release from an isolated URLProtocol response.
    private func release(_ version: String) async throws -> SoftwareUpdateRelease {
        let repository = "https://github.com/kaiamucun/HS_Shot"
        let api = "https://api.github.com/repos/kaiamucun/HS_Shot/releases?per_page=100&page=1"
        let name = "HS-Shot-" + version + ".pkg"
        let assets: [[String: Any]] = [name, name + ".sha256"].map { filename in
            ["name": filename, "size": 128, "state": "uploaded",
             "browser_download_url": repository + "/releases/download/v" + version + "/" + filename]
        }
        let metadata: [String: Any] = ["tag_name": "v" + version, "html_url": repository + "/releases/tag/v" + version,
                                       "draft": false, "prerelease": false, "assets": assets]
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateStub.self]
        configuration.httpAdditionalHeaders = ["X-HSShot-Test-ID": id]
        UpdateStub.install(routes: [api: .init(data: try JSONSerialization.data(withJSONObject: [metadata]))], id: id)
        defer { UpdateStub.remove(id: id) }
        let service = SoftwareUpdateService(session: URLSession(configuration: configuration))
        let result = try await service.check(currentVersion: current)
        return try XCTUnwrap(result)
    }

    private func controller(_ defaults: UserDefaults,
                            find: @escaping (String) async throws -> SoftwareUpdateRelease?,
                            download: @escaping (SoftwareUpdateRelease) async throws -> URL = { _ in
                                XCTFail("Unexpected download"); throw URLError(.unsupportedURL)
                            },
                            notify: @escaping (String) async throws -> Void = { _ in XCTFail("Unexpected notification") },
                            permission: @escaping () async throws -> Bool = { XCTFail("Unexpected permission request"); return false })
        -> AppUpdateController {
        AppUpdateController(version: current, defaults: defaults, findUpdate: find,
                            download: download, notify: notify, requestPermission: permission)
    }

    private func waitUntil(_ description: String, file: StaticString = #filePath, line: UInt = #line,
                           condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), description, file: file, line: line)
    }

    func testStartupChecksOnceAndRejectsOverlappingOrEarlyChecks() async throws {
        var requests: [String] = []
        let model = controller(try preferences()) { version in requests.append(version); return nil }
        XCTAssertTrue(model.autoCheck)
        XCTAssertFalse(model.notificationsEnabled)
        model.start()
        model.start()
        model.checkManually()
        model.checkIfDue(now: Date().addingTimeInterval(7 * 3_600))
        XCTAssertTrue(model.isChecking)
        try await waitUntil("startup check completes") { !model.isChecking }
        XCTAssertEqual(requests, [current])
        XCTAssertNil(model.availableVersion)
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "up to date" : "最新版") == true)

        model.checkIfDue(now: Date().addingTimeInterval(6 * 3_600 - 60))
        XCTAssertFalse(model.isChecking)
        model.checkIfDue(now: Date().addingTimeInterval(6 * 3_600 + 60))
        XCTAssertTrue(model.isChecking)
        try await waitUntil("due check completes") { !model.isChecking }
        XCTAssertEqual(requests, [current, current])
    }

    func testTurningOffAutomaticChecksPersistsAndStillAllowsManualChecks() async throws {
        let defaults = try preferences()
        var checks = 0
        let model = controller(defaults) { _ in checks += 1; return nil }
        model.autoCheck = false
        model.start()
        model.checkIfDue(now: .distantFuture)
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(checks, 0)

        let restarted = controller(defaults) { _ in checks += 1; return nil }
        XCTAssertFalse(restarted.autoCheck)
        restarted.start()
        restarted.checkManually()
        try await waitUntil("manual check completes while automation is off") { !restarted.isChecking }
        XCTAssertEqual(checks, 1)
        restarted.autoCheck = true
        try await waitUntil("reenabling triggers a check") { !restarted.isChecking }
        XCTAssertEqual(checks, 2)
    }

    func testCancellingAnAutomaticCheckIgnoresItsLateResultWithoutLosingManualCheck() async throws {
        let first = try await release("1.5.0")
        var gate: CheckedContinuation<SoftwareUpdateRelease?, Never>?
        var calls = 0
        let model = controller(try preferences()) { _ in
            calls += 1
            if calls == 1 { return await withCheckedContinuation { gate = $0 } }
            return nil
        }
        model.start()
        try await waitUntil("automatic check is in flight") { gate != nil }
        model.autoCheck = false
        XCTAssertFalse(model.isChecking)
        model.checkManually()
        gate?.resume(returning: first)
        try await waitUntil("manual check completes") { !model.isChecking && calls == 2 }
        XCTAssertNil(model.availableVersion)
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "up to date" : "最新版") == true)
    }

    func testCheckFailureCanBeRetriedAndShowsAvailableReleaseWithoutSystemNotifications() async throws {
        let next = try await release("1.5.0")
        var attempts = 0
        let model = controller(try preferences()) { _ in
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            return next
        }
        model.checkManually()
        try await waitUntil("check failed") { !model.isChecking }
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "Couldn’t check for updates" : "確認できませんでした") == true)
        XCTAssertNil(model.availableVersion)
        model.checkManually()
        try await waitUntil("retry succeeded") { !model.isChecking }
        XCTAssertEqual(model.availableVersion, "1.5.0")
        XCTAssertNil(model.message)
    }

    func testSystemNotificationsAreOptInAndDeliveredOncePerVersionAcrossLaunches() async throws {
        let defaults = try preferences()
        let first = try await release("1.5.0")
        let second = try await release("1.6.0")
        var latest = first
        var notified: [String] = []
        var permissions = 0
        let model = controller(defaults, find: { _ in latest }, notify: { notified.append($0) },
                               permission: { permissions += 1; return true })
        model.start()
        try await waitUntil("update appears in app") { !model.isChecking }
        XCTAssertEqual(model.availableVersion, first.version)
        XCTAssertEqual(notified, [])
        model.setNotificationsEnabled(true)
        try await waitUntil("known version is notified after opt-in") { notified == [first.version] }
        XCTAssertEqual(permissions, 1)
        model.checkManually()
        try await waitUntil("repeat check completes") { !model.isChecking }
        latest = second
        model.checkManually()
        try await waitUntil("new version is notified") { !model.isChecking && notified.contains(second.version) }
        XCTAssertEqual(notified, [first.version, second.version])

        let restarted = controller(defaults, find: { _ in latest }, notify: { notified.append($0) })
        XCTAssertTrue(restarted.notificationsEnabled)
        restarted.start()
        try await waitUntil("restarted check completes") { !restarted.isChecking }
        latest = first // A newer release can be withdrawn from the published list.
        restarted.checkManually()
        try await waitUntil("older published release is rechecked") { !restarted.isChecking }
        XCTAssertEqual(restarted.availableVersion, first.version)
        XCTAssertEqual(notified, [first.version, second.version])
    }

    func testDeniedNotificationPermissionRestoresToggleAndExplainsHowToEnable() async throws {
        let defaults = try preferences()
        let model = controller(defaults, find: { _ in nil }, permission: { false })
        model.setNotificationsEnabled(true)
        try await waitUntil("permission denial is reflected") { !model.notificationsEnabled }
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "System Settings" : "システム設定") == true)
        XCTAssertFalse(controller(defaults, find: { _ in nil }).notificationsEnabled)
    }

    func testSlowNotificationCannotCauseRepeatedDeliveryWhenNewerVersionFinishesFirst() async throws {
        let defaults = try preferences()
        let first = try await release("1.5.0")
        let second = try await release("1.6.0")
        var latest = first
        var notified: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        var firstFinished = false
        let model = controller(defaults, find: { _ in latest }, notify: { version in
            notified.append(version)
            if version == first.version && notified.count == 1 {
                await withCheckedContinuation { gate = $0 }
                firstFinished = true
            }
        }, permission: { true })
        model.setNotificationsEnabled(true)
        model.start()
        try await waitUntil("first notification started") { gate != nil && !model.isChecking }
        latest = second
        model.checkManually()
        try await waitUntil("newer notification completes") { notified.contains(second.version) && !model.isChecking }
        latest = first
        model.checkManually()
        try await waitUntil("pending version is offered again") { !model.isChecking }
        gate?.resume()
        try await waitUntil("older notification completes") { firstFinished }
        latest = second
        model.checkManually()
        try await waitUntil("already delivered newer version checked again") { !model.isChecking }
        XCTAssertEqual(notified, [first.version, second.version])
    }

    func testOnlySuccessfulDownloadIsHandedToInstallerAndFailedStepsAreRetryable() async throws {
        let next = try await release("1.5.0")
        let package = samplePackage
        var blocked = true
        var downloadFails = true
        var installerFails = true
        var downloads: [String] = []
        var handoffs: [URL] = []
        let model = controller(try preferences(), find: { _ in next }, download: { release in
            downloads.append(release.version)
            if downloadFails { throw SoftwareUpdateError.digestMismatch }
            return package
        })
        model.prepareToInstall = { if blocked { throw UpdateInstallError.captureInProgress } }
        model.openInstaller = { url in
            handoffs.append(url)
            if installerFails { throw UpdateInstallError.installerUnavailable }
        }
        model.installAvailableUpdate()
        XCTAssertFalse(model.isDownloading)
        model.checkManually()
        try await waitUntil("offer arrives") { !model.isChecking }
        model.installAvailableUpdate()
        XCTAssertFalse(model.isDownloading)
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "capture" : "撮影") == true)
        XCTAssertTrue(downloads.isEmpty)
        blocked = false
        model.installAvailableUpdate()
        model.installAvailableUpdate()
        model.checkManually()
        XCTAssertTrue(model.isDownloading)
        XCTAssertFalse(model.isChecking)
        try await waitUntil("failed download completes") { !model.isDownloading }
        XCTAssertEqual(downloads, [next.version])
        XCTAssertEqual(handoffs, [])
        XCTAssertEqual(model.availableVersion, next.version)
        XCTAssertTrue(model.message?.contains("SHA-256") == true)

        downloadFails = false
        model.installAvailableUpdate()
        try await waitUntil("failed installer handoff finishes") { !model.isDownloading }
        XCTAssertEqual(handoffs, [package])
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "Couldn’t open the macOS installer" : "インストーラを開けませんでした") == true)
        installerFails = false
        model.installAvailableUpdate()
        try await waitUntil("installer receives retry") { !model.isDownloading }
        XCTAssertEqual(handoffs, [package, package])
        XCTAssertEqual(downloads, [next.version, next.version, next.version])
        XCTAssertTrue(model.message?.contains(AppLanguage.shared.isEnglish ? "installer instructions" : "インストーラの案内") == true)
    }
}
