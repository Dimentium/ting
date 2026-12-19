import BobukTestSupport
import AppKit
import XCTest
import TingCore
import TingWidga
@testable import Ting

@MainActor final class WidgetResidentTests: XCTestCase {
    private func startProgram(in temp: TemporaryDirectory, resident: WidgetResident,
                             disabled: Bool = false, finite: Bool = false) throws -> (pid: URL, approvals: URL) {
        let helper = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("ting-widgets")
        let block = try temp.file("widgets/sample.yaml")
        let program = try temp.file("micro/sample.yaml")
        let pidFile = try temp.file("stream.pid")
        let approvals = try temp.file("approvals.json")
        try """
        format: ting.widga.block/1
        id: sample
        description: Test
        source:
          micro: sample
          \(finite ? "interval: 1s" : "mode: stream")
        view:
          text: "{value}"
        """.write(to: block, atomically: true, encoding: .utf8)
        try """
        format: ting.widga.layer/1
        widgets:
          - id: main
            relativeTo: screen:top
            anchor: top
            content: [sample]
        """.write(to: temp.file("widgets/layout.yaml"), atomically: true, encoding: .utf8)
        let code = """
        format: ting.microapp/2
        id: sample
        description: Test
        input: none
        command: |
          \(finite ? "trap '' TERM" : "")
          echo $PPID > '\(pidFile.path).parent'
          echo $$ > '\(pidFile.path)'
          exec /bin/sleep 10
        """
        try code.write(to: program, atomically: true, encoding: .utf8)
        var grants = MicroAppApprovals()
        grants.approve(id: "sample", hash: MicroAppApprovals.hash(Data(code.utf8)))
        try grants.encoded().write(to: approvals)
        try resident.start(helper: helper, widgets: block.deletingLastPathComponent(),
                           micro: program.deletingLastPathComponent(), maxTimeout: 30,
                           disabled: disabled ? ["main"] : [], hidden: ["main"], approvals: approvals)
        return (pidFile, approvals)
    }

