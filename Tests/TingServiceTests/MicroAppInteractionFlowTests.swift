@testable import TingRuntime
import AppKit
import XCTest
import TingCore
@testable import Ting

@MainActor
final class MicroAppInteractionFlowTests: XCTestCase {
    private func flow(_ steps: String, runningPanelDelay: Duration = .zero, header: String = "",
                      output: String = "\noutput:\n  to: [panel, clipboard]\n",
                      configure: (MicroAppFlowController) -> Void = { _ in }) throws -> MicroAppFlowController {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-interaction-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let catalog = MicroAppCatalog.load([("dialog.yaml", "format: ting.microapp/2\n" + header + "description: Dialog.\ninput: none\nsteps:\n" + steps + output)])
        let entry = try XCTUnwrap(catalog.entries.first)
        XCTAssertEqual(entry.issues, [])
        let approvals = MicroAppApprovalStore(url: directory.appendingPathComponent("approvals.json"))
        try approvals.approve(id: "dialog", hash: entry.contentHash)
        let pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.setString("unchanged", forType: .string)
        var runner = MicroAppRunner()
        runner.path = { "/usr/bin:/bin" }
        runner.environment = [:]
        let flow = MicroAppFlowController(approvals: approvals,
            values: MicroAppValueStore(url: directory.appendingPathComponent("values.json")),
            runner: runner, pasteboard: pasteboard, presentsWindow: false)
        addTeardownBlock { @MainActor in flow.close() }
        flow.runningPanelDelay = runningPanelDelay
        flow.setCatalog(catalog)
        configure(flow)
        flow.start(id: "dialog")
        return flow
    }

    private func waitForQuestion(_ flow: MicroAppFlowController) async throws -> MicroAppInteractionModel {
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if case .interaction = flow.session.state, let model = flow.session.interaction { return model }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw XCTUnwrapFailure()
    }

    private struct XCTUnwrapFailure: Error {}

    func testAskThenChooseThenResultWithoutShowingAWindow() async throws {
        let flow = try flow("""
          - ask: Topic
            id: topic
          - text: |
              One
              Two
          - choose: Pick ${steps.topic}
          - text: ${steps.topic}|${input}
        """)
        let ask = try await waitForQuestion(flow)
        flow.handle(.enter)
        XCTAssertNotNil(ask.error)
        XCTAssertNotNil(flow.session.interaction)
        ask.text = "hello"
        flow.handle(.enter)
        let choose = try await waitForQuestion(flow)
        XCTAssertEqual(choose.request.prompt, "Pick hello")
        XCTAssertTrue(flow.flowPanel?.choosing == true)
        flow.handle(.down)
        flow.handle(.enter)
        let end = Date().addingTimeInterval(3)
        while case .working = flow.session.state, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        XCTAssertEqual(content.text, "hello|Two")
        XCTAssertNil(flow.session.interaction)
        XCTAssertFalse(try XCTUnwrap(flow.flowPanel).isVisible)
    }

    func testQuickStepsGoStraightToTheQuestionWithoutTheWorkingCard() async throws {
        let flow = try flow("  - text: |\n      One\n      Two\n  - choose: Pick\n  - text: done\n", runningPanelDelay: .milliseconds(100))
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertFalse(flow.workingCardShown)
        _ = try await waitForQuestion(flow)
        try await Task.sleep(for: flow.runningPanelDelay + .milliseconds(100))
        XCTAssertFalse(flow.workingCardShown)
        guard case .interaction = flow.session.state else { return XCTFail("the question is gone") }
        flow.handle(.enter)
        XCTAssertFalse(flow.workingCardShown)
    }

    func testZeroDelayShowsTheWorkingCardAtOnce() async throws {
        let flow = try flow("  - command: sleep 1\n")
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertTrue(flow.workingCardShown)
    }

