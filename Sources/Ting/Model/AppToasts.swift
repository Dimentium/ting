// Every toast of Ting goes through `AppToasts`: the ordinary notifications and the capsule of a
// `running_panel: toast` micro-app run share BobukKit's one `ToastController`.
import BobukUI
import Foundation

/// Puts a toast on screen: BobukKit's `ToastController` in the app, a recorder in tests.
@MainActor protocol ToastPresenting: AnyObject {
    var isVisible: Bool { get }
    /// The first click on a toast with `onClick` hides it, then runs the action.
    func show(_ message: String, indicator: ToastIndicator?, duration: TimeInterval?, onClick: (@MainActor () -> Void)?)
    func hide()
}

extension ToastController: ToastPresenting {}

@MainActor final class AppToasts {
    let presenter: ToastPresenting
    /// A click on the running capsule (the Running panel of the run).
    var onOpenRunning: (() -> Void)?
    /// The last thing shown was the capsule (spinner or ✓), not an ordinary toast.
    private var capsuleShown = false

    init(presenter: ToastPresenting) {
        self.presenter = presenter
    }

    /// Whether the capsule of a micro-app run, its spinner or its ✓, is on screen.
    var capsuleVisible: Bool { capsuleShown && presenter.isVisible }

    /// An ordinary notification. While the capsule is on screen it is dropped: the capsule says
    /// that a run works and is the way to its Running panel.
    func show(_ message: String) {
        guard !capsuleVisible else { return }
        capsuleShown = false
        presenter.show(message, indicator: nil, duration: ToastMetrics.defaultDuration, onClick: nil)
    }

    /// The capsule of a `running_panel: toast` run (`MicroAppFlowController.onStatus`); `nil` hides it.
    func showStatus(_ status: MicroAppStatus?) {
        switch status {
        case .running(let name):
            // Replaces an ordinary toast on screen; stays until the run ends or the click.
            capsuleShown = true
            presenter.show(name, indicator: .progress, duration: nil, onClick: { [weak self] in
                // The click has hidden the capsule already.
                self?.capsuleShown = false
                self?.onOpenRunning?()
            })
        case .done(let name):
            // The ✓ replaces the spinner in place, lets clicks through and hides after three seconds.
            capsuleShown = true
            presenter.show(name, indicator: .success, duration: ToastMetrics.defaultDuration, onClick: nil)
        case nil:
            // Never hides an ordinary toast: only the capsule.
            guard capsuleShown else { return }
            capsuleShown = false
            presenter.hide()
        }
    }
}
