import BobukCore
@testable import BobukUI
import Foundation
import XCTest
import TingCore
@testable import Ting

final class LocalConfigureWorkspaceTests: XCTestCase {
    func testLocalConfigureStagesAndValidatesBeforeWriting() async throws {
        let workspace = try temporaryWorkspace()
        let original = #"{"leader":"f20","items":[]}"#
        let update = #"{"leader":"f20","items":[{"key":"g","label":"Example","url":"https://example.com"}]}"#
        try original.write(to: workspace.configURL, atomically: true, encoding: .utf8)

        let result = try await workspace.run(history: [.init(role: .user, content: "Add a binding for Example.")]) {
            messages, _, _ in
            let outputs = messages.filter { $0.role == "tool" }
            switch outputs.count {
            case 0:
                return self.call("list_files")
            case 1:
                XCTAssertEqual(outputs.last?.content, "config.json")
                return self.call("read_file", ["path": "config.json"])
            case 2:
                XCTAssertEqual(outputs.last?.content, original)
                return self.call("stage_file", ["path": "config.json", "content": "not JSON"])
            case 3:
                XCTAssertTrue(outputs.last?.content?.hasPrefix("Error: ") == true)
                return self.call("stage_file", ["path": "config.json", "content": update])
            default:
                XCTAssertEqual(outputs.last?.toolCallID, "call_stage_file")
                XCTAssertEqual(outputs.last?.content, "Validation passed. The edit is staged for user review.")
                return .init(role: "assistant", content: "I staged the binding.")
            }
        }

        let proposal = try XCTUnwrap(result.proposal)
        XCTAssertEqual(try String(contentsOf: workspace.configURL, encoding: .utf8), original)
        XCTAssertEqual(proposal.diff, "- " + original + "\n+ " + update)
        try workspace.apply(proposal)
        XCTAssertEqual(try String(contentsOf: workspace.configURL, encoding: .utf8), update)
        XCTAssertThrowsError(try workspace.apply(proposal))
    }

    func testLocalConfigureRejectsTraversalAndLimitsToolCalls() async throws {
        let workspace = try temporaryWorkspace()
        let result = try await workspace.run(history: []) { messages, _, _ in
            guard let output = messages.last, output.role == "tool" else {
                return self.call("stage_file", ["path": "micro/../outside.yaml", "content": "test"])
            }
            XCTAssertTrue(output.content?.hasPrefix("Error: ") == true)
            return .init(role: "assistant", content: "The path was rejected.")
        }
        XCTAssertNil(result.proposal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.microAppsURL.deletingLastPathComponent()
            .appendingPathComponent("outside.yaml").path))

