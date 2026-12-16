import AppKit

@MainActor enum CaptureCountdown {
    static func wait(seconds: Double) async throws {
        guard seconds.isFinite, (0...3_600).contains(seconds) else { throw CaptureError.invalidDelay }
        try Task.checkCancellation()
        guard seconds > 0 else { return }

        let panel = Panel()
        defer { panel.orderOut(nil); panel.close() }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 30))
        }
        try await panel.count(seconds: seconds) { panel.orderFrontRegardless() }
    }

    final class Panel: NSPanel {
        let label = NSTextField(labelWithString: "")
        let cancelButton = NSButton(title: L("キャンセル"), target: nil, action: #selector(stopCountdown))
        private var timer: Task<Void, Error>?
        private var remaining = 0 {
            didSet { updateLabel() }
        }
        override var canBecomeKey: Bool { false }

        init() {
            super.init(contentRect: NSRect(x: 0, y: 0, width: 268, height: 58),
                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            animationBehavior = .none
            level = .floating
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            appearance = NSAppearance(named: .aqua)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true

            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 18, weight: .medium)
            icon.contentTintColor = NSColor(ShotTheme.accent)
            icon.setContentHuggingPriority(.required, for: .horizontal)
            label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            label.textColor = NSColor(ShotTheme.text)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            cancelButton.target = self
            let stack = NSStackView(views: [icon, label, cancelButton])
            stack.distribution = .fill
            stack.spacing = 10
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
            stack.wantsLayer = true
            stack.layer?.cornerRadius = 13
            stack.layer?.backgroundColor = NSColor.white.cgColor
            contentView = stack
            NotificationCenter.default.addObserver(self, selector: #selector(languageChanged),
                                                   name: AppLanguage.didChange, object: nil)
        }

        @objc private func languageChanged() {
            cancelButton.title = L("キャンセル")
            updateLabel()
        }

        private func updateLabel() {
            if remaining > 0 { label.stringValue = L("撮影まで %@ 秒", String(remaining)) }
        }

        @objc private func stopCountdown() { timer?.cancel() }

        func count(seconds: Double, onStart: () -> Void = {}) async throws {
            // Absolute boundaries avoid accumulating drift when the main run loop is busy.
            let first = Int(ceil(seconds))
            remaining = first
            let deadline = ContinuousClock.now + .seconds(seconds)
            let task = Task { [weak self] in
                for remaining in stride(from: first - 1, through: 0, by: -1) {
                    try await Task.sleep(until: deadline - .seconds(remaining), clock: .continuous)
                    if remaining > 0 { self?.remaining = remaining }
                }
            }
            timer = task
            defer { timer = nil }
            onStart()
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
        }
    }
}
