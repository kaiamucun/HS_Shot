import AppKit
import Combine
import UserNotifications

@MainActor
final class AppUpdateController: ObservableObject {
    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.5"
    private static let interval: TimeInterval = 6 * 60 * 60

    @Published private(set) var availableVersion: String?
    @Published private(set) var isChecking = false
    @Published private(set) var isDownloading = false
    @Published private var statusText: (() -> String)?
    var message: String? { statusText?() }
    @Published private(set) var notificationsEnabled: Bool
    @Published var autoCheck: Bool {
        didSet {
            guard autoCheck != oldValue else { return }
            defaults.set(autoCheck, forKey: "updates.autoCheck")
            guard started else { return }
            if autoCheck { check(automatically: true) }
            else if checkingAutomatically {
                checkTask?.cancel()
                isChecking = false
                checkingAutomatically = false
            }
        }
    }

    var prepareToInstall: () throws -> Void = {}
    var openInstaller: (URL) async throws -> Void = { _ in throw UpdateInstallError.installerUnavailable }
    private let defaults: UserDefaults
    private let version: String
    private let findUpdate: (String) async throws -> SoftwareUpdateRelease?
    private let download: (SoftwareUpdateRelease) async throws -> URL
    private let notify: (String) async throws -> Void
    private let requestPermission: () async throws -> Bool
    private var release: SoftwareUpdateRelease?
    var usesDiskImage: Bool { release?.isDiskImage == true }
    var commandVersion: String? { release?.hasCommandArchive == true ? release?.version : nil }
    var installNotice: String {
        usesDiskImage
            ? L("ダウンロード後に下書きを保存し、DMGを開いてWacoを終了します。アプリをApplicationsにドラッグしてください。")
            : L("ダウンロード後は編集中の下書きを保存し、インストーラを開いてWacoを終了します。")
    }
    private var started = false
    private var checkingAutomatically = false
    private var lastAttempt: Date?
    private var scheduledCheck: Timer?
    private var wakeSubscription: AnyCancellable?
    private var checkTask: Task<Void, Never>?
    private var notificationsInProgress: Set<String> = []
    private var notificationPreferenceRevision = 0

    convenience init() {
        let service = SoftwareUpdateService()
        self.init(version: Self.currentVersion, defaults: .standard, findUpdate: { try await service.check(currentVersion: $0) },
                  download: { try await service.download($0) }, notify: { version in
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let content = UNMutableNotificationContent()
            content.title = L("Waco のアップデートがあります")
            content.body = L("v%@ を利用できます。通知を開くと更新できます。", version)
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hs-shot-update", content: content, trigger: nil))
        }, requestPermission: {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        })
    }

    init(version: String, defaults: UserDefaults, findUpdate: @escaping (String) async throws -> SoftwareUpdateRelease?,
         download: @escaping (SoftwareUpdateRelease) async throws -> URL, notify: @escaping (String) async throws -> Void,
         requestPermission: @escaping () async throws -> Bool) {
        self.version = version
        self.defaults = defaults
        self.findUpdate = findUpdate
        self.download = download
        self.notify = notify
        self.requestPermission = requestPermission
        autoCheck = defaults.object(forKey: "updates.autoCheck") as? Bool ?? true
        notificationsEnabled = defaults.bool(forKey: "updates.systemNotifications")
    }

    func start() {
        guard !started else { return }
        started = true
        if autoCheck { check(automatically: true) }
        let timer = Timer(fire: Date().addingTimeInterval(Self.interval), interval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.autoCheck else { return }
                self.check(automatically: true)
            }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        scheduledCheck = timer
        wakeSubscription = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.checkIfDue() } }
    }

    deinit { scheduledCheck?.invalidate(); checkTask?.cancel() }

    func checkIfDue(now: Date = Date()) {
        guard autoCheck, lastAttempt.map({ now.timeIntervalSince($0) >= Self.interval || now < $0 }) ?? true else { return }
        check(automatically: true)
    }

    func checkManually() { check(automatically: false) }

    private func check(automatically: Bool) {
        guard !isChecking && !isDownloading else { return }
        isChecking = true
        checkingAutomatically = automatically
        lastAttempt = Date()
        checkTask = Task { [weak self, findUpdate, version] in
            do {
                let result = try await findUpdate(version)
                guard let self, !Task.isCancelled else { return }
                release = result
                availableVersion = result?.version
                statusText = result == nil ? { L("Waco v%@ は最新版です。", version) } : nil
                notifyIfNeeded()
            } catch {
                guard let self, !Task.isCancelled else { return }
                statusText = { L("アップデートを確認できませんでした。%@", error.localizedDescription) }
            }
            self?.isChecking = false
            self?.checkingAutomatically = false
        }
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        notificationPreferenceRevision += 1
        let revision = notificationPreferenceRevision
        notificationsEnabled = enabled
        defaults.set(enabled, forKey: "updates.systemNotifications")
        guard enabled else { return }
        Task {
            let allowed = (try? await requestPermission()) == true
            guard revision == notificationPreferenceRevision else { return }
            if allowed { notifyIfNeeded() }
            else {
                notificationsEnabled = false
                defaults.set(false, forKey: "updates.systemNotifications")
                statusText = { L("macOSの「システム設定」→「通知」でWacoの通知を許可してください。") }
            }
        }
    }

    private func notifyIfNeeded() {
        guard notificationsEnabled, let version = availableVersion,
              !(defaults.stringArray(forKey: "updates.notifiedVersions") ?? []).contains(version),
              notificationsInProgress.insert(version).inserted else { return }
        Task {
            defer { notificationsInProgress.remove(version) }
            guard notificationsEnabled, availableVersion == version else { return }
            do {
                try await notify(version)
                var notified = defaults.stringArray(forKey: "updates.notifiedVersions") ?? []
                notified.append(version)
                defaults.set(notified, forKey: "updates.notifiedVersions")
            } catch {
                statusText = { L("macOSに通知を表示できませんでした。アプリ内から更新できます。") }
            }
        }
    }

    func installAvailableUpdate() {
        guard let release, !isChecking, !isDownloading else { return }
        do { try prepareToInstall() }
        catch { statusText = { error.localizedDescription }; return }
        isDownloading = true
        statusText = nil
        Task {
            defer { isDownloading = false }
            do {
                let package = try await download(release)
                do { try await openInstaller(package) }
                catch {
                    // Installer hasn't taken ownership. Remove only our unconsumed download.
                    try? FileManager.default.removeItem(at: package)
                    throw error
                }
                statusText = {
                    release.isDiskImage ? L("WacoをApplicationsへドラッグして更新してください。") : L("インストーラの案内に沿って更新してください。")
                }
            } catch { statusText = { L("アップデートを開始できませんでした。%@", error.localizedDescription) } }
        }
    }
}

enum UpdateInstallError: LocalizedError {
    case captureInProgress, installerUnavailable
    var errorDescription: String? {
        switch self {
        case .captureInProgress: return L("撮影・録画・スクロール結合を完了してから、もう一度お試しください。")
        case .installerUnavailable: return L("macOSのインストーラを開けませんでした。")
        }
    }
}
