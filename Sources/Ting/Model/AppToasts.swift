// Every toast of Ting goes through `AppToasts`: the ordinary notifications and the capsule of a
// `running_panel: toast` micro-app run share BobukKit's one `ToastController`.
import BobukCore
import BobukUI
import Foundation

/// Puts a toast on screen: BobukKit's `ToastController` in the app, a recorder in tests.
@MainActor protocol ToastPresenting: AnyObject {
    var isVisible: Bool { get }
    /// The toasts on screen, oldest first.
    var entries: [ToastEntry] { get }
    /// `duration` counts from the user's next input; nil keeps the toast until `hide()` or the next
    /// `show`. The first click on a toast with `onClick` hides it, then runs the action.
    @discardableResult
    func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
              onClick: (@MainActor () -> Void)?) -> ToastStack.Admission
    func hide()
}

extension ToastController: ToastPresenting {}

@MainActor final class AppToasts {
    let presenter: ToastPresenting
    /// A click on the running capsule (the Running panel of the run).
    var onOpenRunning: (() -> Void)?
    /// The toast of the capsule (spinner or ✓) last shown.
    private var capsule: ToastEntry.ID?

    init(presenter: ToastPresenting) {
        self.presenter = presenter
    }

    /// Whether the capsule of a micro-app run, its spinner or its ✓, is on screen.
    var capsuleVisible: Bool {
        guard let capsule else { return false }
        return presenter.entries.contains { $0.id == capsule }
    }

    /// An ordinary notification of the given kind: a confirmation stays 3 s after the user's next
    /// input, a warning or an error 6 s. While the capsule is on screen it is dropped: the capsule
    /// says that a run works and is the way to its Running panel.
    func show(_ message: String, kind: ToastKind) {
        guard !capsuleVisible else { return }
        capsule = nil
        presenter.show(message, kind: kind, indicator: nil, duration: kind.defaultDuration, onClick: nil)
    }

    /// The capsule of a `running_panel: toast` run (`MicroAppFlowController.onStatus`); `nil` hides it.
    func showStatus(_ status: MicroAppStatus?) {
        switch status {
        case .running(let name):
            // Stays until the run ends or the click; the click hides only the capsule.
            capsule = Self.id(presenter.show(name, kind: .confirmation, indicator: .progress, duration: nil, onClick: { [weak self] in
                self?.onOpenRunning?()
            }))
        case .done(let name):
            // The ✓ confirmation replaces the spinner in place, lets clicks through and hides 3 s after the next input.
            capsule = Self.id(presenter.show(name, kind: .confirmation, indicator: .success,
                                             duration: ToastKind.confirmation.defaultDuration, onClick: nil))
        case nil:
            // Only the capsule: never a stack of ordinary toasts without it.
            guard capsuleVisible else { capsule = nil; return }
            capsule = nil
            presenter.hide()
        }
    }

    private static func id(_ admission: ToastStack.Admission) -> ToastEntry.ID? {
        if case .added(let entry, _) = admission { return entry.id }
        return nil
    }
}
