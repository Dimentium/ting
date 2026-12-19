@testable import TingRuntime
import AppKit
import XCTest
import TingCore
import BobukCore
@testable import BobukUI
@testable import Ting

/// The toasts of `AppModel` with a `running_panel: toast` micro-app: the ordinary notifications and
/// the run's capsule share one guarded path. A temporary config, an off-screen flow and a recording
/// presenter keep the tests away from the screen and the person's data.
@MainActor
final class MicroAppToastIntegrationTests: XCTestCase {
    /// Records what `AppModel` shows on BobukKit's own stack rules; `expire()` and `click()` stand
    /// in for the timer and the pointer.
    final class RecordingPresenter: ToastPresenting {
        struct Toast: Equatable {
            var message: String
            var kind: ToastKind = .confirmation
            var indicator: ToastIndicator?
            var duration: TimeInterval?
            var clickable: Bool
        }

        private(set) var shown: [Toast] = []
        private var stack = ToastStack()
        private var toasts: [ToastEntry.ID: Toast] = [:]
        private var actions: [ToastEntry.ID: @MainActor () -> Void] = [:]
        private var now: TimeInterval = 0

        var entries: [ToastEntry] { stack.entries }
        var isVisible: Bool { !stack.isEmpty }
        /// The newest toast on screen.
        var current: Toast? { stack.entries.last.flatMap { toasts[$0.id] } }

        @discardableResult
        func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
                  onClick: (@MainActor () -> Void)?) -> ToastStack.Admission {
            now += 1
            let toast = Toast(message: message, kind: kind, indicator: indicator, duration: duration, clickable: onClick != nil)
            shown.append(toast)
            let admission = stack.push(message, kind: kind, duration: duration, at: now)
            if case .added(let entry, _) = admission {
                toasts[entry.id] = toast
                actions[entry.id] = onClick
            }
            return admission
        }

        func hide() {
            stack.removeAll()
            actions = [:]
        }

        /// The user comes back and every timed toast runs out.
        func expire() {
            XCTAssertNotNil(current?.duration, "a persistent toast has no timer")
            now += 1
            stack.noteInput(at: now)
            now += 100
            stack.expire(at: now)
        }

