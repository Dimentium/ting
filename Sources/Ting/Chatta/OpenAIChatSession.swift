import BobukSystem
import BobukUI
import Foundation
import Observation
import TingCore

@MainActor
@Observable
final class OpenAIChatSession {
    private(set) var messages: [OpenAIChatClient.Message] = []
    private(set) var pendingPrompt: String?
    private(set) var partialReply = ""
    private(set) var error: String?
    private(set) var focusRequest = 0
    private(set) var proposal: LocalConfigureWorkspace.Proposal?
    var draft = ""
    /// Sent prompts for ↑/↓ recall, the same rules as the ACP chat.
    @ObservationIgnored private(set) var history = ChatPromptHistory()

    /// The API keys of the endpoints; the Keychain in the app.
    @ObservationIgnored let credentials: OpenAIChatCredentialStore
    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private var request: Task<Void, Never>?

    init(credentials: OpenAIChatCredentialStore = OpenAIChatKeychain(), urlSession: URLSession = OpenAIChatClient.session) {
        self.credentials = credentials
        self.urlSession = urlSession
    }

    /// One row of the transcript: a sent prompt, a completed reply, or the reply still streaming.
    struct Turn: Equatable {
        let role: OpenAIChatClient.Message.Role
        let text: String
        var streaming = false
    }

    /// What the transcript shows, in order: the finished turns, then the prompt in flight and its
    /// partial reply (`streaming`, empty until the first text arrives).
    var transcript: [Turn] {
        var turns = messages.map { Turn(role: $0.role, text: $0.content) }
        if let pendingPrompt {
            turns.append(Turn(role: .user, text: pendingPrompt))
            turns.append(Turn(role: .assistant, text: partialReply, streaming: true))
        }
        return turns
    }

    var canSend: Bool {
        pendingPrompt == nil && proposal == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send(_ connection: ChattaSettings.OpenAICompatible?, workspace: LocalConfigureWorkspace? = nil) {
        guard canSend, let connection else { return }
        let prompt = draft
        let user = OpenAIChatClient.Message(role: .user, content: prompt)
        do {
            let endpoint = try OpenAIChatEndpoint(connection.baseURL)
            if workspace != nil && !endpoint.isLocal { throw OpenAIChatError.localEndpointRequired }
            let key = try credentials.key(for: endpoint)
            let conversation = messages + [user]
            // Built before the prompt leaves the composer: it checks the model and key for both paths.
            let urlRequest = try OpenAIChatClient.request(
                endpoint: endpoint, model: connection.model, key: key, messages: conversation
            )
            history.record(prompt)
            draft = ""
            error = nil
            pendingPrompt = prompt
            let urlSession = urlSession
            request = Task { [weak self] in
                do {
                    let reply: String
                    if let workspace {
                        let result = try await workspace.run(history: conversation) { messages, tools, timeout in
                            try await OpenAIChatClient.completeWithTools(
                                endpoint: endpoint, model: connection.model, key: key,
                                messages: messages, tools: tools, timeout: timeout, using: urlSession
                            )
                        }
                        try Task.checkCancellation()
                        self?.proposal = result.proposal
                        reply = result.text
                    } else {
                        reply = try await OpenAIChatClient.complete(urlRequest, using: urlSession) { delta in
                            guard !Task.isCancelled else { return }
                            self?.partialReply += delta
                        }
                    }
                    try Task.checkCancellation()
                    self?.messages += [user, .init(role: .assistant, content: reply)]
                    self?.finish()
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    if self.draft.isEmpty { self.draft = prompt }
                    self.error = OpenAIChatError.diagnostic(for: error, endpoint: endpoint)
                    self.finish()
                }
            }
        } catch {
            self.error = (error as? OpenAIChatError)?.errorDescription
                ?? (error as? KeychainError)?.errorDescription
                ?? "Could not prepare the chat request."
        }
    }

    /// ↑ in the composer: the previous sent prompt, only from an empty draft. False: ↑ moves the caret.
    @discardableResult
    func recallPreviousPrompt() -> Bool {
        guard let text = history.recallPrevious(draft: draft) else { return false }
        draft = text
        return true
    }

    /// ↓ in the composer: the next prompt, and past the newest one the draft ↑ put aside.
    @discardableResult
    func recallNextPrompt() -> Bool {
        guard let text = history.recallNext() else { return false }
        draft = text
        return true
    }

    /// Waits for the reply in flight (tests).
    func waitForReply() async {
        await request?.value
    }

    func stop() {
        request?.cancel()
        if draft.isEmpty, let pendingPrompt { draft = pendingPrompt }
        finish()
    }

    func reset() {
        stop()
        messages = []
        proposal = nil
        draft = ""
        error = nil
        history.endRecall()
    }

    func requestComposerFocus() { focusRequest += 1 }

    func discardProposal() {
        guard let proposal else { return }
        messages.append(.init(role: .user, content: "I discarded the proposed change to \(proposal.path)."))
        self.proposal = nil
        error = nil
    }

    func applyProposal(in workspace: LocalConfigureWorkspace) {
        guard let proposal else { return }
        do {
            try workspace.apply(proposal)
            messages.append(.init(role: .user, content: "I applied the proposed change to \(proposal.path)."))
            self.proposal = nil
            error = nil
        } catch {
            self.error = LocalConfigureWorkspace.message(for: error) ?? "Ting could not save the proposed change."
        }
    }

    private func finish() {
        request = nil
        pendingPrompt = nil
        partialReply = ""
    }
}
