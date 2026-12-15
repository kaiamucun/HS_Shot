import AppKit
import ScreenCaptureKit

@MainActor
enum SharingWindowCapture {
    static func selectAndCapture() async throws -> CGImage? {
        let windows = try await windowsForCapture(onlyOnScreen: true)
        try Task.checkCancellation()
        guard !windows.isEmpty else { throw CaptureError.failed(L("撮影できるウィンドウがありません。対象のウィンドウを表示してください。")) }
        guard let selected = choose(from: windows) else { return nil }
        try Task.checkCancellation()
        // The target may have closed or changed screens while the picker was open.
        guard let current = try await windowsForCapture(onlyOnScreen: false).first(where: {
            $0.windowID == selected.windowID && $0.owningApplication?.processID == selected.owningApplication?.processID
        }) else { throw CaptureError.failed(L("選んだウィンドウが見つかりません。対象を表示して選び直してください。")) }
        try Task.checkCancellation()
        let filter = SCContentFilter(desktopIndependentWindow: current)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private static func windowsForCapture(onlyOnScreen: Bool) async throws -> [SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onlyOnScreen)
        return content.windows.filter { window in
            guard let owner = window.owningApplication else { return false }
            return owner.processID != ProcessInfo.processInfo.processIdentifier &&
                   window.windowLayer >= NSWindow.Level.normal.rawValue && window.windowLayer <= NSWindow.Level.modalPanel.rawValue &&
                   window.frame.width > 1 && window.frame.height > 1
        }
    }

    private static func choose(from windows: [SCWindow]) -> SCWindow? {
        let entries = windows.map { window in
            let owner = window.owningApplication
            let name = owner?.applicationName ?? ""
            let app = name.isEmpty ? (owner?.bundleIdentifier ?? L("アプリ")) : name
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (window: window, label: app + " — " + (title.isEmpty ? L("名称未設定") : title))
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        let counts = Dictionary(grouping: entries, by: \.label)
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 28), pullsDown: false)
        picker.menu?.autoenablesItems = false
        picker.setAccessibilityLabel(L("撮影するウィンドウ"))
        for entry in entries {
            let suffix = counts[entry.label, default: []].count > 1 ? " (#\(entry.window.windowID))" : ""
            let item = NSMenuItem(title: entry.label + suffix, action: nil, keyEquivalent: "")
            item.representedObject = entry.window
            picker.menu?.addItem(item)
        }
        picker.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = L("共有用に撮影するウィンドウを選択")
        alert.accessoryView = picker
        alert.addButton(withTitle: L("撮影"))
        alert.addButton(withTitle: L("キャンセル")).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return picker.selectedItem?.representedObject as? SCWindow
    }
}
