import Foundation
import Testing
import TingWidga
import TingCore
import TingRuntime
@testable import ting_widgets

@Suite struct WidgetApprovalTests {
    private func withFiles(_ body: (URL, URL, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let micro = dir.appendingPathComponent("config.json.micro")
        let widgets = dir.appendingPathComponent("config.json.widgets")
        try FileManager.default.createDirectory(at: micro, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
        let program = micro.appendingPathComponent("other-name.yaml")
        for id in ["one", "two"] {
            let text = """
            format: ting.widga.block/1
            id: \(id)
            description: Test
            source:
              micro: sample
              interval: 5m
            view:
              text: "{value}"
            """
            try Data(text.utf8).write(to: widgets.appendingPathComponent(id + ".yaml"))
        }
        try Data("""
        format: ting.widga.layer/1
        widgets:
          - id: status
            relativeTo: screen:top
            anchor: top
            content: [one, two]
        """.utf8).write(to: widgets.appendingPathComponent("layout.yaml"))
        try await body(widgets, micro, program)
    }

    @Test func symlinkedProgramUsesTheTargetBytesAndLocalFileName() async throws {
        try await withFiles { widgets, micro, file in
            let code = Data("format: ting.microapp/2\ndescription: Test\ninput: none\nsteps:\n  - text: hello\n".utf8)
            let target = widgets.appendingPathComponent("source.txt")
            try code.write(to: target)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
            let programs = try WidgetSession.programs(in: micro)
            #expect(programs["other-name"]?.hash == MicroAppApprovals.hash(code))
        }
    }

    @Test func approvedSessionUsesReviewedBytes() async throws {
        try await withFiles { widgets, micro, file in
            let code = """
            format: ting.microapp/2
            id: sample
            description: Local snapshot
            input: none
            steps:
              - text: original
            """
            try Data(code.utf8).write(to: file)
            let session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            #expect(session.entries.count == 2)
            #expect(session.entries.first?.live?.app.approvalText.contains("text: original") == true)
            try Data(code.replacingOccurrences(of: "original", with: "changed").utf8).write(to: file)
            let live = try #require(session.entries.first?.live)
            let result = try await live.fetch()
            #expect(String(decoding: result, as: UTF8.self) == "original")
        }
    }

    @Test func reviewCoversLibrariesAndNetworkWithoutExecuting() async throws {
        try await withFiles { widgets, micro, file in
            let code = """
            format: ting.microapp/2
            id: sample
            description: Test
            input: none
            steps:
              - call: request
            """
            try Data(code.utf8).write(to: file)
            #expect(try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300).entries.isEmpty)
            let libs = micro.appendingPathComponent("libs")
            try FileManager.default.createDirectory(at: libs, withIntermediateDirectories: false)
            let library = """
            format: ting.microlib/1
            description: Test library
            input: none
            steps:
              - url: https://example.com/fixture
            """
            let path = libs.appendingPathComponent("request.yaml")
            try Data(library.utf8).write(to: path)
            let session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            let review = try #require(session.entries.first?.live)
            #expect(review.app.allSteps.contains { $0.kind == .url })
            #expect(review.app.approvalText.contains("https://example.com/fixture"))
            try Data(library.replacingOccurrences(of: "url: https://example.com/fixture", with: "command: echo").utf8).write(to: path)
            let changed = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            #expect(changed.entries.count == 2)
            #expect(changed.entries.first?.approvalHash != session.entries.first?.approvalHash)
            #expect(changed.entries.first?.live?.app.approvalText.contains("command: echo") == true)
        }
    }

    @Test func incompatibleMicroDoesNotStopClock() async throws {
        try await withFiles { widgets, micro, file in
            try Data("format: ting.microapp/2\nid: sample\ndescription: Test\ninput: clipboard\ncommand: echo test\n".utf8).write(to: file)
            let clock = widgets.appendingPathComponent("two.yaml")
            let yaml = try String(contentsOf: clock, encoding: .utf8)
            try Data(yaml.replacingOccurrences(of: "micro: sample", with: "system: clock").utf8).write(to: clock)
            let session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            #expect(session.entries.map(\.id) == ["two"])
            #expect(WidgetApproval.blockedWidgets(in: session, at: file).isEmpty)
        }
    }

    @Test func enablingAfterLaunchChecksSharedGrantAndKeepsClock() async throws {
        try await withFiles { widgets, micro, file in
            try Data("""
            format: ting.microapp/2
            id: sample
            description: Test
            input: none
            steps:
              - text: hello
            """.utf8).write(to: file)
            let clock = widgets.appendingPathComponent("two.yaml")
            let yaml = try String(contentsOf: clock, encoding: .utf8)
            try Data(yaml.replacingOccurrences(of: "micro: sample", with: "system: clock").utf8).write(to: clock)
            let session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300, disabledIDs: ["one"])
            let entry = try #require(session.entries.first { $0.id == "one" })
            let url = widgets.appendingPathComponent("approvals.json")
            var stored = MicroAppApprovals()
            stored.approve(id: "sample@scheduled", hash: entry.approvalHash)
            try stored.encoded().write(to: url)
            #expect(WidgetApproval.blockedWidgets(in: session, at: url) == ["one"])
            stored.approve(id: "sample", hash: entry.approvalHash)
            try stored.encoded().write(to: url)
            #expect(WidgetApproval.blockedWidgets(in: session, at: url).isEmpty)
            #expect(try Data(contentsOf: url) == stored.encoded())
            try MicroAppApprovalFile.revoke(at: url, id: "sample")
            #expect(WidgetApproval.blockedWidgets(in: session, at: url) == ["one"])
        }
    }

    @Test(arguments: ["command: echo hello", "steps:\n  - swift: print(123)"])
    func oneApprovalUnlocksBothStreamConsumersUntilCodeChanges(program: String) async throws {
        try await withFiles { widgets, micro, file in
            for id in ["one", "two"] {
                let url = widgets.appendingPathComponent(id + ".yaml")
                let yaml = try String(contentsOf: url, encoding: .utf8)
                try Data(yaml.replacingOccurrences(of: "interval: 5m", with: "mode: stream").utf8).write(to: url)
            }
            let code = """
            format: ting.microapp/2
            id: sample
            description: Test
            input: none
            \(program)
            """
            try Data(code.utf8).write(to: file)
            let session = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            let hash = try #require(session.entries.first?.approvalHash)
            let url = widgets.appendingPathComponent("approvals.json")
            #expect(WidgetApproval.blockedWidgets(in: session, at: url) == ["one", "two"])
            try MicroAppApprovalFile.merge(at: url, grants: ["sample": hash])
            #expect(WidgetApproval.blockedWidgets(in: session, at: url).isEmpty)
            let block = widgets.appendingPathComponent("one.yaml")
            let yaml = try String(contentsOf: block, encoding: .utf8)
            try Data(yaml.replacingOccurrences(of: "mode: stream", with: "interval: 1h").utf8).write(to: block)
            let scheduled = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            #expect(scheduled.entries.count == 2)
            #expect(WidgetApproval.blockedWidgets(in: scheduled, at: url).isEmpty)
            try Data((code + "\n# edit").utf8).write(to: file)
            let next = try WidgetSession(folder: widgets, micro: micro, maxTimeout: 300)
            #expect(WidgetApproval.blockedWidgets(in: next, at: url) == ["one", "two"])
        }
    }
}
