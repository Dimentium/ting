// Chatta: general chat and Ting's ACP configuration workspace.
import AppKit
import BobukCore
import BobukSystem
import BobukUI
import Observation
import SwiftUI
import TingCore

@MainActor
@Observable
final class ChattaController: NSObject, NSWindowDelegate {
    var mode: ChattaMode = .chat
    var selectedAgent: ACPAgentPreset
    var sandboxed = true
    var allowToolsPermanently = false
    /// From `chatta.textScale`; ⌘+ / ⌘− / ⌘0 change it here at once and save it through `onTextScale`.
    var textScale = ChatTextScale.standard
    var sendKey = ChatSendKey.commandReturn
    @ObservationIgnored private let onTextScale: ((Double) -> Void)?
    var toolsOverrideForSession: Bool? = nil
    private(set) var chatProvider: ChattaSettings.ChatProvider = .acp
    private(set) var openAIConnection: ChattaSettings.OpenAICompatible?
    private(set) var useLocalModelForConfigure = false
    private var microAppsTimeLimit = MicroAppChecker.maxTimeLimit
    /// Chat mode over an OpenAI-compatible API, and Configure Ting with a Local API model
    /// (Configure Ting defaults to ACP; micro-apps stay on ACP).
    let openAIChat: OpenAIChatSession

    var usesOpenAIChat: Bool {
        mode == .chat ? chatProvider == .openAICompatible : useLocalModelForConfigure
    }

    var hasLocalModel: Bool {
        guard let openAIConnection, let endpoint = try? OpenAIChatEndpoint(openAIConnection.baseURL) else { return false }
        return endpoint.isLocal
    }

    var localWorkspace: LocalConfigureWorkspace? {
        guard mode == .configure, useLocalModelForConfigure else { return nil }
        return LocalConfigureWorkspace(configURL: configURL, microAppsURL: microAppsFolderURL(), maxTimeLimit: microAppsTimeLimit)
    }

    var effectiveAllowTools: Bool {
        toolsOverrideForSession ?? allowToolsPermanently
    }

    @ObservationIgnored private let theme: ThemeStore
    @ObservationIgnored private let presentsWindow: Bool
    @ObservationIgnored private let configURL: URL
    @ObservationIgnored private let microAppsFolderURL: () -> URL
    @ObservationIgnored private let setupPromptProvider: () -> String
    @ObservationIgnored private let resourcesDirectory: () -> URL?
    @ObservationIgnored let openSettings: () -> Void
    @ObservationIgnored private let onAllowToolsPermanently: (() -> Void)?
    @ObservationIgnored private let customClientFactory: ((ChattaMode, ACPAgentPreset, Bool, ACPAccessPolicy) throws -> ACPClient)?
    @ObservationIgnored let preferences: AgentChatPreferences

    @ObservationIgnored private var window: ChromeWindow?
    @ObservationIgnored private var nextSetupPrompt: String?
    @ObservationIgnored private var injectedSetupPrompt = false
    @ObservationIgnored private var configuredAgentID: String?
    @ObservationIgnored private var configuredModel: String?
    @ObservationIgnored private var configuredEffort: String?
    @ObservationIgnored private var isSwitchingProgrammatically = false