    func testSlowStepShowsTheWorkingCardAfterTheGraceTime() async throws {
        let flow = try flow("  - command: sleep 1\n", runningPanelDelay: .milliseconds(100))
        XCTAssertFalse(flow.workingCardShown)
        try await Task.sleep(for: flow.runningPanelDelay + .milliseconds(200))
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertTrue(flow.workingCardShown)
        flow.close()
        XCTAssertFalse(flow.workingCardShown)
    }

    private let copyList = #"  - text: '[{"title": "Docs", "value": "open", "copy": "https://example.com"}, {"title": "Plain", "value": "plain"}]'"#

    func testRunningToastShowsAToastAndNoWorkingCard() async throws {
        var statuses: [MicroAppStatus?] = []
        let flow = try flow("  - command: sleep 0.2\n", header: "running_panel: toast\n", output: "\n") {
            $0.onStatus = { statuses.append($0) }
        }
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertFalse(flow.workingCardShown)
        XCTAssertEqual(statuses, [.running("dialog")])
        let end = Date().addingTimeInterval(3)
        while case .working = flow.session.state, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        guard case .closed = flow.session.state else { return XCTFail("not closed") }
        XCTAssertEqual(statuses, [.running("dialog"), .done("dialog")])
    }

    func testClickOnTheRunningToastShowsTheWorkingCard() async throws {
        var statuses: [MicroAppStatus?] = []
        let flow = try flow("  - command: sleep 0.2\n", header: "running_panel: toast\n", output: "\n") {
            $0.onStatus = { statuses.append($0) }
        }
        XCTAssertTrue(flow.statusShown)
        flow.openStatus()
        XCTAssertTrue(flow.workingCardShown)
        XCTAssertFalse(flow.statusShown)
        XCTAssertEqual(statuses, [.running("dialog"), nil])
        flow.handle(.escape)
        guard case .closed = flow.session.state else { return XCTFail("not closed") }
    }

    /// A `running_panel: toast` flow that logs its capsule and toasts in order.
    private func toastFlow(_ steps: String, output: String = "\n") throws -> (MicroAppFlowController, () -> [String]) {
        var events: [String] = []
        let flow = try flow(steps, runningPanelDelay: .seconds(60), header: "running_panel: toast\n", output: output) {
            $0.onStatus = { status in
                switch status {
                case .running(let name): events.append("running \(name)")
                case .done(let name): events.append("done \(name)")
                case nil: events.append("hide")
                }
            }
            $0.onToast = { events.append("toast \($0)") }
        }
        return (flow, { events })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(5)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out")
    }

    private func isWorking(_ flow: MicroAppFlowController) -> Bool {
        if case .working = flow.session.state { true } else { false }
    }

    func testClickOnTheRunningToastShowsTheLiveOutputAndEscStopsTheRun() async throws {
        let (flow, events) = try toastFlow("  - command: printf 'one\\n'; sleep 30\n", output: "\noutput:\n  to: [panel]\n")
        // The output arrives while only the capsule is on screen.
        try await waitUntil { flow.session.progress?.liveOutput?.contains("one") == true }
        XCTAssertTrue(flow.statusShown)
        XCTAssertFalse(flow.workingCardShown)
        XCTAssertFalse(flow.flowPanel?.isVisible == true)
        flow.openStatus()
        XCTAssertTrue(flow.workingCardShown)
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertEqual(flow.session.progress?.liveOutput?.contains("one"), true)
        XCTAssertEqual(events(), ["running dialog", "hide"])
        // A second click (a stale capsule) does nothing.
        flow.openStatus()
        XCTAssertEqual(events(), ["running dialog", "hide"])
        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertEqual(events(), ["running dialog", "hide"])
    }