    func testFiniteProgramsStopOnDisableAndResidentExit() async throws {
        for disable in [true, false] {
            let temp = try TemporaryDirectory()
            defer { temp.remove() }
            let resident = WidgetResident()
            defer { resident.stop() }
            let files = try startProgram(in: temp, resident: resident, finite: true)
            for _ in 0..<150 where !FileManager.default.fileExists(atPath: files.pid.path) {
                try await Task.sleep(for: .milliseconds(20))
            }
            let pid = try XCTUnwrap(pid_t(String(contentsOf: files.pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            if disable { XCTAssertTrue(resident.send(.disabled(ids: ["main"]))) }
            else { resident.stop() }
            for _ in 0..<180 where kill(pid, 0) == 0 || (!disable && resident.lastTerminationStatus == nil) {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(kill(pid, 0), -1)
            XCTAssertEqual(resident.isRunning, disable)
            if !disable { XCTAssertEqual(resident.lastTerminationStatus, 0) }
        }
    }

    func testEnableChecksForRevocationAfterLaunch() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let resident = WidgetResident()
        defer { resident.stop() }
        var states: [String: WidgetRuntimeState]?
        resident.onStatus = { states = $0 }
        let files = try startProgram(in: temp, resident: resident, disabled: true)
        for _ in 0..<100 where states == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(states, [:])
        try MicroAppApprovals().encoded().write(to: files.approvals, options: .atomic)
        XCTAssertTrue(resident.send(.disabled(ids: [])))
        for _ in 0..<100 where states?["sample"] != .needsApproval {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(states?["sample"], .needsApproval)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.pid.path))
    }

    func testRefreshApprovalsStopsStreamWithoutReloadingFiles() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let resident = WidgetResident()
        defer { resident.stop() }
        var state: WidgetRuntimeState?
        resident.onStatus = { state = $0["sample"] }
        let files = try startProgram(in: temp, resident: resident)
        for _ in 0..<150 where !FileManager.default.fileExists(atPath: files.pid.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = try XCTUnwrap(pid_t(String(contentsOf: files.pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        // A catalog reload would fail on this file. Only grants should be read.
        try Data("invalid".utf8).write(to: temp.url.appendingPathComponent("widgets/layout.yaml"))
        try MicroAppApprovals().encoded().write(to: files.approvals, options: .atomic)
        resident.send(.refreshApprovals)
        for _ in 0..<150 where state != .needsApproval || kill(pid, 0) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(state, .needsApproval)
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertTrue(resident.isRunning)
    }

    func testCrashStopsStreamBeforeRecovery() async throws {
        try await checkCrashCleanup(finite: false)
    }

    func testCrashStopsFiniteProgramBeforeRecovery() async throws {
        try await checkCrashCleanup(finite: true)
    }

    private func checkCrashCleanup(finite: Bool) async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let resident = WidgetResident()
        defer { resident.stop() }
        let exited = expectation(description: "resident exited")
        resident.onExit = { _ in exited.fulfill() }
        let file = try startProgram(in: temp, resident: resident, finite: finite).pid
        func readPID(_ url: URL) -> pid_t? {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for _ in 0..<200 where readPID(file) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let pid = try XCTUnwrap(readPID(file))
        let parent = try XCTUnwrap(readPID(file.appendingPathExtension("parent")))
        guard parent > 1, parent != getsid(0), parent != pid, getsid(parent) == parent else {
            return XCTFail("Missing isolated resident session")
        }
        XCTAssertEqual(kill(parent, SIGKILL), 0)
        await fulfillment(of: [exited], timeout: 3)
        resident.onExit = nil
        // Restart immediately to exercise a tighter window than the normal recovery delay.
        _ = try startProgram(in: temp, resident: resident, finite: finite)
        for _ in 0..<200 where readPID(file) == nil || readPID(file) == pid {
            try await Task.sleep(for: .milliseconds(20))
        }
        let replacement = try XCTUnwrap(readPID(file))
        XCTAssertNotEqual(replacement, pid)
        XCTAssertEqual(kill(replacement, 0), 0)
        XCTAssertEqual(kill(pid, 0), -1, "Previous job survived until its replacement started")
        resident.stop()
        for _ in 0..<150 where resident.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(resident.isRunning)
    }

    func testEnablingWidgaCreatesFolderWithSettingsAlreadyOpen() async throws {
        _ = NSApplication.shared
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: try temp.file("config.json")))
        defer { model.widgaStore.stopWatching() }
        let folder = model.widgaStore.folderURL
        model.showWidgetCatalog(true)
        await model.widgaStore.pendingReload?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        model.update { $0.widga.enabled = true }
        await model.widgaStore.pendingReload?.value
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let catalog = try XCTUnwrap(model.widgaCatalog)
        XCTAssertTrue(catalog.issues.isEmpty)
    }

    func testWidgaSettingStartsResidentAndSendsPerWidgetSwitches() async throws {
        _ = NSApplication.shared
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let config = try temp.file("config.json")
        let widgetsFolder = WidgaStore.folderURL(configURL: config)
        try FileManager.default.createDirectory(at: widgetsFolder, withIntermediateDirectories: true)
        try """
        format: ting.widga.block/1
        id: clock
        description: Local time
        source:
          system: clock
        view:
          text: "{time}"
        """.write(to: widgetsFolder.appendingPathComponent("clock.yaml"), atomically: true, encoding: .utf8)
        try "format: ting.widga.block/9\n".write(to: widgetsFolder.appendingPathComponent("broken.yaml"), atomically: true, encoding: .utf8)
        try """
        format: ting.widga.layer/1
        widgets:
          - id: clock
            relativeTo: screen:top
            anchor: top
            content: [clock]
          - id: copy
            relativeTo: screen:bottom
            anchor: bottom
            content: [clock]
        """.write(to: widgetsFolder.appendingPathComponent("layout.yaml"), atomically: true, encoding: .utf8)

        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config))
        model.showWidgetCatalog(true)
        await model.widgaStore.pendingReload?.value
        XCTAssertFalse(model.config.widga.enabled)
        XCTAssertEqual(model.widgaCatalog?.layout?.widgets.map(\.id), ["clock", "copy"])
        model.showWidgetCatalog(false)
        XCTAssertNil(model.widgaCatalog)
        model.update { $0.widga.enabled = true }
        XCTAssertTrue(model.config.widga.enabled)
        let helper = try temp.executable("widget-helper", script: """
        printf '%s\\n' "$@" > "$0.args"
        echo 'invalid'
        echo '{"badgeRequest":"00000000-0000-0000-0000-000000000001"}'
        echo '{"clock":"visible"}'
        /bin/cat <&0 >> "$0.control" &
        exec /bin/sleep 15
        """)
        let controller = WidgaController(model: model, helper: helper)
        await model.widgaStore.pendingReload?.value
        XCTAssertEqual(model.widgaCatalog?.folder.standardizedFileURL, widgetsFolder.standardizedFileURL)
        XCTAssertEqual(model.widgaCatalog?.issues.count, 1)
        XCTAssertTrue(model.widgaCatalog?.entries.first(where: { $0.id == "clock" })?.isPlaced == true)
        defer { controller.shutdown() }
        let args = helper.appendingPathExtension("args")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: args.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(controller.resident.isRunning, "helper exited with \(String(describing: controller.resident.lastTerminationStatus))")
        for _ in 0..<100 where model.widgaStates["clock"] != .visible {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.widgaStates["clock"], .visible)
        let initial = try String(contentsOf: args, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertEqual(Array(initial.prefix(8)),
                       ["resident", String(ProcessInfo.processInfo.processIdentifier), widgetsFolder.path,
                        model.microStore.folderURL.path, String(model.config.microApps.maxTimeout), "",
                        MicroAppApprovalStore.defaultURL().path, ""])

        model.retryWidget("clock")
        model.setWidgetEnabled(false, id: "clock")
        model.setWidgetFailureSuppressed(true, id: "clock")
        let control = helper.appendingPathExtension("control")
        var controlArrived = false
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: control.path),
               try String(contentsOf: control, encoding: .utf8).contains("suppressedFailures") {
                controlArrived = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(controlArrived)
        let sent = try String(contentsOf: control, encoding: .utf8)
        XCTAssertTrue(sent.contains("\"retry\""))
        XCTAssertTrue(sent.contains("00000000-0000-0000-0000-000000000001"))
        XCTAssertTrue(sent.contains("\"values\":{}"))

        model.setWidgaEditing(true)
        var editingArrived = false
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: control.path) {
                let contents = try String(contentsOf: control, encoding: .utf8)
                editingArrived = contents.split(separator: "\n").contains { line in
                    (try? JSONDecoder().decode(WidgetCommand.self, from: Data(line.utf8))) == .editing(enabled: true)
                }
                if editingArrived { break }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(editingArrived)

        model.update { $0.widga.enabled = false }
        for _ in 0..<100 where controller.resident.isRunning {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(controller.resident.isRunning)
    }

    func testSelectaVisibilityLivesInTingAndSurvivesResidentRestart() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let config = try temp.file("config.json")
        let folder = WidgaStore.folderURL(configURL: config)
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/widgets/examples/minimal")
        try FileManager.default.copyItem(at: example, to: folder)
        let original = Data(#"{"widga":{"enabled":true},"items":[{"key":"s","widget":"status"},{"key":"w","widget":"widga"}]}"#.utf8)
        try original.write(to: config)
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config))
        model.start()
        await model.widgaStore.pendingReload?.value
        let run = try XCTUnwrap(model.leader.onRun)
        let local = try XCTUnwrap(model.config.items.first)
        let global = try XCTUnwrap(model.config.items.last)
        run(local)
        run(global)
        XCTAssertEqual(model.hiddenWidgetIDs, ["status", "widga"])
        let helper = try temp.executable("toggle", script: """
        echo "$9" > "$0.initial"
        exec /bin/cat > "$0.commands"
        """)
        let controller = WidgaController(model: model, helper: helper)
        defer { controller.shutdown() }
        let initial = helper.appendingPathExtension("initial")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: initial.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try String(contentsOf: initial, encoding: .utf8), "status,widga\n")
        run(global)
        XCTAssertEqual(model.hiddenWidgetIDs, ["status"])
        let commands = helper.appendingPathExtension("commands")
        var hidden: Set<String>?
        for _ in 0..<100 {
            let lines = (try? String(contentsOf: commands, encoding: .utf8)) ?? ""
            for line in lines.components(separatedBy: "\n").dropLast() {
                let message = try JSONDecoder().decode(WidgetCommand.self, from: Data(line.utf8))
                if case .hidden(let ids) = message { hidden = ids }
            }
            if hidden != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(hidden, ["status"])
        run(local)
        XCTAssertTrue(model.hiddenWidgetIDs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: config), original)
        XCTAssertTrue(controller.resident.isRunning)
    }

