import Combine
import AppKit

enum TutorialStep: String, CaseIterable {
    // Raw values are saved between launches, including by older versions.
    case welcome, clipboard, snippet, capture, editing
    case permission = "setup"
    case shortcuts

    var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
}

@MainActor
final class TutorialSession: ObservableObject {
    @Published private(set) var step: TutorialStep?
    @Published var history = TutorialHistory()
    @Published var recipient: TutorialRecipient?
    @Published var captureSelection: CGRect?
    @Published var editTool: TutorialEditTool?
    @Published var captureConflicts = Set<String>()
    @Published private(set) var captureArmed = false
    @Published private(set) var held: NSEvent.ModifierFlags = []
    @Published private(set) var taps = 0
    @Published private(set) var historyOpen = false
    let shortcuts: PasteShortcuts
    private let defaults: UserDefaults
    private let progressKey = "tutorial.progress"
    private var isFirstRun = false
    private(set) var isFixture = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcuts = PasteShortcuts(defaults: defaults)
    }

    var historyBinding: PasteAction.Binding {
        let choice = shortcuts.choices[.history] ?? 0
        return PasteAction.history.bindings[choice == 0 ? 1 : choice]
    }

    // The first tap opens the panel. Only another tap within the same
    // uninterrupted chord arms the paste, as in PastePanelController.
    func pressHistory() {
        guard step == .clipboard else { return }
        if history.reply != nil { resetHistory() }
        held = historyBinding.eventModifiers
        historyOpen = true
        if taps > 0 {
            let index = history.items.firstIndex { $0.id == history.selection.cursor } ?? 0
            history.select(history.items[(index + 1) % history.items.count].id, multiple: false)
        }
        taps += 1
    }

    func changeModifiers(_ flags: NSEvent.ModifierFlags) {
        guard step == .clipboard || step == .capture || step == .editing else { return }
        let keys = flags.intersection([.command, .shift, .option, .control])
        if taps > 0 {
            if !keys.isSubset(of: held) { taps = 0 }
            if keys.isEmpty {
                if taps >= 2 { history.paste() }
                taps = 0
            }
        }
        held = keys
    }

    func cancelHeldKeys() {
        taps = 0
        held = []
    }

    func resetHistory() {
        cancelHeldKeys()
        historyOpen = false
        history = TutorialHistory()
    }

    func moveHistory(_ offset: Int) {
        cancelHeldKeys()
        historyOpen = true
        history.move(offset)
    }

    func chooseHistory(_ id: UUID, multiple: Bool) {
        cancelHeldKeys()
        historyOpen = true
        history.select(id, multiple: multiple)
    }

    func pasteExample() {
        cancelHeldKeys()
        history.paste()
    }

    func pressCapture(_ digit: String) {
        switch (step, digit) {
        case (.capture, "2"):
            captureSelection = nil
            captureArmed = true
        case (.editing, "8"):
            editTool = .text
        default: break
        }
    }

    func resetCapture() {
        captureArmed = false
        captureSelection = nil
    }

    // Only an interrupted first run should reopen. A permission change may
    // require quitting Waco before the user can continue the walkthrough.
    func start(isFixture: Bool, hasLibrary: Bool, screenPermission: Bool) {
        self.isFixture = isFixture
        guard !isFixture, step == nil else { return }
        let initial: TutorialStep
        if let saved = defaults.string(forKey: progressKey) {
            // Before 1.5.2 the permission prompt preceded every practice.
            // Resume at the first exercise instead of jumping to the summary.
            guard let interrupted = saved == "permission" ? .clipboard : TutorialStep(rawValue: saved) else { return }
            initial = interrupted == .permission && screenPermission ? .shortcuts : interrupted
        } else {
            guard !hasLibrary else {
                defaults.set("done", forKey: progressKey)
                return
            }
            initial = .welcome
        }
        isFirstRun = true
        show(initial)
    }

    func replay() {
        resetExercises()
        show(.welcome)
    }

    // Keep examples when navigating back, but never store them in preferences
    // or add them to the user's clipboard, snippets or capture library.
    private func resetExercises() {
        resetHistory()
        recipient = nil
        resetCapture()
        editTool = nil
    }

    func practiced(_ page: TutorialStep) -> Bool {
        switch page {
        case .clipboard: history.reply != nil
        case .snippet: recipient != nil
        case .capture: captureSelection != nil
        case .editing: editTool != nil
        default: false
        }
    }

    func go(to destination: TutorialStep) {
        guard step != nil else { return }
        show(destination)
    }

    private func show(_ destination: TutorialStep) {
        cancelHeldKeys()
        if isFirstRun { defaults.set(destination.rawValue, forKey: progressKey) }
        step = destination
    }

    func next() {
        guard let step else { return }
        guard step.number < TutorialStep.allCases.count else { dismiss(); return }
        show(TutorialStep.allCases[step.number])
    }

    func back() {
        guard let step, step.number > 1 else { return }
        show(TutorialStep.allCases[step.number - 2])
    }

    func cancelOrDismiss() {
        if step == .capture && captureArmed && captureSelection == nil {
            resetCapture()
        } else if step == .clipboard && historyOpen && history.reply == nil {
            resetHistory()
        } else {
            dismiss()
        }
    }

    func dismiss() {
        if isFirstRun { defaults.set("done", forKey: progressKey) }
        isFirstRun = false
        step = nil
        resetExercises()
    }
}