        var requests = 0
        do {
            _ = try await workspace.run(history: []) { _, _, _ in
                requests += 1
                return self.call("list_files")
            }
            XCTFail("Expected the tool call limit to stop the loop")
        } catch OpenAIChatError.toolLimit {
            XCTAssertEqual(requests, 9)
        }
    }

    func testLocalConfigureRefusesSymlinkedMicroApps() async throws {
        let workspace = try temporaryWorkspace()
        let target = workspace.configURL.deletingLastPathComponent().appendingPathComponent("outside.yaml")
        try "private text".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: workspace.microAppsURL, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: workspace.microAppsURL.appendingPathComponent("test.yaml"),
                                                   withDestinationURL: target)
        let result = try await workspace.run(history: []) { messages, _, _ in
            guard let output = messages.last, output.role == "tool" else {
                return self.call("read_file", ["path": "micro/test.yaml"])
            }
            XCTAssertTrue(output.content?.hasPrefix("Error: ") == true)
            return .init(role: "assistant", content: "The symlink was rejected.")
        }
        XCTAssertNil(result.proposal)
    }

    /// A failed stage in the same turn leaves the earlier valid proposal under review; the model is
    /// told so, and Apply writes the earlier version.
    func testFailedStageKeepsTheEarlierProposal() async throws {
        let workspace = try temporaryWorkspace()
        let original = #"{"leader":"f20","items":[]}"#
        let valid = #"{"leader":"f20","items":[{"key":"g","label":"Example","url":"https://example.com"}]}"#
        try original.write(to: workspace.configURL, atomically: true, encoding: .utf8)

        var replies: [OpenAIChatClient.ToolMessage] = []
        let result = try await workspace.run(history: [.init(role: .user, content: "Add a binding.")]) {
            messages, _, _ in
            let outputs = messages.filter { $0.role == "tool" }
            if outputs.isEmpty {
                return self.calls([("stage_file", ["path": "config.json", "content": valid]),
                                   ("stage_file", ["path": "config.json", "content": "not JSON"])])
            }
            replies = outputs
            return .init(role: "assistant", content: "The second edit failed.")
        }

        XCTAssertEqual(replies.map(\.toolCallID), ["call_0", "call_1"])
        XCTAssertEqual(replies.first?.content, "Validation passed. The edit is staged for user review.")
        let failure = try XCTUnwrap(replies.last?.content)
        XCTAssertTrue(failure.hasPrefix("Error: "), failure)
        XCTAssertTrue(failure.hasSuffix(" The earlier proposal for config.json remains staged for user review."), failure)
        let proposal = try XCTUnwrap(result.proposal)
        XCTAssertEqual(proposal.replacement, Data(valid.utf8))
        XCTAssertEqual(try Data(contentsOf: workspace.configURL), Data(original.utf8))
        try workspace.apply(proposal)
        XCTAssertEqual(try Data(contentsOf: workspace.configURL), Data(valid.utf8))

        // Without an earlier proposal a failed stage says nothing about one.
        let alone = try await workspace.run(history: []) { messages, _, _ in
            guard let output = messages.last, output.role == "tool" else {
                return self.call("stage_file", ["path": "config.json", "content": "not JSON"])
            }
            XCTAssertFalse(output.content?.contains("remains staged") ?? true)
            return .init(role: "assistant", content: "Failed.")
        }
        XCTAssertNil(alone.proposal)
    }

    /// A symlinked Ting folder, or a symlinked folder above it, is refused by name in the tool reply.
    func testSymlinkedTingFolderOrParentIsNamedInToolReplies() async throws {
        let root = try temporaryRoot()
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real.appendingPathComponent("ting/config.json.micro"),
                                                withIntermediateDirectories: true)
        try #"{"leader":"f20","items":[]}"#.write(to: real.appendingPathComponent("ting/config.json"),
                                                   atomically: true, encoding: .utf8)
        try Self.microApp.write(to: real.appendingPathComponent("ting/config.json.micro/format-json.yaml"),
                                atomically: true, encoding: .utf8)
        // The Ting folder itself is a link, and a folder above the Ting folder is a link.
        let linkedFolder = root.appendingPathComponent("ting-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: real.appendingPathComponent("ting"))
        let linkedParent = root.appendingPathComponent("parent-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedParent, withDestinationURL: real)

        for (folder, link) in [(linkedFolder, linkedFolder), (linkedParent.appendingPathComponent("ting"), linkedParent)] {
            let workspace = LocalConfigureWorkspace(configURL: folder.appendingPathComponent("config.json"),
                                                    microAppsURL: folder.appendingPathComponent("config.json.micro"),
                                                    maxTimeLimit: 300)
            let expected = "Error: Ting does not follow symlinks in its folders: \(link.standardizedFileURL.path) is a symlink."
            var replies: [String?] = []
            let result = try await workspace.run(history: []) { messages, _, _ in
                let outputs = messages.filter { $0.role == "tool" }
                if !outputs.isEmpty {
                    replies = outputs.map(\.content)
                    return .init(role: "assistant", content: "Refused.")
                }
                return self.calls([
                    ("read_file", ["path": "config.json"]),
                    ("stage_file", ["path": "config.json", "content": #"{"leader":"f19","items":[]}"#]),
                    ("read_file", ["path": "micro/format-json.yaml"]),
                    ("stage_file", ["path": "micro/format-json.yaml", "content": Self.editedMicroApp]),
                    ("list_files", [:]),
                ])
            }
            XCTAssertEqual(replies, Array(repeating: expected, count: 5), link.path)
            XCTAssertNil(result.proposal)
        }
        XCTAssertEqual(try String(contentsOf: real.appendingPathComponent("ting/config.json"), encoding: .utf8),
                       #"{"leader":"f20","items":[]}"#)
    }

    /// `config.json` may itself be a link (a dotfiles checkout): it reads and applies through
    /// `ConfigStore.writeTarget`, and the link stays a link to the same file.
    func testSymlinkedConfigFileReadsAndAppliesThroughItsTarget() async throws {
        let root = try temporaryRoot()
        let dotfiles = root.appendingPathComponent("dotfiles", isDirectory: true)
        let folder = root.appendingPathComponent("ting", isDirectory: true)
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = dotfiles.appendingPathComponent("ting.json")
        let original = #"{"leader":"f20","items":[]}"#
        let update = #"{"leader":"f19","items":[]}"#
        try original.write(to: target, atomically: true, encoding: .utf8)
        let link = folder.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../dotfiles/ting.json")
        let workspace = LocalConfigureWorkspace(configURL: link, microAppsURL: folder.appendingPathComponent("config.json.micro"),
                                                maxTimeLimit: 300)

        let result = try await workspace.run(history: []) { messages, _, _ in
            let outputs = messages.filter { $0.role == "tool" }
            switch outputs.count {
            case 0: return self.call("read_file", ["path": "config.json"])
            case 1:
                XCTAssertEqual(outputs.last?.content, original)
                return self.call("stage_file", ["path": "config.json", "content": update])
            default:
                XCTAssertEqual(outputs.last?.content, "Validation passed. The edit is staged for user review.")
                return .init(role: "assistant", content: "Staged.")
            }
        }
        let proposal = try XCTUnwrap(result.proposal)
        XCTAssertEqual(proposal.target.resolvingSymlinksInPath(), target.resolvingSymlinksInPath())
        try workspace.apply(proposal)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), update)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../dotfiles/ting.json")
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), update)
    }

    // MARK: - The local Configure session against the mock provider

    /// `read_file` → `stage_file` → Apply Change for `config.json` through ChattaController's local
    /// Configure session and the mock Chat Completions server, with a temporary `TING_CONFIG`.
    @MainActor
    func testConfigureSessionAppliesConfigEditFromMockServer() async throws {
        let original = #"{"leader":"f20","items":[]}"#
        let update = #"{"leader":"f20","items":[{"key":"g","label":"Example","url":"https://example.com"}]}"#
        try await assertConfigureRoundTrip(path: "config.json", original: original, update: update,
                                           diff: "- \(original)\n+ \(update)")
    }

    /// The same round trip for a micro-app file in the `TING_CONFIG` micro-app folder.
    @MainActor
    func testConfigureSessionAppliesMicroAppEditFromMockServer() async throws {
        let diff = """
              format: ting.microapp/2
              name: Format JSON
            - description: Pretty-print JSON.
            + description: Pretty-print JSON from the clipboard.
              input: clipboard
              command: cat
              output:
            """
        try await assertConfigureRoundTrip(path: "micro/format-json.yaml", original: Self.microApp,
                                           update: Self.editedMicroApp, diff: diff)
    }

    /// A symlink inserted after the diff was shown: Apply names it and writes nothing.
    @MainActor
    func testConfigureSessionApplyNamesASymlinkInsertedAfterTheDiff() async throws {
        let fixture = try ConfigureFixture(test: self)
        defer { fixture.close() }
        let original = #"{"leader":"f20","items":[]}"#
        let update = #"{"leader":"f19","items":[]}"#
        try Data(original.utf8).write(to: fixture.configURL)
        try await fixture.stage(path: "config.json", content: update)
        XCTAssertNotNil(fixture.chat.proposal)

        let moved = fixture.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.folder, to: moved)
        try FileManager.default.createSymbolicLink(at: fixture.folder, withDestinationURL: moved)
        fixture.chat.applyProposal(in: try XCTUnwrap(fixture.controller.localWorkspace))
        XCTAssertEqual(fixture.chat.error,
                       "Ting does not follow symlinks in its folders: \(fixture.folder.standardizedFileURL.path) is a symlink.")
        XCTAssertNotNil(fixture.chat.proposal)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("config.json")), Data(original.utf8))
    }

    @MainActor
    private func assertConfigureRoundTrip(path: String, original: String, update: String, diff: String,
                                          file: StaticString = #filePath, line: UInt = #line) async throws {
        let fixture = try ConfigureFixture(test: self)
        defer { fixture.close() }
        try FileManager.default.createDirectory(at: fixture.microURL, withIntermediateDirectories: true)
        let target = path == "config.json" ? fixture.configURL
            : fixture.microURL.appendingPathComponent(String(path.dropFirst("micro/".count)))
        try Data(#"{"leader":"f20","items":[]}"#.utf8).write(to: fixture.configURL)
        try Data(original.utf8).write(to: target)

        try await fixture.stage(path: path, content: update)
        let chat = fixture.chat
        XCTAssertNil(chat.error, file: file, line: line)
        XCTAssertEqual(chat.transcript.last?.text, "Staged for review.", file: file, line: line)
        // The model received the file it asked for, then the result of its stage.
        let bodies = OpenAIChatStub.requests.compactMap(\.body).compactMap { try? JSONDecoder().decode(SentTools.self, from: $0) }
        XCTAssertEqual(bodies.count, 3, file: file, line: line)
        XCTAssertEqual(bodies.first?.tools.map(\.function.name), ["list_files", "read_file", "stage_file"], file: file, line: line)
        XCTAssertEqual(bodies.dropFirst().first?.messages.last?.content, original, file: file, line: line)
        XCTAssertEqual(bodies.last?.messages.last?.content, "Validation passed. The edit is staged for user review.",
                       file: file, line: line)

        // The reviewed diff; the bytes on disk are the original ones until Apply.
        let proposal = try XCTUnwrap(chat.proposal, file: file, line: line)
        XCTAssertEqual(proposal.path, path, file: file, line: line)
        XCTAssertEqual(proposal.diff, diff, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: target), Data(original.utf8), file: file, line: line)
        chat.applyProposal(in: try XCTUnwrap(fixture.controller.localWorkspace))
        XCTAssertNil(chat.error, file: file, line: line)
        XCTAssertNil(chat.proposal, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: target), Data(update.utf8), file: file, line: line)

        // A second proposal, then an edit on disk before Apply: Apply refuses to overwrite it.
        let again = update + (path == "config.json" ? "\n" : "# reviewed\n")
        try await fixture.stage(path: path, content: again)
        XCTAssertNotNil(chat.proposal, file: file, line: line)
        let handEdit = Data((update + "# edited by hand\n").utf8)
        try handEdit.write(to: target)
        chat.applyProposal(in: try XCTUnwrap(fixture.controller.localWorkspace))
        XCTAssertEqual(chat.error, LocalConfigureWorkspace.WorkspaceError.changedOnDisk.errorDescription, file: file, line: line)
        XCTAssertNotNil(chat.proposal, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: target), handEdit, file: file, line: line)
    }

    /// What Ting sent to the mock server: the tool loop's messages and its declared tools.
    private struct SentTools: Decodable {
        struct Tool: Decodable {
            struct Function: Decodable { let name: String }
            let function: Function
        }
        let messages: [OpenAIChatClient.ToolMessage]
        let tools: [Tool]
    }

    /// A temporary `TING_CONFIG` with its micro-app folder, and Chatta in Configure Ting with the
    /// Local API model on the mock server.
    @MainActor
    private struct ConfigureFixture {
        let root: URL
        let folder: URL
        let configURL: URL
        let microURL: URL
        let controller: ChattaController
        let urlSession: URLSession
        var chat: OpenAIChatSession { controller.openAIChat }

        init(test: XCTestCase) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ting-configure-" + UUID().uuidString)
            folder = root.appendingPathComponent("ting", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let root = root
            test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
            let environment = ["TING_CONFIG": folder.appendingPathComponent("config.json").path]
            let configURL = ConfigStore.defaultURL(environment: environment)
            self.configURL = configURL
            microURL = MicroAppStore.folderURL(configURL: configURL, environment: environment)
            OpenAIChatStub.reset()
            urlSession = mockProviderSession()
            let suite = UserDefaults(suiteName: "io.bobuk.ting.tests.configure." + UUID().uuidString)!
            let theme = ThemeStore(defaults: suite, keys: ThemeStore.tingKeys,
                                   defaultAppearance: .dark, defaultPreset: .amber, appliesToApplication: false)
            let microURL = microURL
            controller = ChattaController(
                theme: theme, configURL: configURL, microAppsFolderURL: { microURL }, presentsWindow: false,
                installedAgents: { [.codex] },
                openAIChat: OpenAIChatSession(credentials: OpenAIChatMemoryCredentials(), urlSession: urlSession)
            )
            var settings = ChattaSettings()
            settings.openAICompatible = .init(baseURL: "http://localhost/script/v1", model: "mock-model")
            controller.configure(settings, microAppsTimeLimit: 300)
            controller.setMode(.configure)
            // ACP stays the default of Configure Ting; the Local API model is a choice in its header.
            XCTAssertFalse(controller.useLocalModelForConfigure)
            XCTAssertFalse(controller.usesOpenAIChat)
            XCTAssertNil(controller.localWorkspace)
            controller.selectLocalConfigureModel(true)
            XCTAssertTrue(controller.usesOpenAIChat)
        }

        /// One turn of the scripted model: read the file, stage `content`, say it is staged.
        func stage(path: String, content: String) async throws {
            OpenAIChatStub.setScript([
                OpenAIChatStub.toolCallReply("read_file", ["path": path]),
                OpenAIChatStub.toolCallReply("stage_file", ["path": path, "content": content]),
                OpenAIChatStub.textReply("Staged for review."),
            ])
            let before = OpenAIChatStub.requests.count
            chat.draft = "Change \(path)."
            chat.send(controller.openAIConnection, workspace: controller.localWorkspace)
            await chat.waitForReply()
            XCTAssertNil(chat.error)
            XCTAssertEqual(OpenAIChatStub.requests.count - before, 3)
            XCTAssertTrue(OpenAIChatStub.requests.dropFirst(before).allSatisfy {
                $0.url.absoluteString == "http://localhost/script/v1/chat/completions"
            })
        }

        func close() {
            urlSession.invalidateAndCancel()
            let controller = controller
            Task { await controller.shutdown() }
        }
    }

    private static let microApp = """
        format: ting.microapp/2
        name: Format JSON
        description: Pretty-print JSON.
        input: clipboard
        command: cat
        output:
          to: [panel]

        """

    private static let editedMicroApp = microApp.replacingOccurrences(
        of: "description: Pretty-print JSON.", with: "description: Pretty-print JSON from the clipboard.")

    private func temporaryRoot() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ting-configure-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func calls(_ list: [(String, [String: String])]) -> OpenAIChatClient.ToolMessage {
        .init(role: "assistant", toolCalls: list.enumerated().map { index, call in
            let data = try! JSONEncoder().encode(call.1)
            return .init(id: "call_\(index)", type: "function",
                         function: .init(name: call.0, arguments: String(decoding: data, as: UTF8.self)))
        })
    }

    private func temporaryWorkspace() throws -> LocalConfigureWorkspace {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ting-configure-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return LocalConfigureWorkspace(configURL: folder.appendingPathComponent("config.json"),
                                       microAppsURL: folder.appendingPathComponent("config.json.micro"),
                                       maxTimeLimit: 300)
    }

    private func call(_ name: String, _ arguments: [String: String] = [:]) -> OpenAIChatClient.ToolMessage {
        let data = try! JSONEncoder().encode(arguments)
        return .init(role: "assistant", toolCalls: [
            .init(id: "call_" + name, type: "function",
                  function: .init(name: name, arguments: String(decoding: data, as: UTF8.self)))
        ])
    }
}
