import AppKit
import Carbon

/// The destination is fixed when the panel opens. A focus change to any
/// third app cancels delivery, even if the original app returns later.
@MainActor protocol PasteRecipient {
    var canPaste: Bool { get }
    var focus: PasteFocus { get }
    func activateForPaste() -> Bool
    func postPaste() -> Bool
}

enum PasteFocus { case waiting, destination, elsewhere }

@MainActor struct ApplicationRecipient: PasteRecipient {
    let app: NSRunningApplication
    var canPaste: Bool { !app.isTerminated && AXIsProcessTrusted() }

    var focus: PasteFocus {
        guard let front = NSWorkspace.shared.frontmostApplication else { return .waiting }
        if front.processIdentifier == app.processIdentifier { return app.isActive ? .destination : .waiting }
        return front.processIdentifier == ProcessInfo.processInfo.processIdentifier ? .waiting : .elsewhere
    }

    func activateForPaste() -> Bool { app.activate(options: []) }

    func postPaste() -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
              canPaste, focus == .destination else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
        return true
    }
}

enum PasteDelivery: Equatable {
    case posted, manual, cancelled

    @MainActor static func deliver(to recipient: PasteRecipient, board: NSPasteboard, change: Int,
                                   delay: Duration = .milliseconds(35)) async -> Self {
        guard !Task.isCancelled, board.changeCount == change, recipient.focus != .elsewhere else { return .cancelled }
        guard recipient.canPaste, recipient.focus == .destination || recipient.activateForPaste() else { return .manual }
        for _ in 0..<16 {
            do { try await Task.sleep(for: delay) } catch { return .cancelled }
            guard !Task.isCancelled, board.changeCount == change else { return .cancelled }
            guard recipient.canPaste else { return .manual }
            switch recipient.focus {
            case .elsewhere: return .cancelled
            case .waiting: continue
            case .destination:
                guard board.changeCount == change else { return .cancelled }
                return recipient.postPaste() ? .posted : .manual
            }
        }
        return .manual
    }
}
