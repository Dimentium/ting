import AppKit
import BobukCore
import BobukUI
import SwiftUI

struct OpenAIChatView: View {
    @Bindable var controller: ChattaController
    @Bindable var chat: OpenAIChatSession
    let tokens: ThemeTokens
    let onSettings: () -> Void
    /// Where Copy Markdown and double-click put a reply; tests pass their own.
    var pasteboard: NSPasteboard = .general
    @FocusState private var composerFocused: Bool
    @State private var hostWindow = WindowReference()

    var body: some View {
        if let connection = controller.openAIConnection {
            transcript(model: connection.model)
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextEditor(text: $chat.draft)
                    .font(.system(size: 13 * controller.textScale))
                    .frame(height: 64 * controller.textScale)
                    .scrollContentBackground(.hidden)
                    .background(tokens.fieldColor, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Message")
                    .focused($composerFocused)
                    .onKeyPress(.upArrow) { chat.recallPreviousPrompt() ? .handled : .ignored }
                    .onKeyPress(.downArrow) { chat.recallNextPrompt() ? .handled : .ignored }
                    .onKeyPress(.return, phases: .down, action: handleReturn)
                if chat.pendingPrompt != nil {
                    Button("Stop") { chat.stop() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Send") { chat.send(connection) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!chat.canSend)
                }
            }
            .padding(14)
            .windowReference(hostWindow)
            .onAppear { composerFocused = true }
            .onChange(of: chat.focusRequest) { _, _ in composerFocused = true }
        } else {
            ContentUnavailableView {
                Label("Set up your API connection", systemImage: "bubble.left")
            } description: {
                Text("Enter the base URL and model ID in Chatta settings.")
            } actions: {
                Button("Open Chatta Settings", action: onSettings)
            }
        }
    }

    /// The assistant turn as the transcript shows it: the shared chat reply (Markdown, selection,
    /// double-click and Copy Markdown of the raw text), with the streaming line while it streams.
    static func reply(
        _ turn: OpenAIChatSession.Turn, model: String, tokens: ThemeTokens, pasteboard: NSPasteboard
    ) -> ChatAssistantReply<EmptyView> {
        ChatAssistantReply(
            markdown: turn.text,
            status: turn.streaming ? Self.streamingStatus(model: model) : nil,
            tokens: tokens,
            pasteboard: pasteboard
        )
    }

    static func streamingStatus(model: String) -> String {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "GENERATING" : "GENERATING · \(name.uppercased())"
    }

    private func transcript(model: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    let turns = chat.transcript
                    if turns.isEmpty && chat.error == nil {
                        Text("Send a message to \(model).")
                            .foregroundStyle(tokens.mutedColor)
                    }
                    ForEach(turns.indices, id: \.self) { index in
                        let turn = turns[index]
                        if turn.role == .user {
                            userTurn(turn.text)
                        } else {
                            Self.reply(turn, model: model, tokens: tokens, pasteboard: pasteboard)
                        }
                    }
                    if let error = chat.error {
                        Text(error)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .font(.system(size: 13 * controller.textScale))
                .padding(16)
            }
            .chatTextScale(controller.textScale)
            .defaultScrollAnchor(.bottom)
            .onChange(of: chat.pendingPrompt) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private func userTurn(_ content: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("You")
                .font(.system(size: 11 * controller.textScale, weight: .semibold))
                .foregroundStyle(tokens.mutedColor)
            Text(content)
                .foregroundStyle(tokens.inkColor)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func handleReturn(_ press: KeyPress) -> KeyPress.Result {
        let action = controller.sendKey.returnAction(
            shift: press.modifiers.contains(.shift), option: press.modifiers.contains(.option),
            command: press.modifiers.contains(.command), control: press.modifiers.contains(.control),
            composing: KeyEquivalent.isComposing(in: hostWindow.window)
        )
        guard action == .send else { return .ignored }
        chat.send(controller.openAIConnection)
        return .handled
    }
}
