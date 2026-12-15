import Combine
import Foundation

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
    @Published var recipient: String?
    @Published var captureSelection: CGRect?
    @Published var editTool: TutorialEditTool?
    private let defaults: UserDefaults
    private let progressKey = "tutorial.progress"
    private var isFirstRun = false

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // Only an interrupted first run should reopen. A permission change may
    // require quitting Waco before the user can continue the walkthrough.
    func start(isFixture: Bool, hasLibrary: Bool, screenPermission: Bool) {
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
        history = TutorialHistory()
        recipient = nil
        captureSelection = nil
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

    func dismiss() {
        if isFirstRun { defaults.set("done", forKey: progressKey) }
        isFirstRun = false
        step = nil
        resetExercises()
    }
}
