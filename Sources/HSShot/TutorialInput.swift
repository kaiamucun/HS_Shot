import AppKit
import Carbon

/// The same chords drive practice and the registered actions. Lessons never
/// register a new global shortcut, even when the user's history key is off.
struct TutorialInput {
    static let captures: [(id: UInt32, code: Int, digit: String)] = [
        (1, kVK_ANSI_2, "2"), (2, kVK_ANSI_6, "6"), (3, kVK_ANSI_7, "7"),
        (4, kVK_ANSI_8, "8"), (5, kVK_ANSI_9, "9")
    ]
    static let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    enum Action: Equatable {
        case pass, consume, history, capture(String), stopRecording
    }

    private var heldCaptures = Set<UInt32>()

    mutating func carbon(id: UInt32, pressed: Bool, focused: Bool, recording: Bool) -> Action {
        // Always forward releases to the history key's existing repeat filter,
        // even if focus changed between key-down and key-up.
        guard pressed else {
            heldCaptures.remove(id)
            return .pass
        }
        // A held practice shortcut must never become a real capture on dismissal.
        if heldCaptures.contains(id) { return .consume }
        guard focused else { return .pass }
        if id == PasteAction.history.rawValue { return .history }
        guard let capture = Self.captures.first(where: { $0.id == id }) else { return .consume }
        heldCaptures.insert(id)
        return capture.digit == "9" && recording ? .stopRecording : .capture(capture.digit)
    }

    /// Local key events can supply a chord when Carbon does not own it.
    /// Never fire twice for a registered chord or for a held key's repeat.
    static func local(code: Int, flags: NSEvent.ModifierFlags, repeated: Bool,
                      history: PasteAction.Binding, historyRegistered: Bool,
                      captureConflicts: Set<String>, recording: Bool) -> Action {
        let held = flags.intersection(modifiers)
        if code == history.code, !held.isEmpty, held == history.eventModifiers {
            return repeated || historyRegistered ? .consume : .history
        }
        guard held == [.command, .shift], let capture = captures.first(where: { $0.code == code }) else {
            return .pass
        }
        guard !repeated, captureConflicts.contains(capture.digit) else { return .consume }
        return capture.digit == "9" && recording ? .stopRecording : .capture(capture.digit)
    }
}
