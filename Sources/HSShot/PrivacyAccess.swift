import AppKit
import Observation

enum PrivacyPane: String, CaseIterable {
    case accessibility = "Privacy_Accessibility"
    case screenRecording = "Privacy_ScreenCapture"

    var title: String { title(on: ProcessInfo.processInfo.operatingSystemVersion) }

    func title(on version: OperatingSystemVersion) -> String {
        switch self {
        case .accessibility:
            // The combined pane in 27.0–27.2 retained the Accessibility URL.
            if version.majorVersion == 27, version.minorVersion < 3 {
                return L("デバイスの制御とデータへのアクセス")
            }
            return L("アクセシビリティ")
        case .screenRecording:
            return L("画面収録とシステムオーディオ録音")
        }
    }

    var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?" + rawValue)!
    }

    func isGranted() -> Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }
}

/// A status check must never display a system prompt or read screen/clipboard contents.
@MainActor @Observable final class PrivacyAccess {
    private(set) var granted: Set<PrivacyPane> = []
    private let check: (PrivacyPane) -> Bool
    private let requestScreen: () -> Bool
    private let openURL: (URL) -> Bool
    var accessibilityChanged: (Bool) -> Void = { _ in }

    init(check: @escaping (PrivacyPane) -> Bool = { $0.isGranted() },
         requestScreen: @escaping () -> Bool = { CGRequestScreenCaptureAccess() },
         openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.check = check
        self.requestScreen = requestScreen
        self.openURL = openURL
        refresh()
    }

    func refresh() {
        let current = Set(PrivacyPane.allCases.filter(check))
        guard current != granted else { return }
        let changed = current.contains(.accessibility) != granted.contains(.accessibility)
        granted = current
        if changed { accessibilityChanged(current.contains(.accessibility)) }
    }

    @discardableResult
    func open(_ pane: PrivacyPane, requestIfNeeded: Bool = true) -> Bool {
        if pane == .screenRecording, requestIfNeeded, !check(pane), requestScreen() {
            refresh()
            return true
        }
        if openURL(pane.settingsURL) { return true }
        // Opening the parent pane still requires manual navigation.
        _ = openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
        return false
    }
}