    @ObservationIgnored private(set) lazy var session: AgentChatSession = AgentChatSession(
        makeClient: { [weak self] in
            guard let self else { throw ACPError.disconnected }
            self.injectedSetupPrompt = false
            let access = self.currentAccessPolicy()
            if let custom = self.customClientFactory {
                return try custom(self.mode, self.selectedAgent, self.sandboxed, access)
            }
            return try self.makeDefaultClient(access: access)
        },
        preparePrompt: { [weak self] text in
            guard let self else { return text }
            let first = !self.injectedSetupPrompt || self.nextSetupPrompt != nil
            let prepared = ChattaPrompt.prepare(
                userMessage: text,
                mode: self.mode,
                isFirstMessage: first,
                setupPrompt: { self.nextSetupPrompt ?? self.setupPromptProvider() }
            )
            if self.mode == .configure && first {
                self.injectedSetupPrompt = true
                self.nextSetupPrompt = nil
            }
            return prepared
        },
        missingModelsMessage: "The agent did not return any models. Check your connection, then reconnect.",
        requiresModelCatalog: { [weak self] in
            self?.selectedAgent.requiresModelCatalog ?? false
        },
        idleTimeout: ChattaSettings().idleTimeout,
        onToolAccessChoice: { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .allowAlways:
                self.allowToolsPermanently = true
                self.toolsOverrideForSession = nil
                self.onAllowToolsPermanently?()
            case .allowForSession:
                self.toolsOverrideForSession = true
            case .deny:
                break
            }
        }
    )

    var configDirectory: URL { configURL.deletingLastPathComponent() }
    var isVisible: Bool { window?.isVisible ?? false }

    init(
        theme: ThemeStore,
        configURL: URL,
        microAppsFolderURL: @escaping () -> URL,
        presentsWindow: Bool = true,
        setupPromptProvider: @escaping () -> String = { AgentPromptSource.text() },
        resourcesDirectory: (() -> URL?)? = nil,
        openSettings: (() -> Void)? = nil,
        onAllowToolsPermanently: (() -> Void)? = nil,
        onTextScale: ((Double) -> Void)? = nil,
        preferences: AgentChatPreferences? = nil,
        installedAgents: (() -> [ACPAgentPreset])? = nil,
        customClientFactory: ((ChattaMode, ACPAgentPreset, Bool, ACPAccessPolicy) throws -> ACPClient)? = nil,
        openAIChat: OpenAIChatSession? = nil
    ) {
        // Without a window (tests) API keys stay in memory, never in the Keychain.
        self.openAIChat = openAIChat
            ?? OpenAIChatSession(credentials: presentsWindow ? OpenAIChatKeychain() : OpenAIChatMemoryCredentials())
        self.theme = theme
        self.presentsWindow = presentsWindow
        self.configURL = configURL
        self.microAppsFolderURL = microAppsFolderURL
        self.setupPromptProvider = setupPromptProvider
        self.resourcesDirectory = resourcesDirectory ?? {
            AgentPromptSource.formatDocument(bundle: .main)
                .map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        }
        self.openSettings = openSettings ?? { SettingsOpener.open(page: .chatta) }
        self.onAllowToolsPermanently = onAllowToolsPermanently
        self.onTextScale = onTextScale
        self.customClientFactory = customClientFactory
        let detected = installedAgents?() ?? ACPAgentPreset.detectInstalled().map(\.preset)
        let defaultAgent = ChattaPrompt.resolveAgent(configuredID: nil, installed: detected)
        let resolvedPreferences: AgentChatPreferences = if let preferences {
            preferences
        } else {
            AgentChatPreferences(
                defaults: presentsWindow
                    ? .standard
                    : (UserDefaults(suiteName: "io.bobuk.ting.chatta.ephemeral." + UUID().uuidString) ?? .standard),
                keys: .init(agentID: "tingChattaAgentID", model: "tingChattaModel", effort: "tingChattaEffort"),
                agents: ACPAgentPreset.all,
                defaultAgent: defaultAgent
            )
        }
        self.preferences = resolvedPreferences
        if detected.isEmpty || detected.contains(resolvedPreferences.agent) {
            self.selectedAgent = resolvedPreferences.agent
        } else {
            self.selectedAgent = defaultAgent
        }
        super.init()
        self.session.initialModel = resolvedPreferences.model
        self.session.initialEffort = resolvedPreferences.effort
    }

    func configure(_ settings: ChattaSettings, microAppsTimeLimit: Int = MicroAppChecker.maxTimeLimit) {
        self.microAppsTimeLimit = microAppsTimeLimit
        let providerChanged = chatProvider != settings.chatProvider
        if providerChanged || openAIConnection != settings.openAICompatible {
            openAIChat.reset()
        }
        chatProvider = settings.chatProvider
        openAIConnection = settings.openAICompatible
        if providerChanged && mode == .chat {
            session.disconnect()
            toolsOverrideForSession = nil
        }
        session.idleTimeout = settings.idleTimeout
        if textScale != settings.textScale { textScale = settings.textScale }
        if sendKey != settings.sendKey { sendKey = settings.sendKey }
        configuredModel = settings.model
        configuredEffort = settings.effort
        session.initialModel = settings.model ?? preferences.model
        session.initialEffort = settings.effort ?? preferences.effort
        let toolsChanged = allowToolsPermanently != settings.allowTools
        allowToolsPermanently = settings.allowTools
        if toolsChanged {
            toolsOverrideForSession = nil
            if mode == .chat && !usesOpenAIChat && session.phase == .ready && session.messages.isEmpty {
                session.reconnectKeepingTranscript()
            }
        }
        if settings.agent != configuredAgentID {
            configuredAgentID = settings.agent
            if session.phase == .disconnected && session.messages.isEmpty {
                let installed = ACPAgentPreset.detectInstalled().map(\.preset)
                isSwitchingProgrammatically = true
                if let explicit = settings.agent {
                    selectedAgent = ChattaPrompt.resolveAgent(configuredID: explicit, installed: installed)
                } else if installed.isEmpty || installed.contains(preferences.agent) {
                    selectedAgent = preferences.agent
                } else {
                    selectedAgent = ChattaPrompt.resolveAgent(configuredID: nil, installed: installed)
                }
                isSwitchingProgrammatically = false
            }
        }
        if providerChanged && mode == .chat && isVisible && !usesOpenAIChat { session.connect() }
        if useLocalModelForConfigure && !hasLocalModel {
            if mode == .configure {
                selectLocalConfigureModel(false)
            } else {
                useLocalModelForConfigure = false
            }
        }
    }

    func recordPreferences() {
        preferences.record(from: session)
        session.initialModel = configuredModel ?? preferences.model
        session.initialEffort = configuredEffort ?? preferences.effort
    }

    /// Opens the Chatta window (optionally switching mode) and auto-connects when disconnected.
    func open(mode requestedMode: ChattaMode? = nil, autoConnect: Bool = true, setupPrompt: String? = nil) {
        if let requestedMode, requestedMode != mode {
            setMode(requestedMode, reconnect: false)
        }
        if requestedMode == .configure { nextSetupPrompt = setupPrompt }
        if presentsWindow {
            let win = ensureWindow()
            AppActivation.activate()
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
            requestComposerFocus()
            DispatchQueue.main.async { [weak self, weak win] in
                guard let self, let win, win.isVisible else { return }
                if !NSApp.isActive || !win.isKeyWindow {
                    AppActivation.activate()
                    win.makeKeyAndOrderFront(nil)
                }
                self.requestComposerFocus()
            }
        }
        guard !usesOpenAIChat else { return }
        if autoConnect && session.phase == .disconnected {
            session.connect()
        } else if session.phase == .ready {
            session.noteActivity()
        }
    }

    /// Toggles visibility of the Chatta window from a global hotkey.
    func toggle() {
        if let win = window, win.isVisible && win.isKeyWindow {
            win.orderOut(nil)
        } else {
            open()
        }
    }

    /// Switches between Chat (text-only / optional tools) and Configure Ting (config workspace).
    func setMode(_ next: ChattaMode, reconnect: Bool = true) {
        guard next != mode else { return }
        if usesOpenAIChat { openAIChat.reset() }
        if session.phase != .disconnected || !session.messages.isEmpty {
            session.disconnect()
        }
        mode = next
        nextSetupPrompt = nil
        toolsOverrideForSession = nil
        injectedSetupPrompt = false
        if reconnect && !usesOpenAIChat && (presentsWindow || customClientFactory != nil) {
            session.connect()
        }
        if presentsWindow { requestComposerFocus() }
    }

    /// Starts a clean session in the current mode.
    /// ⌘+ / ⌘− (`steps` 1 or -1); ⌘0 (`nil`) returns to 100%.
    func zoom(by steps: Int?) {
        let next = steps.map { ChatTextScale.stepped(textScale, by: $0) } ?? ChatTextScale.standard
        guard next != textScale else { return }
        textScale = next
        onTextScale?(next)
    }

    func newChat() {
        nextSetupPrompt = nil
        if usesOpenAIChat {
            openAIChat.reset()
            if presentsWindow { requestComposerFocus() }
            return
        }
        session.disconnect()
        toolsOverrideForSession = nil
        injectedSetupPrompt = false
        if presentsWindow || customClientFactory != nil {
            session.connect()
        }
        if presentsWindow { session.requestComposerFocus() }
    }

    func selectLocalConfigureModel(_ useLocal: Bool) {
        guard mode == .configure, useLocalModelForConfigure != useLocal, !useLocal || hasLocalModel else { return }
        session.disconnect()
        openAIChat.reset()
        useLocalModelForConfigure = useLocal
        injectedSetupPrompt = false
        if !useLocal && (presentsWindow || customClientFactory != nil) { session.connect() }
        if presentsWindow { requestComposerFocus() }
    }

    private func requestComposerFocus() {
        if usesOpenAIChat {
            openAIChat.requestComposerFocus()
        } else {
            session.requestComposerFocus()
        }
    }

    /// Toggles agent tools for the current Chat session and reconnects if active.
    func toggleChatTools() {
        guard mode == .chat, !usesOpenAIChat else { return }
        guard session.phase == .ready || session.phase == .disconnected else { return }
        let next = !effectiveAllowTools
        toolsOverrideForSession = (next == allowToolsPermanently) ? nil : next
        if session.phase == .ready {
            session.reconnectKeepingTranscript()
        }
    }

    /// Called by the view when the user picks a different agent from the composer menu.
    func agentSelectionChanged() {
        guard !isSwitchingProgrammatically else { return }
        preferences.agent = selectedAgent
        session.initialModel = configuredModel ?? preferences.model
        session.initialEffort = configuredEffort ?? preferences.effort
        injectedSetupPrompt = false
        if customClientFactory == nil, case .needsACPAdapter = selectedAgent.detectAvailability() {
            return
        }
        if !usesOpenAIChat && (isVisible || customClientFactory != nil) && session.phase == .disconnected {
            session.connect()
        }
    }

    func shutdown() async {
        openAIChat.reset()
        preferences.record(from: session)
        await session.shutdown()
    }

    // MARK: - Window

    /// Builds the window without putting it on screen (for layout tests).
    func prepareWindow() -> ChromeWindow {
        ensureWindow()
    }

    private static let frameAutosaveName = "io.bobuk.ting.chatta"
    private static let defaultBodySize = NSSize(width: 520, height: 600)
    private static let minimumBodySize = NSSize(width: 400, height: 420)

    private func ensureWindow() -> ChromeWindow {
        if let window { return window }
        let newChatButton = StripButton(glyph: .plus, label: "New chat · ⌘N") { [weak self] _ in
            self?.newChat()
        }
        let size = ChromeMetrics.windowSize(forBody: Self.defaultBodySize)
        let win = ChromeWindow(
            contentRect: NSRect(origin: .zero, size: size),
            theme: theme,
            trailing: [newChatButton],
            resizable: true,
            showsTitle: true
        )
        win.title = "Chatta"
        win.contentMinSize = ChromeMetrics.windowSize(forBody: Self.minimumBodySize)
        win.isReleasedWhenClosed = false
        win.delegate = self
        let hosting = win.setContent(ChattaView(controller: self, theme: theme, onSettings: openSettings))
        // Keep SwiftUI layout updates (mode/agent switches, error banners, transcript growth)
        // from pushing Auto Layout size constraints into the NSWindow frame.
        hosting.sizingOptions = []
        if !win.setFrameUsingName(Self.frameAutosaveName) {
            win.center()
        } else if let screen = win.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if win.frame.height > visible.height + 1 || win.frame.width > visible.width + 1 {
                win.setContentSize(size)
                win.center()
            } else {
                win.setFrame(win.constrainFrameRect(win.frame, to: screen), display: false)
            }
        }
        win.setFrameAutosaveName(Self.frameAutosaveName)
        window = win
        return win
    }

    /// Closing hides the window while keeping the session alive until idleTimeout or Quit.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        preferences.record(from: session)
        sender.orderOut(nil)
        return false
    }

    // MARK: - ACP Launch

    private func currentAccessPolicy() -> ACPAccessPolicy {
        switch mode {
        case .chat:
            return effectiveAllowTools ? .tools(autoApproveTools: true) : .textOnly
        case .configure:
            let dir = configDirectory
            let additional = ChattaPrompt.configureAdditionalRoots(
                configDirectory: dir,
                microAppsFolder: microAppsFolderURL(),
                resourcesDirectory: resourcesDirectory()
            )
            return .workspace(allowWrite: true, autoApproveTools: true, additionalRoots: additional)
        }
    }

    private func makeDefaultClient(access: ACPAccessPolicy) throws -> ACPClient {
        let directory: URL
        switch mode {
        case .chat:
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("io.bobuk.ting.chatta", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            directory = scratch
        case .configure:
            let dir = configDirectory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            directory = dir
        }
        let launch = try selectedAgent.launch(
            in: directory,
            sandboxed: sandboxed,
            access: access,
            clientName: "ting"
        )
        return ACPClient(launch: launch)
    }
}