    func testInvalidLayoutStopsAndRepairRestartsResident() async throws {
        _ = NSApplication.shared
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let config = try temp.file("config.json")
        let folder = WidgaStore.folderURL(configURL: config)
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/widgets/examples/minimal")
        try FileManager.default.copyItem(at: example, to: folder)
        let layout = folder.appendingPathComponent("layout.yaml")
        let original = try String(contentsOf: layout, encoding: .utf8)
        let helper = try temp.executable("watch", script: "exec /bin/cat >/dev/null")
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config))
        model.update { $0.widga.enabled = true }
        let controller = WidgaController(model: model, helper: helper)
        defer { controller.shutdown() }
        func wait(_ running: Bool) async throws {
            for _ in 0..<150 {
                if controller.resident.isRunning == running { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Unexpected resident state")
        }
        try await wait(true)
        model.setWidgetEnabled(false, id: "status")
        try await wait(false)
        model.setWidgetEnabled(true, id: "status")
        try await wait(true)
        try original.replacingOccurrences(of: "anchor: top", with: "anchor: topLefts")
            .write(to: layout, atomically: true, encoding: .utf8)
        try await wait(false)
        let entry = try XCTUnwrap(model.widgaCatalog?.entries.first)
        XCTAssertEqual(WidgaRow(entry, model: model).status, .layoutError)
        try original.write(to: layout, atomically: true, encoding: .utf8)
        try await wait(true)
        XCTAssertNil(model.widgaCatalog?.layoutIssue)
    }

    func testCrashRecoveryThenReloadWithoutAnotherLaunch() async throws {
        _ = NSApplication.shared
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let config = try temp.file("config.json")
        let folder = WidgaStore.folderURL(configURL: config)
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/widgets/examples/minimal")
        try FileManager.default.copyItem(at: example, to: folder)
        let helper = try temp.executable("recover", script: """
        echo start >> "$0.starts"
        if [ ! -f "$0.once" ]; then touch "$0.once"; exit 7; fi
        exec /bin/cat > "$0.commands"
        """)
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config))
        model.update { $0.widga.enabled = true }
        let controller = WidgaController(model: model, helper: helper)
        defer { controller.shutdown() }
        let log = helper.appendingPathExtension("commands")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: log.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(controller.resident.isRunning)
        model.reloadWidgaCatalog()
        for _ in 0..<100 {
            if (try? String(contentsOf: log, encoding: .utf8))?.contains("reload") == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).contains("\"retryBuilds\":true"))
        XCTAssertEqual(try String(contentsOf: helper.appendingPathExtension("starts"), encoding: .utf8), "start\nstart\n")
    }

    func testStalledControlWriterAndIgnoredTerminationAreBounded() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let helper = try temp.executable("stalled", script: """
        trap '' TERM
        touch "$0.ready"
        exec /bin/sleep 15
        """)
        let resident = WidgetResident()
        defer { resident.stop() }
        for stop in [false, true] {
            let ready = URL(fileURLWithPath: helper.path + ".ready")
            try resident.start(helper: helper, widgets: temp.url, micro: temp.url, maxTimeout: 250)
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: ready.path) {
                try await Task.sleep(for: .milliseconds(20))
            }
            try FileManager.default.removeItem(at: ready)
            if stop {
                resident.stop()
            } else {
                for _ in 0..<8 { XCTAssertTrue(resident.send(.hidden(ids: [String(repeating: "x", count: 60_000)]))) }
            }
            for _ in 0..<200 where resident.lastTerminationStatus == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(resident.lastTerminationStatus, SIGKILL)
        }
    }

    func testBrokenControlChannelDoesNotKillTing() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let helper = try temp.executable("closed", script: """
        exec 0<&-
        touch "$0.ready"
        exec /bin/sleep 15
        """)
        let resident = WidgetResident()
        defer { resident.stop() }
        try resident.start(helper: helper, widgets: temp.url, micro: temp.url, maxTimeout: 250)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: helper.path + ".ready") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(resident.isRunning)
        resident.send(.reload(maxTimeout: 300))
        for _ in 0..<100 where resident.isRunning {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(resident.isRunning)
    }

    func testStatusArrivesWhileDockReadIsPending() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let helper = try temp.executable("slow-dock", script: """
        echo '{"badgeRequest":"00000000-0000-0000-0000-000000000003"}'
        echo '{"clock":"visible"}'
        IFS= read -r line
        """)
        let (gate, release) = AsyncStream<Void>.makeStream()
        let started = expectation(description: "Dock read started")
        let status = expectation(description: "clock state received")
        let resident = WidgetResident { _ in
            started.fulfill()
            for await _ in gate { break }
            return [:]
        }
        defer { release.finish(); resident.stop() }
        resident.badgeIDs = { ["org.mail"] }
        resident.onStatus = { states in
            if states["clock"] == .visible { status.fulfill() }
        }
        try resident.start(helper: helper, widgets: temp.url, micro: temp.url, maxTimeout: 300)
        await fulfillment(of: [started, status], timeout: 2)
    }

    func testOnlyRequestedCatalogBadgesReachTheResident() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let helper = try temp.executable("badge-reader", script: """
        echo '{"badgeRequest":"00000000-0000-0000-0000-000000000002","bundleID":"org.other"}'
        IFS= read -r line
        printf '%s\\n' "$line" > "$0.result"
        """)
        let resident = WidgetResident { ids in
            guard ids == ["org.mail"] else { return [:] }
            return ["org.mail": Data("12".utf8), "org.other": Data("unexpected".utf8)]
        }
        resident.badgeIDs = { ["org.mail"] }
        try resident.start(helper: helper, widgets: temp.url, micro: temp.url, maxTimeout: 300)
        defer { resident.stop() }
        for _ in 0..<100 where resident.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        let data = try Data(contentsOf: helper.appendingPathExtension("result"))
        guard case .badges(let response) = try JSONDecoder().decode(WidgetCommand.self, from: data) else {
            return XCTFail("Expected a Dock badge response")
        }
        XCTAssertEqual(response.values, ["org.mail": Data("12".utf8)])
        XCTAssertNil(response.failure)
    }

    func testSingleChildAndStop() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let marker = try temp.file("started")
        let helper = try temp.executable("fake-widgets", script: """
        echo "$1 $5" >> "$3/started"
        exec /bin/sleep 10
        """)
        let resident = WidgetResident()
        defer { resident.stop() }
        XCTAssertFalse(resident.isRunning)
        for _ in 0..<2 {
            try resident.start(helper: helper, widgets: temp.url, micro: temp.url, maxTimeout: 250)
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(resident.isRunning)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "resident 250\n")
        XCTAssertFalse(resident.send(.disabled(ids: [String(repeating: "a", count: 65536)])))
        resident.stop()
        for _ in 0..<100 where resident.isRunning {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(resident.isRunning)
    }
}
