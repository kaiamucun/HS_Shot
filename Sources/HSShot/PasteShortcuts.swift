import AppKit
import Carbon
import Combine

enum PasteAction: UInt32, CaseIterable {
    case history = 11, resume, sampler, commands

    var title: String {
        switch self {
        case .history: return L("コピー履歴")
        case .resume: return L("編集を再開")
        case .sampler: return L("スポイト")
        case .commands: return L("履歴の操作メニュー")
        }
    }

    struct Binding {
        let name: String
        let code: Int
        let modifiers: Int

        var eventModifiers: NSEvent.ModifierFlags {
            var flags: NSEvent.ModifierFlags = []
            if modifiers & cmdKey != 0 { flags.insert(.command) }
            if modifiers & shiftKey != 0 { flags.insert(.shift) }
            if modifiers & optionKey != 0 { flags.insert(.option) }
            if modifiers & controlKey != 0 { flags.insert(.control) }
            return flags
        }
    }

    // Global shortcuts are off until explicitly selected, so installing the
    // update cannot take an existing app's shortcut away on next login.
    var bindings: [Binding] {
        let key: (String, Int)
        switch self {
        case .history: key = ("V", kVK_ANSI_V)
        case .resume: key = ("E", kVK_ANSI_E)
        case .sampler: key = ("C", kVK_ANSI_C)
        case .commands: key = ("K", kVK_ANSI_K)
        }
        let primary: (String, Int) = self == .commands ? ("⌘", cmdKey) :
            self == .sampler ? ("⌃⌘", controlKey | cmdKey) : ("⌘⇧", cmdKey | shiftKey)
        return [Binding(name: L("オフ"), code: 0, modifiers: 0),
                Binding(name: primary.0 + key.0, code: key.1, modifiers: primary.1),
                Binding(name: "⌥⌘" + key.0, code: key.1, modifiers: optionKey | cmdKey),
                Binding(name: "⌃⌥⌘" + key.0, code: key.1, modifiers: controlKey | optionKey | cmdKey)]
    }
}

struct DoubleCopyGesture {
    private var first: (time: TimeInterval, app: String)?

    mutating func press(time: TimeInterval, app: String) -> Bool {
        if let first, first.app == app, (0.02...0.55).contains(time - first.time) {
            self.first = nil
            return true
        }
        first = (time, app)
        return false
    }

    mutating func cancel() { first = nil }
}

/// Only a new V down after its own key-up can advance history.
struct HistoryKeyGesture {
    private var down = false
    private var lastEvent = -TimeInterval.infinity

    mutating func receive(pressed: Bool, at time: TimeInterval) -> Bool {
        guard time >= lastEvent else { return false }
        lastEvent = time
        guard pressed != down else { return false }
        down = pressed
        return pressed
    }
}

@MainActor final class PasteShortcuts: ObservableObject {
    private static let autoPasteKey = "paste.autoPaste"
    @Published var autoPaste: Bool {
        didSet { defaults.set(autoPaste, forKey: Self.autoPasteKey) }
    }
    @Published private(set) var choices: [PasteAction: Int] = [:]
    @Published private(set) var conflicts: Set<PasteAction> = []
    @Published private(set) var doubleCopy = false
    @Published private(set) var listening = false
    var onDoubleCopy: (String) -> Void = { _ in }
    private let defaults: UserDefaults
    private var references: [PasteAction: EventHotKeyRef] = [:]
    private var monitor: Any?
    private var gesture = DoubleCopyGesture()
    private var historyKey = HistoryKeyGesture()
    private var firstChange: Int?
    private var pending: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // An absent preference opts in. Never overwrite an explicit opt-out
        // when the app launches or macOS changes Accessibility access.
        autoPaste = defaults.object(forKey: Self.autoPasteKey) as? Bool ?? true
    }

    func canAutoPaste(to recipient: PasteRecipient?) -> Bool {
        autoPaste && recipient?.canPaste == true
    }

    func start() {
        for action in PasteAction.allCases {
            let stored = defaults.object(forKey: key(action)) as? Int ?? (action == .commands ? 1 : 0)
            choices[action] = action.bindings.indices.contains(stored) ? stored : 0
            register(action)
        }
        doubleCopy = defaults.bool(forKey: "paste.doubleCopy")
        observeCopies()
    }

    func stop() {
        historyKey = HistoryKeyGesture()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        listening = false
        pending?.cancel()
        for reference in references.values { UnregisterEventHotKey(reference) }
        references.removeAll()
    }

    private func key(_ action: PasteAction) -> String { "paste.shortcut.\(action.rawValue)" }

    func choose(_ index: Int, for action: PasteAction) {
        guard action.bindings.indices.contains(index) else { return }
        choices[action] = index
        defaults.set(index, forKey: key(action))
        register(action)
    }

    func retry() {
        for action in Array(conflicts) { register(action) }
        observeCopies()
    }

    private func register(_ action: PasteAction) {
        if action == .history { historyKey = HistoryKeyGesture() }
        if let ref = references.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
        conflicts.remove(action)
        guard action != .commands, let index = choices[action], index > 0 else { return }
        let binding = action.bindings[index]
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(binding.code), UInt32(binding.modifiers),
            EventHotKeyID(signature: 0x48535348, id: action.rawValue), GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { references[action] = ref }
        else { conflicts.insert(action) }
    }

    var historyModifiers: NSEvent.ModifierFlags {
        PasteAction.history.bindings[choices[.history] ?? 0].eventModifiers
    }

    func historyPress(pressed: Bool, at time: TimeInterval) -> Bool {
        references[.history] != nil && historyKey.receive(pressed: pressed, at: time)
    }

    func opensCommands(_ event: NSEvent) -> Bool {
        guard let index = choices[.commands], index > 0 else { return false }
        let key = PasteAction.commands.bindings[index]
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        return event.keyCode == key.code && modifiers == key.eventModifiers
    }

    func setDoubleCopy(_ enabled: Bool) {
        doubleCopy = enabled
        defaults.set(enabled, forKey: "paste.doubleCopy")
        observeCopies()
    }

    func accessibilityChanged(_ allowed: Bool) {
        guard doubleCopy, listening != allowed else { return }
        observeCopies()
    }

    private func observeCopies() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pending?.cancel()
        gesture.cancel()
        listening = false
        guard doubleCopy && AXIsProcessTrusted() else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            self?.handleCopy(event)
        }
        listening = monitor != nil
    }

    private func handleCopy(_ event: NSEvent) {
        // Never inspect characters or persist keyboard events. A non-copy key,
        // release of Command, or change of source ends the gesture.
        guard event.type == .keyDown, event.keyCode == kVK_ANSI_C, !event.isARepeat,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            gesture.cancel()
            if event.type == .keyDown { pending?.cancel() }
            return
        }
        let count = NSPasteboard.general.changeCount
        guard gesture.press(time: event.timestamp, app: source), let baseline = firstChange else {
            firstChange = count
            return
        }
        firstChange = nil
        pending?.cancel()
        pending = Task { [weak self] in
            for attempt in 0..<12 {
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled, self?.doubleCopy == true,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == source else { return }
                let latest = NSPasteboard.general.changeCount
                if latest != count || (attempt >= 3 && latest != baseline) {
                    self?.onDoubleCopy(source)
                    return
                }
            }
        }
    }
}