        /// Like `ToastController`: the click hides only the newest toast, then runs its action.
        func click() {
            guard let id = stack.entries.last?.id, let action = actions[id] else { return }
            stack.remove(id: id)
            actions[id] = nil
            action()
        }
    }

    private static let missingLayout = WindowLayoutRules.Problem.notFound("missing").description

    private func makeModel(_ body: String, presenter: ToastPresenting) throws -> (AppModel, MicroAppFlowController) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-micro-toast-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        let folder = MicroAppStore.folderURL(configURL: store.url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ("format: ting.microapp/2\nrunning_panel: toast\ndescription: Demo.\ninput: none\n" + body)
            .write(to: folder.appendingPathComponent("demo.yaml"), atomically: true, encoding: .utf8)
        let approvals = MicroAppApprovalStore(url: dir.appendingPathComponent("approvals.json"))
        let pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        var runner = MicroAppRunner()
        runner.path = { "/usr/bin:/bin" }
        runner.environment = [:]
        let flow = MicroAppFlowController(approvals: approvals,
            values: MicroAppValueStore(url: dir.appendingPathComponent("values.json")),
            runner: runner, pasteboard: pasteboard, presentsWindow: false,
            linkNotice: MicroAppLinkNoticeStore(url: dir.appendingPathComponent("links.json")))
        addTeardownBlock { @MainActor in flow.close() }
        // Fake hotkeys: `start` wires the toasts and the flow and never registers a real hotkey.
        let model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService(register: { _, _ in .active }),
                             toastPresenter: presenter, microAppFlow: flow)
        model.start()
        // The model's hooks hold it weakly: keep it for the whole test.
        addTeardownBlock { @MainActor in withExtendedLifetime(model) {} }
        let entry = try XCTUnwrap(model.microApps.first { $0.file == "demo.yaml" })
        XCTAssertEqual(entry.issues, [])
        try approvals.approve(id: "demo", hash: entry.contentHash)
        return (model, flow)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(5)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out")
    }

    private func isWorking(_ flow: MicroAppFlowController) -> Bool {
        if case .working = flow.session.state { true } else { false }
    }

    private let running = RecordingPresenter.Toast(message: "demo", indicator: .progress, duration: nil, clickable: true)
    private let done = RecordingPresenter.Toast(message: "demo", indicator: .success, duration: 3, clickable: false)
    private var notFound: RecordingPresenter.Toast {
        RecordingPresenter.Toast(message: Self.missingLayout, kind: .warning, indicator: nil, duration: 6, clickable: false)
    }

    func testCapsuleReplacesAToastAndHoldsNotificationsBackUntilItHides() async throws {
        let toasts = RecordingPresenter()
        let (model, flow) = try makeModel("command: sleep 0.3\n", presenter: toasts)
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.current, notFound)

        flow.start(id: "demo")
        try await waitUntil { toasts.current == running }
        XCTAssertEqual(toasts.shown, [notFound, running])
        // A notification while the spinner is on screen is dropped.
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.shown, [notFound, running])

        // Success with no output: the ✓ replaces the spinner in place and lets clicks through.
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(toasts.shown, [notFound, running, done])
        XCTAssertEqual(toasts.current, done)
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.shown, [notFound, running, done])
        toasts.click()
        XCTAssertEqual(toasts.current, done)

        // Once the ✓ is gone, the next notification shows.
        toasts.expire()
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.shown, [notFound, running, done, notFound])
        XCTAssertEqual(toasts.current, notFound)
    }

    func testResultToastShowsAfterTheFlowClearsTheCapsule() async throws {
        let toasts = RecordingPresenter()
        let (_, flow) = try makeModel("steps:\n  - command: sleep 0.1; printf result\noutput:\n  to: [clipboard]\n", presenter: toasts)
        flow.start(id: "demo")
        try await waitUntil { toasts.current == running }
        try await waitUntil { flow.session.state == .closed }
        let copied = RecordingPresenter.Toast(message: MicroAppResultPlan.copiedNote, indicator: nil, duration: 3, clickable: false)
        XCTAssertEqual(toasts.shown, [running, copied])
        XCTAssertEqual(toasts.current, copied)
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "result")
    }

    func testToastModeOpensRunningOnlyOnAClick() async throws {
        let toasts = RecordingPresenter()
        let (model, flow) = try makeModel("command: printf 'one\\n'; sleep 30\noutput:\n  to: [panel]\n", presenter: toasts)
        // The config's Running delay is 0: a panel run would show its Running panel at once.
        XCTAssertEqual(model.config.microApps.runningPanelDelay, 0)
        flow.start(id: "demo")
        try await waitUntil { flow.session.progress?.liveOutput?.contains("one") == true }
        XCTAssertTrue(isWorking(flow))
        XCTAssertFalse(flow.workingCardShown)
        XCTAssertFalse(flow.flowPanel?.isVisible == true)
        XCTAssertEqual(toasts.current, running)

        toasts.click()
        XCTAssertTrue(flow.workingCardShown)
        XCTAssertTrue(isWorking(flow))
        XCTAssertEqual(flow.session.progress?.liveOutput?.contains("one"), true)
        XCTAssertFalse(toasts.isVisible)
        XCTAssertEqual(toasts.shown, [running])
        // With the capsule gone, notifications show again.
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.current, notFound)

        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
        // Closing the run never hides an ordinary toast.
        XCTAssertEqual(toasts.current, notFound)
    }

    /// The production presenter, BobukKit's `ToastController`, placed off every display: the capsule
    /// is a non-key, non-main HUD that takes the click.
    func testToastModeUsesTheNonKeyHUD() async throws {
        var environment = ToastEnvironment.live
        // The stack stands at -30 000 pt, outside every display: ordered in, so the click reaches it.
        environment.screenArea = { CGRect(x: -30_000, y: -30_000, width: 1440, height: 900) }
        let toast = ToastController(palette: .bobukAmber, theme: nil, mark: nil, environment: environment)
        addTeardownBlock { @MainActor in toast.hide() }
        let (_, flow) = try makeModel("command: sleep 30\n", presenter: toast)
        flow.start(id: "demo")
        try await waitUntil { toast.isVisible }
        let panel = try XCTUnwrap(toast.windows.first)
        XCTAssertEqual(panel.kind, .hud)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(flow.workingCardShown)

        let center = CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                                         windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                         clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            panel.sendEvent(event)
        }
        XCTAssertFalse(toast.isVisible)
        XCTAssertTrue(flow.workingCardShown)
        XCTAssertTrue(isWorking(flow))
        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
    }
}
