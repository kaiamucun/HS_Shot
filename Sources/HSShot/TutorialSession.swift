import Combine
import Foundation

enum TutorialStep: String, CaseIterable {
    case welcome, permission, capture, editing, clipboard, shortcuts

    var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
}

@MainActor
final class TutorialSession: ObservableObject {
    @Published private(set) var step: TutorialStep?
    private let defaults: UserDefaults
    private let progressKey = "tutorial.progress"
    private var isFirstRun = false

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // Only an interrupted first run should reopen. A permission change may
    // require quitting HS Shot before the user can continue the walkthrough.
    func start(isFixture: Bool, hasLibrary: Bool, screenPermission: Bool) {
        guard !isFixture, step == nil else { return }
        let initial: TutorialStep
        if let saved = defaults.string(forKey: progressKey) {
            guard let interrupted = TutorialStep(rawValue: saved) else { return }
            initial = interrupted == .permission && screenPermission ? .capture : interrupted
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
        show(.welcome)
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
    }
}