    func testRunningToastGivesWayToAQuestionAndComesBackAfterTheAnswer() async throws {
        let (flow, events) = try toastFlow("  - command: sleep 0.1\n  - ask: Topic\n  - command: sleep 0.2\n")
        XCTAssertEqual(events(), ["running dialog"])
        let ask = try await waitForQuestion(flow)
        XCTAssertEqual(events(), ["running dialog", "hide"])
        XCTAssertFalse(flow.statusShown)
        ask.text = "hello"
        flow.handle(.enter)
        // The answer brings the capsule back, not the Running panel.
        XCTAssertEqual(events(), ["running dialog", "hide", "running dialog"])
        XCTAssertFalse(flow.workingCardShown)
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(events(), ["running dialog", "hide", "running dialog", "done dialog"])
    }

    func testRunningToastGivesWayToTheErrorPanel() async throws {
        let (flow, events) = try toastFlow("  - command: echo broken >&2; exit 3\n")
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no error panel") }
        XCTAssertTrue(content.isError)
        XCTAssertEqual(events(), ["running dialog", "hide"])
        XCTAssertFalse(flow.statusShown)
    }

    func testRunningToastGivesWayToTheResultPanel() async throws {
        let (flow, events) = try toastFlow("  - text: result\n", output: "\noutput:\n  to: [panel]\n")
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result panel") }
        XCTAssertEqual(content.text, "result")
        XCTAssertEqual(events(), ["running dialog", "hide"])
    }

    func testRunningToastIsHiddenBeforeTheResultToast() async throws {
        let (flow, events) = try toastFlow("  - text: result\n", output: "\noutput:\n  to: [clipboard]\n")
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(events(), ["running dialog", "hide", "toast Copied"])
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "result")
    }

    func testCopyChoiceCopiesTheOptionTextAndStopsTheRun() async throws {
        let flow = try flow(copyList + "\n  - choose: Pick\n  - text: should not run\n")
        var toasts: [String] = []
        flow.onToast = { toasts.append($0) }
        _ = try await waitForQuestion(flow)
        flow.handle(.commandEnter)
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "https://example.com")
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertNil(flow.session.interaction)
        XCTAssertEqual(toasts, ["Copied"])
    }

    func testCommandReturnContinuesWhenTheOptionHasNoCopyText() async throws {
        let flow = try flow(copyList + "\n  - choose: Pick\n")
        _ = try await waitForQuestion(flow)
        flow.handle(.down)
        flow.handle(.commandEnter)
        let end = Date().addingTimeInterval(3)
        while case .working = flow.session.state, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        XCTAssertEqual(content.text, "plain")
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "plain")
    }

    func testEscapeCancelsAndDoesNotLeakAnOldAnswerIntoNewRun() async throws {
        let flow = try flow("  - ask: Answer\n  - text: should not run\n")
        _ = try await waitForQuestion(flow)
        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertNil(flow.session.interaction)
        flow.start(id: "dialog")
        let next = try await waitForQuestion(flow)
        XCTAssertEqual(next.text, "")
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(flow.session.interaction === next)
        flow.close()
    }

    func testMultilineDefaultsAndChoiceFiltering() async throws {
        let flow = try flow("  - ask: Notes\n    multiline: true\n    default: Initial\n    required: false\n")
        let model = try await waitForQuestion(flow)
        XCTAssertEqual(model.text, "Initial")
        XCTAssertTrue(flow.flowPanel?.multilineInput == true)
        model.text = "line one\nline two"
        flow.handle(.commandEnter)
        let choices = MicroAppInteractionModel(.choose(prompt: "Pick", choices: [
            .init(id: 0, title: "Report", subtitle: "PDF", value: "path"),
            .init(id: 1, title: "Question", value: "q")]))
        XCTAssertEqual(choices.filteredChoices.map(\.value), ["path", "q"])
        choices.query = "pdf"
        XCTAssertEqual(choices.filteredChoices.map(\.value), ["path"])
        choices.query = "missing"
        XCTAssertNil(choices.selectedID)
        XCTAssertNil(choices.answer())
        choices.query = ""
        XCTAssertEqual(choices.filteredChoices.map(\.value), ["path", "q"])
        choices.move(1)
        XCTAssertEqual(choices.answer(), "q")
    }
}
