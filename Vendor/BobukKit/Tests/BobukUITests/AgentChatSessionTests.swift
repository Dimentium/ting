import AppKit
import BobukCore
import BobukTestSupport
@testable import BobukUI
import Foundation
import SwiftUI
import Testing

@MainActor struct AgentChatSessionTests {
    @Test func markdownParserSeparatesBlocksWhilePreservingCode() {
        let raw = """
        # Title

        Hello **world**.

        - First item
        - Second item

        1. Step one

        > Quoted note

        ```swift
        let x = 1
        ```
        """
        let blocks = ChatMarkdownBlock.parse(raw)
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("Hello **world**."),
            .bullet("First item"),
            .bullet("Second item"),
            .ordered(number: "1", text: "Step one"),
            .quote("Quoted note"),
            .code(language: "swift", code: "let x = 1"),
        ])
    }

    @Test func markdownParserHandlesTablesAndHorizontalRules() {
        let raw = """
        ---

        | Agent | Status |
        | --- | --- |
        | Antigravity | Ready |
        | Kimi | Ready |
        """
        let blocks = ChatMarkdownBlock.parse(raw)
        #expect(blocks == [
            .rule,
            .table(headers: ["Agent", "Status"], rows: [["Antigravity", "Ready"], ["Kimi", "Ready"]]),
        ])
    }

    @Test func assistantReplyMarkdownKeepsListsCodeAndInlineBold() {
        let raw = """
        Use **bold** and `code`.

        - First **step**
        * Second step
        2. Numbered

        ```bash
        - not a list
        **not bold**
        ```
        """
        #expect(ChatMarkdownBlock.parse(raw) == [
            .paragraph("Use **bold** and `code`."),
            .bullet("First **step**"),
            .bullet("Second step"),
            .ordered(number: "2", text: "Numbered"),
            .code(language: "bash", code: "- not a list\n**not bold**"),
        ])

        let inline = ChatMarkdownView.inlineMarkdown("Use **bold** and `code`.")
        #expect(String(inline.characters) == "Use bold and code.")
        let bold = inline.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(bold.map { String(inline[$0.range].characters) } == ["bold"])
        let code = inline.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
        #expect(code.map { String(inline[$0.range].characters) } == ["code"])
        // A broken marker stays visible instead of dropping the text.
        #expect(String(ChatMarkdownView.inlineMarkdown("2 ** 3 = 8").characters) == "2 ** 3 = 8")
    }

    @Test func assistantReplyRendersAtTheChatTextScale() {
        let tokens = ThemeTokens(colors: ThemePreset.amber.colors(dark: false))
        func height(_ scale: Double) -> CGFloat {
            let reply = ChatAssistantReply(markdown: "# Title\n\n- **One**\n- Two\n\n```swift\nlet x = 1\n```",
                                           status: "GENERATING", tokens: tokens, onRegenerate: {})
            return NSHostingView(rootView: reply.chatTextScale(scale).frame(width: 320)).fittingSize.height
        }
        #expect(height(1) > 60)
        #expect(height(1.5) > height(1) * 1.2)
    }

    @Test(arguments: ChatReplyCopyTrigger.allCases)
    func assistantReplyCopiesExactMarkdownAsPlainText(_ trigger: ChatReplyCopyTrigger) {
        let pasteboard = NSPasteboard(name: .init("bobukkit-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let tokens = ThemeTokens(colors: ThemePreset.amber.colors(dark: true))
        let raw = "  **Bold** reply\n\n- item\n\n```swift\nlet x = 1\n```\n"
        pasteboard.clearContents()
        pasteboard.setString("stale", forType: .string)

        #expect(ChatAssistantReply(markdown: raw, tokens: tokens, pasteboard: pasteboard).copy(trigger))
        #expect(pasteboard.string(forType: .string) == raw)
        // Plain text only (the pasteboard adds the legacy alias of `.string` itself): no RTF or HTML.
        let plainText: Set<NSPasteboard.PasteboardType> = [.string, .init("NSStringPboardType")]
        #expect(pasteboard.types?.contains(.string) == true)
        #expect(Set(pasteboard.types ?? []).isSubset(of: plainText))

        // A reply that has not streamed any text yet copies nothing and keeps the pasteboard.
        #expect(!ChatAssistantReply(markdown: "", tokens: tokens, pasteboard: pasteboard).copy(trigger))
        #expect(pasteboard.string(forType: .string) == raw)
    }

    @Test func promptHistoryRecallsAndRestoresTheDraft() {
        var history = ChatPromptHistory()
        history.record("First")
        history.record("  Second  ")
        #expect(history.entries == ["First", "Second"])

        // Recall starts only from an empty draft, so ↑ in typed text moves the caret instead.
        #expect(history.recallPrevious(draft: "typed") == nil)
        #expect(!history.isRecalling)

        #expect(history.recallPrevious(draft: "  ") == "Second")
        #expect(history.isRecalling)
        #expect(history.recallPrevious(draft: "Second") == "First")
        #expect(history.recallPrevious(draft: "First") == nil)  // oldest entry is the bound
        #expect(history.recallNext() == "Second")
        #expect(history.recallNext() == "  ")  // past the newest entry: the stashed draft
        #expect(!history.isRecalling)
        #expect(history.recallNext() == nil)

        // Sending while recalling ends the recall.
        _ = history.recallPrevious(draft: "")
        history.record("Third")
        #expect(!history.isRecalling)
        #expect(history.recallNext() == nil)

        var empty = ChatPromptHistory()
        #expect(empty.recallPrevious(draft: "") == nil)
        #expect(empty.recallNext() == nil)
    }

    @Test func promptHistoryDeduplicatesAndKeepsItsBound() {
        var history = ChatPromptHistory()
        history.record("Same")
        history.record("Same\n")
        history.record("")
        history.record("   \n")
        history.record("Other")
        history.record("Same")
        #expect(history.entries == ["Same", "Other", "Same"])  // only a repeat of the latest is skipped

        var bounded = ChatPromptHistory()
        for index in 1...60 { bounded.record("Prompt \(index)") }
        #expect(ChatPromptHistory.defaultLimit == 50)
        #expect(bounded.entries.count == 50)
        #expect(bounded.entries.first == "Prompt 11")
        #expect(bounded.entries.last == "Prompt 60")

        var small = ChatPromptHistory(limit: 2)
        for prompt in ["a", "b", "c"] { small.record(prompt) }
        #expect(small.entries == ["b", "c"])
        #expect(ChatPromptHistory(limit: 0).limit == 1)
    }

    @Test func sessionUsesTheSharedPromptHistory() {
        let chat = AgentChatSession(makeClient: { throw ACPError.disconnected })
        chat.draft = "  Ask once  "
        chat.send()
        chat.draft = "Ask once"
        chat.send()
        #expect(chat.promptHistory == ["Ask once"])
        #expect(chat.history.entries == chat.promptHistory)

        chat.draft = "Draft in progress"
        #expect(!chat.recallPreviousPrompt())
        #expect(chat.draft == "Draft in progress")

        chat.draft = ""
        #expect(chat.recallPreviousPrompt())
        #expect(chat.draft == "Ask once")
        #expect(!chat.recallPreviousPrompt())
        #expect(chat.draft == "Ask once")
        #expect(chat.recallNextPrompt())
        #expect(chat.draft.isEmpty)
        #expect(!chat.recallNextPrompt())
    }

    @Test func autoConnectsOnSendAndSupportsHistoryAndRegenerate() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-autoconnect-test")
        defer { dir.remove() }
        let script = #"""
        set -eu
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"ac"}}'
        for id in 3 4; do
            IFS= read -r line || break
            printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"ac","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Plan"}}}}'
            printf '%s\n' "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"ac\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Reply $id\"}}}}"
            printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"stopReason\":\"end_turn\"}}"
        done
        IFS= read -r line || true
        """#
        let chat = AgentChatSession(makeClient: {
            ACPClient(launch: .init(
                executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", script],
                directory: dir.url,
                environment: ["PATH": "/usr/bin:/bin"],
                clientName: "test",
                isolation: .unrestricted
            ), requestTimeout: .seconds(2), turnTimeout: .seconds(2))
        })

        // Send directly from .disconnected without calling connect() first:
        chat.draft = "First question"
        #expect(chat.canSend)
        chat.send()
        for _ in 0..<250 where chat.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.messages.last?.text == "Reply 3")
        #expect(chat.messages.last?.thoughts == "Plan")

        // Input history recall (↑ / ↓):
        #expect(chat.recallPreviousPrompt())
        #expect(chat.draft == "First question")
        #expect(chat.recallNextPrompt())
        #expect(chat.draft.isEmpty)

        // Regenerate last reply:
        #expect(chat.canRegenerate)
        chat.regenerate()
        for _ in 0..<250 where chat.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.messages.count == 2)
        #expect(chat.messages.last?.text == "Reply 4")
        await chat.shutdown()
    }

    @Test func preferencesPersistAcrossLaunches() {
        let (defaults, suite) = IsolatedDefaults.make()
        defer { IsolatedDefaults.remove(suite) }
        let prefs = AgentChatPreferences(defaults: defaults, defaultAgent: .antigravity)
        #expect(prefs.sandboxed == true)
        prefs.agent = .kimi
        prefs.model = "kimi-k3"
        prefs.effort = "high"
        prefs.sandboxed = false

        let reloaded = AgentChatPreferences(defaults: defaults, defaultAgent: .antigravity)
        #expect(reloaded.agent == .kimi)
        #expect(reloaded.model == "kimi-k3")
        #expect(reloaded.effort == "high")
        #expect(reloaded.sandboxed == false)
    }

    @Test func staleInitialModelFallsBackToAgentDefaultOnConnect() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-stale-model")
        defer { dir.remove() }
        let script = #"""
        set -eu
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s1","configOptions":[{"type":"select","category":"model","id":"model","currentValue":"gpt-6.2-astra","options":[{"value":"gpt-6.2-astra","name":"GPT 6.2 Astra"}]}]}}'
        IFS= read -r line || true
        """#
        let chat = AgentChatSession(
            makeClient: {
                ACPClient(launch: .init(
                    executable: URL(fileURLWithPath: "/bin/bash"),
                    arguments: ["-c", script],
                    directory: dir.url,
                    environment: ["PATH": "/usr/bin:/bin"],
                    clientName: "test",
                    isolation: .unrestricted
                ), requestTimeout: .seconds(2))
            },
            initialModel: "gemini-4-neon"
        )
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.error == nil)
        #expect(chat.models?.current == "gpt-6.2-astra")
        await chat.shutdown()
    }
    @Test(arguments: [true, false]) func modelCatalogRequirement(_ required: Bool) async throws {
        let dir = try TemporaryDirectory(prefix: "acp-no-models")
        defer { dir.remove() }
        let agent = #"""
            IFS= read -r line
            printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
            IFS= read -r line
            printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"demo","configOptions":[]}}'
            IFS= read -r line || true
            """#
        let chat = AgentChatSession(makeClient: {
            ACPClient(launch: .init(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", agent],
                                   directory: dir.url, environment: ["PATH": "/usr/bin:/bin"], clientName: "test",
                                   isolation: .unrestricted),
                      requestTimeout: .seconds(2))
        }, missingModelsMessage: required ? "No models" : nil)
        chat.draft = "Keep my draft"
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.canSend == !required)
        if required {
            chat.send()
            #expect(chat.messages.isEmpty)
            #expect(chat.draft == "Keep my draft")
        }
        await chat.shutdown()
    }

    @Test func idleTimeoutDisconnectsSubprocessAndKeepsTranscript() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-idle")
        defer { dir.remove() }
        let marker = dir.url.appendingPathComponent("alive")
        let agent = """
            trap 'rm -f "\(marker.path)"' EXIT
            touch "\(marker.path)"
            while IFS= read -r line; do
                case "$line" in
                    *initialize*)
                        printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
                        ;;
                    *session*new*)
                        printf '%s\\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"demo","configOptions":[]}}'
                        ;;
                    *session*prompt*)
                        printf '%s\\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi"}}}}'
                        printf '%s\\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
                        ;;
                esac
            done
            """
        var idleCallbacks = 0
        let chat = AgentChatSession(
            makeClient: {
                ACPClient(
                    launch: .init(
                        executable: URL(fileURLWithPath: "/bin/bash"),
                        arguments: ["-c", agent],
                        directory: dir.url,
                        environment: ["PATH": "/usr/bin:/bin"],
                        clientName: "test",
                        isolation: .unrestricted
                    ),
                    requestTimeout: .seconds(2)
                )
            },
            idleTimeout: .milliseconds(250)
        )
        chat.onIdleDisconnect = { idleCallbacks += 1 }
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(!chat.disconnectedForInactivity)

        // Activity resets the countdown; sending a message keeps it alive during the turn.
        chat.draft = "Hello"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.messages.count == 2)

        chat.draft = "Next thought"
        // Let the idle timer fire.
        for _ in 0..<200 where chat.phase == .ready { try await Task.sleep(for: .milliseconds(15)) }
        #expect(chat.phase == .disconnected)
        #expect(chat.disconnectedForInactivity)
        #expect(chat.error == nil)
        #expect(idleCallbacks == 1)
        // Transcript and draft stay visible for when the user comes back.
        #expect(chat.messages.count == 2)
        #expect(chat.draft == "Next thought")

        // Reconnecting clears the idle flag and can disable timeout dynamically.
        chat.idleTimeout = nil
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(!chat.disconnectedForInactivity)
        try await Task.sleep(for: .milliseconds(200))
        #expect(chat.phase == .ready)
        await chat.shutdown()
    }

    @Test func toolApprovalPromptRetriesOnAllowAndStopsAskingOnDeny() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-tool-prompt")
        defer { dir.remove() }
        let agent = #"""
            while IFS= read -r line; do
                case "$line" in
                    *initialize*)
                        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
                        ;;
                    *session*new*)
                        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"demo","configOptions":[]}}'
                        ;;
                    *session*prompt*)
                        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"tool_call","title":"web_search","status":"in_progress"}}}'
                        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"tool_call_update","status":"completed"}}}'
                        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Search answer"}}}}'
                        printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
                        ;;
                esac
            done
            """#

        var allowTools = false
        var choices: [AgentChatSession.ToolAccessChoice] = []
        let chat = AgentChatSession(
            makeClient: {
                ACPClient(
                    launch: .init(
                        executable: URL(fileURLWithPath: "/bin/bash"),
                        arguments: ["-c", agent],
                        directory: dir.url,
                        environment: ["PATH": "/usr/bin:/bin"],
                        clientName: "test",
                        isolation: .unrestricted,
                        access: allowTools ? .tools(autoApproveTools: true) : .textOnly
                    ),
                    requestTimeout: .seconds(2)
                )
            },
            onToolAccessChoice: { choice in
                choices.append(choice)
                if choice == .allowForSession || choice == .allowAlways {
                    allowTools = true
                }
            }
        )

        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)

        chat.draft = "Latest Swift release?"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.pendingToolApproval == .init(toolName: "web_search", promptText: "Latest Swift release?"))
        #expect(chat.error == nil)
        #expect(chat.messages.count == 1)

        // Approving for this session reconnects with tools enabled and retries without duplicating the user turn.
        chat.resolveToolApproval(.allowForSession)
        for _ in 0..<200 where chat.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(choices == [.allowForSession])
        #expect(chat.pendingToolApproval == nil)
        #expect(chat.lastReply == "Search answer")
        #expect(chat.messages.count == 2)
        #expect(chat.messages[0].isUser)
        #expect(chat.messages[1].text == "Search answer")

        // Reset and verify Deny: reconnects in text-only mode and does not prompt a second time in the same session.
        allowTools = false
        chat.disconnect()
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        chat.draft = "Try search"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.pendingToolApproval?.toolName == "web_search")
        chat.resolveToolApproval(.deny)
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(choices == [.allowForSession, .deny])

        chat.draft = "Try search again"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.pendingToolApproval == nil)
        #expect(chat.error == ACPError.unexpectedTool.localizedDescription)
        await chat.shutdown()
    }
}
