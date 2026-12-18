import Darwin
import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetStreamProcessTests {
    @Test func boundedRecordsRecoverAfterInvalidData() throws {
        var records = WidgetRecords()
        var values: [String] = []
        func receive(_ event: WidgetStreamProcess.Event) {
            values.append((try? String(decoding: event.get(), as: UTF8.self)) ?? "invalid")
        }
        records.feed(Data([0xc3]), emit: receive)
        records.feed(Data([0xa9, 13, 10, 0xff, 10]), emit: receive)
        records.feed(Data(repeating: 65, count: WidgetRecords.limit + 1), emit: receive)
        records.feed(Data("overflow\nok\npartial".utf8), emit: receive)
        #expect(values == ["é", "invalid", "invalid", "ok"])
    }

    @Test func pythonInterpreterIsImplicitButExtraToolsAreRejected() throws {
        let yaml = """
        format: ting.microapp/2
        id: sample
        description: Example
        input: none
        steps:
          - python: print(1)
        """
        let source = WidgetDefinition.Source(micro: "sample", interval: nil, decode: .text, isStream: true)
        var app = try MicroAppChecker.check(yaml, fileName: "sample.yaml").get()
        try source.validate(app)
        app.tools.append("other")
        #expect(throws: WidgetError.self) { try source.validate(app) }
    }

    @Test func systemPythonRequiresCommandLineToolsBeforeLaunch() async throws {
        do {
            _ = try await WidgetStreamProcess.python(path: "/usr/bin", installed: { false })
            Issue.record("Expected a dependency error")
        } catch let error as WidgetError {
            #expect(error.category == .missingCommandLineTools)
        }
    }

    @Test func producerExitDrainsLastRecordWithoutWaitingForDescendant() async throws {
        let app = try MicroAppChecker.check("""
        format: ting.microapp/2
        id: sample
        description: Test
        input: none
        steps:
          - command: '/bin/sleep 5 & echo final; exit 0'
        """, fileName: "sample.yaml").get()
        let child = WidgetStreamProcess(app)
        defer { child.shutdown() }
        let start = ContinuousClock.now
        var lines: [Data] = []
        for await event in child.events { lines.append(try event.get()) }
        #expect(lines == [Data("final".utf8)])
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @MainActor @Test func failedBuildWaitsForExplicitReloadOrSourceChange() async throws {
        var app = try MicroAppChecker.check("""
        format: ting.microapp/2
        id: sample
        description: Test
        input: none
        steps:
          - swift: print(1)
        """, fileName: "sample.yaml").get()
        app.timeLimit = 0 // Fail deterministically before invoking swiftc.
        let widget = try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: sample
        description: Test
        source:
          micro: sample
          mode: stream
        view:
          text: "{value}"
        """)
        let live = try WidgetMicroSource(source: widget.source, app: app)
        let entry = WidgetSession.Entry(widget: widget, live: live, approvalHash: "first")
        var failures = 0
        let streams = WidgetStreams { _, result in
            if case .failure(let issue as WidgetError) = result, issue.category == .swiftBuildFailed { failures += 1 }
        }
        defer { streams.shutdown() }
        func waitForFailure(_ count: Int) async throws {
            for _ in 0..<100 where failures < count { try await Task.sleep(for: .milliseconds(5)) }
            #expect(failures == count)
        }
        streams.reconcile([entry])
        try await waitForFailure(1)
        streams.reconcile([entry])
        try await Task.sleep(for: .milliseconds(50))
        #expect(failures == 1)
        streams.clearBuildFailures()
        streams.reconcile([entry])
        try await waitForFailure(2)
        streams.reconcile([.init(widget: widget, live: live, approvalHash: "changed")])
        try await waitForFailure(3)
    }

    @Test func modeIsExclusive() throws {
        let yaml = """
        format: ting.widga.block/1
        id: sample
        description: Stream
        source:
          micro: sample
          mode: stream
        view:
          text: "{value}"
        """
        let source = try WidgetDefinition.parse(yaml).source
        #expect(source.isStream)
        for replacement in ["system: clock", "micro: sample\n  interval: 2s"] {
            #expect(throws: YAMLError.self) {
                try WidgetDefinition.parse(yaml.replacingOccurrences(of: "micro: sample", with: replacement))
            }
        }
    }

    @MainActor @Test(arguments: [false, true])
    func sharedProgramAndLastSubscriberShutdown(swift: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let widgets = dir.appendingPathComponent("widgets")
        let micro = dir.appendingPathComponent("micro")
        try FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: micro, withIntermediateDirectories: true)
        for id in ["one", "two"] {
            try Data("""
            format: ting.widga.block/1
            id: \(id)
            description: Test
            source:
              micro: sample
              mode: stream
            view:
              text: "{value}"
            """.utf8).write(to: widgets.appendingPathComponent("\(id).yaml"))
        }
        try Data("format: ting.widga.layer/1\nwidgets:\n  - id: main\n    relativeTo: screen:top\n    anchor: top\n    content: [one, two]\n".utf8)
            .write(to: widgets.appendingPathComponent("layout.yaml"))
        let program = swift
            ? "swift: |\n      import Darwin\n      print(getpid())\n      fflush(stdout)\n      sleep(30)"
            : "command: 'echo $$; exec /bin/sleep 8'"
        try Data("""
        format: ting.microapp/2
        id: sample
        description: Sample
        input: none
        steps:
          - \(program)
        """.utf8).write(to: micro.appendingPathComponent("sample.yaml"))
        let session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
        var values: [String: String] = [:]
        var deliveries: [String: Int] = [:]
        let streams = WidgetStreams { id, event in
            deliveries[id, default: 0] += 1
            do { values[id] = try String(decoding: event.get(), as: UTF8.self) }
            catch { values[id] = String(describing: error) }
        }
        defer { streams.shutdown() }
        let one = session.entries.filter { $0.id == "one" }
        let two = session.entries.filter { $0.id == "two" }
        streams.reconcile(one)
        for _ in 0..<(swift ? 3100 : 100) where values["one"] == nil { try await Task.sleep(for: .milliseconds(20)) }
        let pid = try #require(values["one"].flatMap(Int32.init))
        streams.reconcile(session.entries)
        #expect(values["two"] == String(pid))
        streams.reconcile(session.entries)
        streams.reconcile(two)
        #expect(deliveries == ["one": 1, "two": 1])
        streams.reconcile(session.entries)
        #expect(deliveries == ["one": 2, "two": 1])
        let file = widgets.appendingPathComponent("two.yaml")
        let yaml = try String(contentsOf: file, encoding: .utf8)
        try yaml.replacingOccurrences(of: "mode: stream", with: "mode: stream\n  decode: text")
            .write(to: file, atomically: true, encoding: .utf8)
        let edited = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
        streams.reconcile(edited.entries)
        #expect(deliveries == ["one": 2, "two": 2])
        #expect(values["two"] == String(pid))
        #expect(kill(pid, 0) == 0)
        // EOF can arrive with an active worker or immediately after unsubscribe.
        if swift { streams.reconcile([]) }
        let pending = streams.shutdown()
        #expect(pending.count == 1)
        for task in pending { await task.value }
        for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(pid, 0) != 0)
    }
}
