import TingRuntime
// App state shared by the status menu, Welcome and Settings. Views read it and call its methods;
// file IO, hotkeys and actions live in the services it owns.
import AppKit
import Observation
import SwiftUI
import TingCore
import TingWidga
import BobukSystem
import BobukUI

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    /// The last good config.
    private(set) var config = Config()
    /// Why the config file could not be read or written; the last good config stays in use.
    private(set) var configError: String?
    private(set) var issues: [ConfigIssue] = []
    private(set) var hotkeyStatus: HotkeyService.Status = .inactive
    private(set) var alternateLeaderStatus: HotkeyService.Status = .inactive
    @ObservationIgnored private var assignments = HotkeyAssignments(Config())
    private(set) var launchaHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var clipbawdHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var chattaHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var emojjaHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var poppaHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var scheduleHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var windowSwitchHotkeyStatus: HotkeyService.Status = .inactive
    private(set) var windowHotkeyStatuses: [WindowCommand: HotkeyService.Status] = [:]
    /// The status of each registered layout hotkey, by `WindowLayout.key` of the layout name.
    private(set) var layoutHotkeyStatuses: [String: HotkeyService.Status] = [:]
    private(set) var loginItemError: String?
    /// Every file of the micro-apps folder, good and broken, by file name.
    private(set) var microApps: [MicroAppEntry] = []
    /// Valid and invalid widget files plus the current layout, loaded without executing sources.
    private(set) var widgaCatalog: WidgetCatalog?
    /// Advances when widget definitions, layout or their micro-app dependencies are reloaded.
    private(set) var widgaRevision = 0
    var widgaStates: [String: WidgetRuntimeState] = [:]
    var widgaStopped = false
    @ObservationIgnored var retryWidget: (String) -> Void = { _ in }
    private(set) var microApprovals = MicroAppApprovals()
    /// Session-only layout editing mode. Dragging is disabled by default and is never persisted.
    private(set) var widgaEditing = false
    /// Problems of the micro-app files, by file name, then by line.
    private(set) var microAppIssues: [MicroAppIssue] = []
    /// Micro-app hotkeys macOS refused, such as a key another app holds, by micro-app id.
    private(set) var microHotkeyProblems: [String: String] = [:]
    /// Quicklink hotkeys macOS refused, by hotkey.
    private(set) var quicklinkHotkeyProblems: [Hotkey: String] = [:]
    /// Session-only: the leader is off while paused.
    var isPaused = false {
        didSet { applyHotkey() }
    }
    /// All hotkeys are off while a new one is recorded, so an existing shortcut can be captured.
    private(set) var isRecordingHotkey = false
    /// launcha may search Desktop, Documents and Downloads. Stored apart from the config.
    var protectedFoldersAllowed: Bool { launchaModel.protectedFolders == .allowed }
    /// launcha may search iCloud Drive. Off by default, stored apart from the config.
    var iCloudDriveAllowed: Bool { launchaModel.searchesICloudDrive }
    var launchaConsentError: String? { launchaModel.consentError }

    @ObservationIgnored let theme: ThemeStore
    @ObservationIgnored private let presentsWindows: Bool
    @ObservationIgnored private var syncingTheme = false
    @ObservationIgnored nonisolated(unsafe) private var themeObserver: NSObjectProtocol?
    @ObservationIgnored let store: ConfigStore
    @ObservationIgnored private(set) lazy var microStore = MicroAppStore(configURL: store.url)
    @ObservationIgnored private(set) lazy var widgaStore = WidgaStore(configURL: store.url)
    @ObservationIgnored private let hotkeys: HotkeyService
    /// Makes the extended key reader when the option turns on (`HIDKeyMonitor`; nil in tests).
    @ObservationIgnored private let makeExtendedKeys: () -> ExtendedKeySource?
    @ObservationIgnored private var extendedKeySource: ExtendedKeySource?
    /// The recorder that takes extended keys no hotkey took; the last one to start wins.
    @ObservationIgnored private var extendedKeyListener: (owner: ObjectIdentifier, handler: (ExtendedKeyEvent) -> Void)?
    @ObservationIgnored private var activeAppShortcuts: [AppShortcut] = []
    @ObservationIgnored private var activeMicroShortcuts: [MicroShortcut] = []
    @ObservationIgnored private var activeWindowShortcuts: [WindowShortcut] = []
    @ObservationIgnored private var activeLayouts: [WindowLayout] = []
    @ObservationIgnored private var activeQuicklinks: [Quicklink] = []
    @ObservationIgnored let leader: LeaderController
    @ObservationIgnored private let runner: ActionRunner
    @ObservationIgnored private let windowManager: WindowManaging
    /// Captures and restores saved window layouts.
    @ObservationIgnored let windowLayouts: WindowLayoutService
    /// Every toast: the ordinary notifications and the capsule of a `running_panel: toast` micro-app run.
    @ObservationIgnored private let toast: AppToasts
    @ObservationIgnored private let launchaModel: LaunchaModel
    @ObservationIgnored let launcha: LaunchaController
    @ObservationIgnored let lowkey: LowkeyIntegration
    /// The clipboard history of this session.
    @ObservationIgnored let clipbawd: ClipbawdHistory
    @ObservationIgnored let clipbawdPanel: ClipbawdController
    @ObservationIgnored let schedule: ScheduleController
    /// The emoji and symbols picker.
    @ObservationIgnored let emojja: EmojjaController
    /// Confetti over the screens.
    @ObservationIgnored let poppa: PoppaShow
    /// Switch Window: the open windows of other apps.
    @ObservationIgnored let windowSwitch: WindowSwitchController
    @ObservationIgnored private(set) lazy var chatta = ChattaController(
        theme: theme,
        configURL: store.url,
        microAppsFolderURL: { [weak self] in self?.microStore.folderURL ?? MicroAppStore.folderURL(configURL: ConfigStore.defaultURL()) },
        presentsWindow: presentsWindows,
        setupPromptProvider: { [weak self] in self?.agentPrompt ?? AgentPromptSource.text() },
        openSettings: { [weak self] in self?.openSettingsFromLauncher(page: .chatta) },
        onAllowToolsPermanently: { [weak self] in self?.update { $0.chatta.allowTools = true } },
        onTextScale: { [weak self] scale in self?.update { $0.chatta.textScale = scale } },
        openAIChat: openAIChatSession
    )
    /// The direct API chat of Chatta, with its credential store (tests inject theirs).
    @ObservationIgnored private let openAIChatSession: OpenAIChatSession?
    /// Shows the Settings window; tests replace it so they never activate the app.
    @ObservationIgnored var settingsOpener: () -> Void = { SettingsOpener.open() }
    @ObservationIgnored var settingsPageOpener: (SettingsPage) -> Void = { SettingsOpener.open(page: $0) }
    /// True while the gear menu tracks: the launchers stay open but take no keys or hotkeys.
    @ObservationIgnored private(set) var isMenuTracking = false
    /// The one open micro-app flow: approval, working state and result.
    @ObservationIgnored private let microFlow: MicroAppFlowController
    /// The Accessibility window, and whether Ting may use Accessibility.
    @ObservationIgnored let accessibility: AccessibilityWindowController
    /// Held-key guard for the launcha hotkey: a repeat while held never toggles twice.
    @ObservationIgnored private var launchaKey = LeaderDoubleTap(isEnabled: false)
    @ObservationIgnored private var clipbawdKey = LeaderDoubleTap(isEnabled: false)
    @ObservationIgnored private var chattaKey = LeaderDoubleTap(isEnabled: false)
    /// Wake, unlock and screen changes: a repair of hotkeys and launcher panels.
    @ObservationIgnored private let wakeRepair = WakeRepairMonitor()
    /// Sleep, wake, locks and screen changes, for the log.
    @ObservationIgnored private let systemEvents = SystemEventMonitor()
    @ObservationIgnored private var emojjaKey = LeaderDoubleTap(isEnabled: false)
    @ObservationIgnored private var scheduleKey = LeaderDoubleTap(isEnabled: false)
    @ObservationIgnored private var windowSwitchKey = LeaderDoubleTap(isEnabled: false)
    @ObservationIgnored private lazy var recordingGate = HotkeyRecordingGate { [weak self] in self?.setRecordingHotkey($0) }
    @ObservationIgnored private let sound = SoundPlayer()

    /// `presentsWindows` false: the launchers keep their state but show no window (tests).
    /// `openWindows`, `layoutService` and `accessibilityCheck` replace the windows of this Mac and
    /// the Accessibility permission (tests); without windows, tests get no window list at all and
    /// layouts neither read nor move windows. `toastPresenter` and `microAppFlow` keep toasts and
    /// micro-app runs off screen and away from the person's approvals (tests).
    init(presentsWindows: Bool = true, store: ConfigStore? = nil, hotkeys: HotkeyService? = nil,
         clipbawd: ClipbawdHistory? = nil, theme: ThemeStore? = nil, windowManager: WindowManaging? = nil,
         scheduleService: (any ScheduleServing)? = nil, extendedKeys: (() -> ExtendedKeySource?)? = nil,
         openWindows: OpenWindowsSource? = nil, accessibilityCheck: (() -> Bool)? = nil,
         layoutService: WindowLayoutService? = nil, openAIChat: OpenAIChatSession? = nil, poppa: PoppaShow? = nil,
         toastPresenter: ToastPresenting? = nil, microAppFlow: MicroAppFlowController? = nil) {
        self.presentsWindows = presentsWindows
        openAIChatSession = openAIChat
        // Tests (no windows) never read the keyboards or ask for Input Monitoring.
        makeExtendedKeys = extendedKeys ?? (presentsWindows ? { HIDKeyMonitor() } : { nil })
        self.windowManager = windowManager ?? WindowManager()
        windowLayouts = layoutService
            ?? WindowLayoutService(system: presentsWindows ? MacWindowLayoutSystem() : NoWindowLayoutSystem())
        let accessCheck = accessibilityCheck ?? { AccessibilityPermission.isTrusted }
        let access = AccessibilityAccess(check: accessCheck)
        self.accessibility = AccessibilityWindowController(access: access, presentsWindow: presentsWindows)
        // Tests (no windows) never read the person's windows.
        let windowSource = openWindows ?? (presentsWindows ? SystemOpenWindows() : NoOpenWindows())
        windowSwitch = WindowSwitchController(source: windowSource, access: access, presentsWindow: presentsWindows)
        if let theme {
            self.theme = theme
        } else if presentsWindows {
            self.theme = .ting
        } else {
            let suite = UserDefaults(suiteName: "io.bobuk.ting.tests.theme." + UUID().uuidString) ?? .standard
            self.theme = ThemeStore(defaults: suite, keys: ThemeStore.tingKeys,
                                    defaultAppearance: .dark, defaultPreset: .amber,
                                    appliesToApplication: false)
        }
        self.toast = AppToasts(presenter: toastPresenter ?? ToastController(theme: self.theme, mark: AnyView(TingMark(size: 12))))
        self.microFlow = microAppFlow ?? MicroAppFlowController()
        self.store = store ?? ConfigStore()
        let environment = store.map { ["TING_CONFIG": $0.url.path] } ?? ProcessInfo.processInfo.environment
        // Tests (no windows) never watch the person's clipboard.
        self.clipbawd = clipbawd ?? ClipbawdHistory(pasteboard: presentsWindows ? .general
            : NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString)),
            directory: presentsWindows ? ClipHistoryDisk.defaultDirectory(environment: environment) : nil)
        clipbawdPanel = ClipbawdController(history: self.clipbawd, presentsWindow: presentsWindows)
        // Tests (no windows) keep the recently used in memory only.
        emojja = EmojjaController(presentsWindow: presentsWindows,
                                  recentsURL: presentsWindows ? AppPaths.ting(environment: environment).dataFile("emojja-recent.json") : nil)
        self.poppa = poppa ?? PoppaShow(presentsWindow: presentsWindows)
        let previewSchedule = scheduleService == nil && presentsWindows ? SchedulePreview.service() : nil
        let resolvedScheduleService = scheduleService ?? previewSchedule
            ?? (presentsWindows ? EventKitScheduleService() : ScheduleUnavailableService())
        schedule = ScheduleController(model: ScheduleModel(service: resolvedScheduleService), presentsWindow: presentsWindows,
                                      canOpenAppURL: previewSchedule == nil ? nil : { _ in false },
                                      openURL: previewSchedule == nil ? nil : SchedulePreview.simulateOpen)
        self.hotkeys = hotkeys ?? HotkeyService()
        leader = LeaderController(presentsWindow: presentsWindows)
        let runner = ActionRunner()
        self.runner = runner
        let lowkey = presentsWindows ? LowkeyIntegration() : LowkeyIntegration(locate: { nil })
        self.lowkey = lowkey
        // Tests (no windows) never list the person's shortcuts.
        let listShortcuts: @Sendable () async -> [AppleShortcut]
        if presentsWindows { listShortcuts = { await AppleShortcuts.list() } } else { listShortcuts = { [] } }
        launchaModel = LaunchaModel(opener: runner,
            historyStore: LaunchaHistoryStore(url: LaunchaHistoryStore.defaultURL(environment: environment)),
            consent: LaunchaConsentStore(url: LaunchaConsentStore.defaultURL(environment: environment)),
            usageStore: LaunchaHistoryStore(url: LaunchaHistoryStore.usageURL(environment: environment)),
            lowkeySites: { lowkey.refresh(); return lowkey.sites },
            shortcuts: listShortcuts,
            // Tests (no windows) never read the person's running apps.
            runningAppIDs: presentsWindows ? { LaunchaModel.runningAppIDs() } : { LaunchaRunningApps() },
            windows: windowSource, windowsAccess: accessCheck)
        launcha = LaunchaController(model: launchaModel, presentsWindow: presentsWindows)
        launchaModel.onToggleWidget = { [weak self] id in self?.toggleWidget(id) }
        launcha.onBeginShortcutRecording = { [weak self] owner in self?.beginHotkeyRecording(owner) }
        launcha.onEndShortcutRecording = { [weak self] owner in self?.endHotkeyRecording(owner) }
        launcha.onSaveShortcut = { [weak self] row, hotkey in
            guard let self else { throw CancellationError() }
            try self.setLaunchaShortcut(for: row, hotkey: hotkey)
        }
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeStore.didChangeNotification, object: self.theme, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncConfigFromTheme() }
        }
        launchaModel.onOpenWindowSwitch = { [weak self] in self?.openWindowSwitch() }
        windowSwitch.onRequestAccess = { [weak self] in self?.accessibility.show() }
        windowSwitch.onOpenSettings = { [weak self] in self?.openSettingsFromLauncher(page: .windows) }
        windowLayouts.onToast = { [weak self] message in self?.toast.show(message, kind: .warning) }
        windowLayouts.onAccessibilityNeeded = { [weak self] in self?.accessibility.show() }
        // ⌘+ / ⌘− / ⌘0 in a panel save `textScale`; tests (no windows) never share the hook.
        if presentsWindows {
            PanelTextScale.save = { [weak self] scale in self?.update { $0.textScale = scale } }
        }
    }

    deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
    }

    private func syncConfigFromTheme() {
        guard !syncingTheme else { return }
        let nextAppearance = Appearance(theme.appearance)
        let nextPalette = theme.palette
        guard config.appearance != nextAppearance || config.theme != nextPalette else { return }
        update {
            $0.appearance = nextAppearance
            $0.theme = nextPalette
        }
    }

    var leaderDisplay: String { config.leaders.isEmpty ? "Not set" : config.leaderDisplay }
    var isLeaderActive: Bool { (hotkeyStatus == .active || alternateLeaderStatus == .active) && !isPaused }

    var hotkeyProblem: String? {
        leaderProblem(alternate: false) ?? leaderProblem(alternate: true)
    }

    func leaderProblem(alternate: Bool) -> String? {
        let kind: ConfigIssue.Kind = alternate ? .invalidAlternateLeader : .invalidLeader
        if let issue = issues.first(where: { $0.kind == kind }) { return issue.message }
        if case .failed(let reason) = alternate ? alternateLeaderStatus : hotkeyStatus { return reason }
        return nil
    }

    /// The menu-bar item shows its problem mark.
    var needsAttention: Bool {
        configError != nil || hotkeyProblem != nil || launchaHotkeyProblem != nil || clipbawdHotkeyProblem != nil
            || chattaHotkeyProblem != nil || emojjaHotkeyProblem != nil || poppaHotkeyProblem != nil || windowSwitchHotkeyProblem != nil
            || scheduleHotkeyProblem != nil || !microAppIssues.isEmpty
            || !launcha.chrome.appShortcutProblems.isEmpty || !microHotkeyProblems.isEmpty || !quicklinkHotkeyProblems.isEmpty
            || windowHotkeyStatuses.values.contains { if case .failed = $0 { true } else { false } }
            || layoutHotkeyStatuses.values.contains { if case .failed = $0 { true } else { false } }
            || issues.contains { $0.kind == .appHotkey || $0.kind == .microHotkey || $0.kind == .windowHotkey || $0.kind == .quicklinkHotkey
                || $0.kind == .layoutHotkey || $0.kind == .layoutName || $0.kind == .unknownLayout }
    }

    /// Why a window command's hotkey does not work: invalid, reserved, duplicate or taken by another app.
    func windowHotkeyProblem(_ command: WindowCommand) -> String? {
        if let problem = assignments.windowProblems[command] { return problem }
        if case .failed(let reason) = windowHotkeyStatuses[command] { return reason }
        return nil
    }

    /// Why a layout's hotkey does not work: invalid, reserved, taken by a window command or another app.
    func layoutHotkeyProblem(_ name: String) -> String? {
        let key = WindowLayout.key(name)
        if let problem = assignments.layoutProblems[key] { return problem }
        if case .failed(let reason) = layoutHotkeyStatuses[key] { return reason }
        return nil
    }

    var launchaHotkeyDisplay: String { config.launcha.hotkey?.display ?? "Not set" }

    /// Why the launcha hotkey does not work: invalid, the same as the leader, or taken.
    var launchaHotkeyProblem: String? {
        if let issue = issues.first(where: { $0.kind == .invalidLaunchaHotkey || $0.kind == .launchaHotkeyConflict }) {
            return issue.message
        }
        switch launchaHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    /// Why the clipbawd hotkey does not work: invalid, the same as another Ting key, or taken.
    var clipbawdHotkeyProblem: String? {
        guard config.clipbawd.enabled else { return nil }
        if let issue = issues.first(where: { $0.kind == .invalidClipbawdHotkey || $0.kind == .clipbawdHotkeyConflict }) {
            return issue.message
        }
        switch clipbawdHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    /// Why the chatta hotkey does not work: invalid, the same as another Ting key, or taken.
    var chattaHotkeyProblem: String? {
        if let issue = issues.first(where: { $0.kind == .invalidChattaHotkey || $0.kind == .chattaHotkeyConflict }) {
            return issue.message
        }
        switch chattaHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    /// Why the emojja hotkey does not work: invalid, the same as another Ting key, or taken.
    var emojjaHotkeyProblem: String? {
        if let issue = issues.first(where: { $0.kind == .invalidEmojjaHotkey || $0.kind == .emojjaHotkeyConflict }) {
            return issue.message
        }
        switch emojjaHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    /// Why the Poppa hotkey does not work: invalid, the same as another Ting key, or taken.
    var poppaHotkeyProblem: String? {
        if let issue = issues.first(where: { $0.kind == .invalidPoppaHotkey || $0.kind == .poppaHotkeyConflict }) {
            return issue.message
        }
        switch poppaHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    /// Why the Switch Window hotkey does not work: invalid, the same as another Ting key, or taken.
    var windowSwitchHotkeyProblem: String? {
        if let issue = issues.first(where: { $0.kind == .invalidWindowSwitchHotkey || $0.kind == .windowSwitchHotkeyConflict }) {
            return issue.message
        }
        switch windowSwitchHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    /// Why the My Schedule hotkey does not work: invalid, the same as another Ting key, or taken.
    var scheduleHotkeyProblem: String? {
        if let issue = issues.first(where: { $0.kind == .invalidScheduleHotkey || $0.kind == .scheduleHotkeyConflict }) {
            return issue.message
        }
        switch scheduleHotkeyStatus {
        case .failed(let reason): return reason
        case .inactive, .active: return nil
        }
    }

    // MARK: Lifecycle

    func start() {
        hotkeys.onStatusChange = { [weak self] slot, status in
            switch slot {
            case .leader: self?.hotkeyStatus = status
            case .alternateLeader: self?.alternateLeaderStatus = status
            case .launcha: self?.launchaHotkeyStatus = status
            case .clipbawd: self?.clipbawdHotkeyStatus = status
            case .chatta: self?.chattaHotkeyStatus = status
            case .emojja: self?.emojjaHotkeyStatus = status
            case .poppa: self?.poppaHotkeyStatus = status
            case .schedule: self?.scheduleHotkeyStatus = status
            case .windowSwitch: self?.windowSwitchHotkeyStatus = status
            case .application: self?.refreshAppShortcutProblems()
            case .micro: self?.refreshMicroShortcutProblems()
            case .window: self?.refreshWindowShortcutProblems()
            case .layout: self?.refreshLayoutShortcutProblems()
            case .quicklink: self?.refreshQuicklinkShortcutProblems()
            }
        }
        hotkeys.onPress = { [weak self] slot, time in self?.hotkeyPressed(slot, at: time) }
        hotkeys.onRelease = { [weak self] slot in self?.hotkeyReleased(slot) }
        hotkeys.onUnclaimedExtendedKey = { [weak self] event in self?.extendedKeyUnclaimed(event) }
        leader.onRun = { [weak self] item in self?.run(item) }
        leader.onDoubleTap = { [weak self] in self?.launcha.open() }
        runner.onPlaySound = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.playSound() }
        }
        leader.onOpenSettings = { [weak self] in self?.openSettingsFromLauncher() }
        leader.onVisibilityChange = { [weak self] open in self?.prepareSound(open) }
        launcha.onVisibilityChange = { [weak self] open in self?.prepareSound(open) }
        leader.readScheduleGlance = { [weak schedule] in schedule?.glance() }
        leader.refreshScheduleGlance = { [weak schedule] in schedule?.refreshGlanceIfNeeded() }
        leader.onJoinMeeting = { [weak self] target in
            guard let self else { return false }
            if self.schedule.joinFromSelecta(target) { return true }
            self.toast.show("Could not join the meeting. Check My Schedule.", kind: .error)
            return false
        }
        leader.onOpenScheduleEvent = { [weak self] eventID in
            guard let self else { return false }
            if self.schedule.openFromSelecta(eventID: eventID) { return true }
            self.toast.show("Could not open the event. Check My Schedule.", kind: .error)
            return false
        }
        schedule.onGlanceChanged = { [weak leader] in leader?.updateScheduleGlance() }
        launcha.onOpenSettings = { [weak self] in self?.openSettingsFromLauncher() }
        clipbawdPanel.onOpenSettings = { [weak self] in self?.openSettingsFromLauncher() }
        emojja.onOpenSettings = { [weak self] in self?.openSettingsFromLauncher(page: .emojja) }
        emojja.onToast = { [weak self] message in self?.toast.show(message, kind: .confirmation) }
        emojja.onPasteError = { [weak self] error in
            if error.needsAccessibility { self?.accessibility.show() }
            self?.toast.show("Copied, not pasted: \(error.localizedDescription)", kind: .warning)
        }
        schedule.onOpenSettings = { [weak self] in self?.openSettingsFromLauncher(page: .schedule) }
        launchaModel.onCopyValue = { [weak self] value in self?.copyValue(value) }
        launchaModel.onStartMicro = { [weak self] start in
            switch start {
            case .id(let id): self?.microFlow.start(id: id)
            case .file(let file): self?.microFlow.start(file: file)
            }
        }
        runner.onError = { [weak self] message in self?.toast.show(message, kind: .error) }
        clipbawdPanel.onToast = { [weak self] message in self?.toast.show(message, kind: .confirmation) }
        clipbawdPanel.onPasteError = { [weak self] error in
            if error.needsAccessibility { self?.accessibility.show() }
            self?.toast.show("Copied, not pasted: \(error.localizedDescription)", kind: .warning)
        }
        clipbawdPanel.onExclude = { [weak self] source in
            guard let id = source.bundleID else { return }
            self?.update { _ = $0.clipbawd.exclude(app: id) }
            self?.toast.show("clipbawd will never keep copies from \(source.name).", kind: .confirmation)
        }
        launchaModel.onOpenClipbawd = { [weak self] in self?.openClipbawd() }
        launchaModel.onOpenSchedule = { [weak self] in self?.openSchedule() }
        launchaModel.onOpenChatta = { [weak self] in self?.openChatta() }
        launchaModel.onOpenEmojja = { [weak self] in self?.openEmojja() }
        launchaModel.onFirePoppa = { [weak self] in self?.firePoppa() }
        microFlow.widga = { [weak self] id, action in
            try Task.checkCancellation()
            guard let self else { throw CancellationError() }
            return try self.widgetVisibility(id, action)
        }
        microFlow.clipboardSnapshot = { [weak self] in self?.clipbawd.microAppSnapshot() }
        microFlow.onApprovalSaved = { [weak self] grants in
            guard let self else { return }
            microApprovals = grants
        }
        microFlow.onToast = { [weak self] message, kind in self?.toast.show(message, kind: kind) }
        toast.onOpenRunning = { [weak self] in self?.microFlow.openStatus() }
        microFlow.onStatus = { [weak self] status in self?.toast.showStatus(status) }
        microFlow.onAccessibilityNeeded = { [weak self] in self?.accessibility.show() }
        accessibility.onGranted = { [weak self] in self?.toast.show("Accessibility is on. Try the action again.", kind: .confirmation) }
        microFlow.folderDisplay = { [weak self] in self?.microStore.displayPath ?? "the micro-apps folder" }

        if !store.fileExists {
            do {
                try store.write(.sample)
            } catch {
                apply(.sample)
                configError = "Cannot create \(store.displayPath): \(error.localizedDescription)"
            }
        }
        // The user's PATH is read at start (the first load) and again on each load of the folder.
        microStore.onLoad = { UserPATH.refresh() }
        reload()
        // A binding to a layout that is not in the file does nothing: say so once at launch.
        let unknownLayouts = issues.filter { $0.kind == .unknownLayout }
        if let first = unknownLayouts.first {
            toast.show(unknownLayouts.count == 1 ? first.message : "\(first.message) And \(unknownLayouts.count - 1) more.",
                       kind: .warning)
        }
        store.watch { [weak self] in self?.reload() }
        microStore.watch { [weak self] previous, current in
            self?.applyMicroApps(current, watchedChangeFrom: previous)
            if let message = current.toastMessage(since: previous) { self?.toast.show(message, kind: .warning) }
        }
        launchaModel.prewarm()
        // Tests (no windows) never watch the Mac's sleep, locks or screens.
        if presentsWindows {
            wakeRepair.onRepair = { [weak self] _ in self?.repairAfterWake() }
            wakeRepair.start()
            systemEvents.start()
        }
    }

    /// After a wake, an unlock or a change of screens. A defensive repair: the leader once stopped
    /// opening after a wake with a reconnected display and a full-screen app, cause unproven.
    /// Forgets held keys and stuck states, registers every hotkey again and drops the launcher
    /// panels made for the old screens.
    func repairAfterWake() {
        // A menu really tracking runs the main run loop in event tracking mode.
        if isMenuTracking, RunLoop.main.currentMode != .eventTracking { endMenuTracking() }
        leader.recover()
        launcha.recover()
        clipbawdPanel.recover()
        windowSwitch.close()
        launchaKey.forgetKeys()
        clipbawdKey.forgetKeys()
        chattaKey.forgetKeys()
        hotkeys.reregisterAll()
        refreshAppShortcutProblems()
        refreshMicroShortcutProblems()
        refreshQuicklinkShortcutProblems()
        refreshWindowShortcutProblems()
        refreshLayoutShortcutProblems()
        hotkeyStatus = hotkeys.status(.leader)
        alternateLeaderStatus = hotkeys.status(.alternateLeader)
        launchaHotkeyStatus = hotkeys.status(.launcha)
        clipbawdHotkeyStatus = hotkeys.status(.clipbawd)
        chattaHotkeyStatus = hotkeys.status(.chatta)
    }

    /// Loads the config file and the micro-apps folder again.
    func reload() {
        switch store.load() {
        case .success(let loaded):
            configError = nil
            apply(loaded, reloadMicroApps: false)
        case .failure(let error):
            // A file that exists but does not load is never saved over (`ConfigStore.write`).
            configError = store.brokenFile.map { ConfigStore.WriteRefused(reason: $0.message).localizedDescription }
                ?? error.message
        }
        applyMicroApps(microStore.load())
    }

    /// No leader yet, and the config file is not just broken: Welcome asks for one. A file that does
    /// not load shows its error in Settings instead, since a leader picked there could not be saved.
    var needsLeader: Bool { config.leaders.isEmpty && store.brokenFile == nil }

    private func applyMicroApps(_ loaded: MicroAppCatalog, watchedChangeFrom previous: MicroAppCatalog? = nil) {
        var catalog = loaded
        catalog.iconOverrides = config.microIcons
        leader.setMicroApps(catalog)
        microFlow.setCatalog(catalog)
        launchaModel.setMicroApps(catalog.launchaCandidates(bindings: config.items), folder: microStore.folderURL)
        if microApps != catalog.entries { microApps = catalog.entries }
        if microAppIssues != catalog.issues { microAppIssues = catalog.issues }
        guard config.widga.enabled || showingWidgetCatalog else { return }
        // Explicit reloads still revalidate all files, including layout and styles.
        switch previous.map({ widgaStore.refreshNeeded(from: $0, to: catalog) }) ?? .catalog {
        case .catalog:
            refreshWidgaCatalog()
        case .resident:
            widgaRevision &+= 1
        case .none:
            break
        }
    }

    private func refreshWidgaCatalog() {
        refreshMicroApprovals()
        let microIDs = Set(microApps.compactMap { $0.app?.id })
        widgaStore.watch(microIDs: microIDs, microFolderIssue: microStore.catalog.folderIssue?.message) { [weak self] catalog in
            guard let self else { return }
            if self.widgaCatalog != catalog {
                self.widgaCatalog = catalog
                self.syncLaunchaWidgets()
            }
            self.widgaRevision &+= 1
        }
    }

    @discardableResult
    func openWidgaFolder() -> String? {
        let error = widgaStore.openFolder()
        refreshWidgaCatalog()
        return error
    }

    func refreshMicroApprovals() {
        let grants = MicroAppApprovalStore().approvals
        guard grants != microApprovals else { return }
        microApprovals = grants
    }

    func isMicroAppApproved(_ entry: MicroAppEntry) -> Bool {
        guard let app = entry.app else { return false }
        return microApprovals.isApproved(id: app.id, hash: entry.contentHash)
    }

    func setMicroAppApproval(_ entry: MicroAppEntry, approved: Bool,
                             at url: URL = MicroAppApprovalStore.defaultURL()) {
        guard let app = entry.app, !entry.contentHash.isEmpty else { return }
        // A sheet may outlive the version of the file that the user reviewed.
        guard microApps.contains(entry) else {
            toast.show("The micro-app changed. Review the current version.", kind: .warning)
            return
        }
        do {
            if approved {
                microApprovals = try MicroAppApprovalFile.merge(at: url, grants: [app.id: entry.contentHash])
            } else {
                microApprovals = try MicroAppApprovalFile.revoke(at: url, id: app.id)
            }
        } catch {
            toast.show("Micro-app approval: \(error)", kind: .error)
        }
    }

    @ObservationIgnored var retryWidgaBuilds = false

    func reloadWidgaCatalog(retryBuilds: Bool = true) {
        if retryBuilds { retryWidgaBuilds = true }
        refreshWidgaCatalog()
        toast.show("Reloading Widga catalog", kind: .confirmation)
    }

    @ObservationIgnored private var showingWidgetCatalog = false

    func showWidgetCatalog(_ visible: Bool) {
        showingWidgetCatalog = visible
        syncWidgaCatalog()
    }

    private func syncLaunchaWidgets() {
        let settings = config.widga
        launchaModel.widgetIDs = settings.enabled
            ? widgaCatalog?.layout?.launchaIDs(disabled: Set(settings.disabled)) ?? [] : []
    }

    private func syncWidgaCatalog() {
        if showingWidgetCatalog || config.widga.enabled {
            ensureWidgaCatalogLoaded()
        } else {
            widgaStore.stopWatching()
            widgaCatalog = nil
        }
    }

    private func ensureWidgaCatalogLoaded() {
        guard widgaCatalog == nil, widgaStore.pendingReload == nil else { return }
        refreshWidgaCatalog()
    }

    var hasActiveWidgaBlocks: Bool {
        guard config.widga.enabled, let catalog = widgaCatalog, let layout = catalog.layout else { return false }
        let active = WidgetLayout.Selection(layout.widgets, disabled: Set(config.widga.disabled))
        return catalog.entries.contains { $0.id.map(active.blocks.contains) ?? false }
    }

    /// Selecta visibility is session state. It never changes enabled subscriptions.
    private(set) var hiddenWidgetIDs = Set<String>()

    func toggleWidget(_ id: String) {
        do { _ = try widgetVisibility(id, .toggle) }
        catch { toast.show(String(describing: error), kind: .error) }
    }

    /// "visible" accounts for parent and global switches, independently of rendering.
    func widgetVisibility(_ id: String, _ action: MicroAppStep.WidgaAction) throws -> (hidden: Bool, visible: Bool) {
        guard config.widga.enabled else { throw WidgetError("Enable Widga in Settings first.") }
        guard let widgets = widgaCatalog?.layout?.widgets else { throw WidgetError("No Widga layout loaded.") }
        let all = id == WidgaSettings.allWidgets
        let disabled = Set(config.widga.disabled)
        if !all {
            guard widgets.contains(where: { $0.id == id }) else { throw WidgetError("Unknown widget \(id).") }
            guard WidgetLayout.Selection(widgets, disabled: disabled).widgets.contains(id) else {
                throw WidgetError("Widget \(id) is disabled.")
            }
        }
        let wasHidden = hiddenWidgetIDs.contains(id)
        switch action {
        case .show where wasHidden, .toggle where wasHidden: hiddenWidgetIDs.remove(id)
        case .hide where !wasHidden, .toggle: hiddenWidgetIDs.insert(id)
        default: break
        }
        let hidden = hiddenWidgetIDs.contains(id)
        let visible = all ? !hidden : WidgetLayout.Selection(widgets, disabled: disabled, hidden: hiddenWidgetIDs).visible.contains(id)
        return (hidden, visible)
    }

    func setWidgetEnabled(_ enabled: Bool, id: String) {
        update { $0.widga.setEnabled(enabled, for: id) }
    }

    func setWidgetFailureSuppressed(_ suppressed: Bool, id: String) {
        update { $0.widga.setFailureSuppressed(suppressed, for: id) }
    }

    func setWidgaEditing(_ editing: Bool) {
        guard widgaEditing != editing else { return }
        widgaEditing = editing
    }

    func installGalleryMicroApp(_ data: Data, listing: MicroAppGallery.Listing) throws {
        try microStore.installFromGallery(data, listing: listing)
        applyMicroApps(microStore.load())
    }

    /// The loaded micro-apps, for the bindings editor and the Settings list.
    var microCatalog: MicroAppCatalog {
        var catalog = MicroAppCatalog(entries: microApps)
        catalog.iconOverrides = config.microIcons
        return catalog
    }

    /// Opens the micro-apps folder in Finder and creates it first when it is missing. The folder
    /// watch sees the new folder and loads it. Returns an error message when the folder cannot
    /// be created or opened.
    @discardableResult
    func openMicroAppsFolder() -> String? {
        let url = microStore.folderURL
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            return "Cannot create \(microStore.displayPath): \(error.localizedDescription)"
        }
        return NSWorkspace.shared.open(url) ? nil : "Cannot open \(microStore.displayPath) in Finder."
    }

    /// Puts the agent prompt on the clipboard and shows the toast.
    /// The value of a launcha calculation goes to the clipboard.
    func copyValue(_ value: String, pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        toast.show("Copied \(value)", kind: .confirmation)
    }

    var agentPrompt: String {
        AgentPromptSource.text(config: store.url, micro: microStore.folderURL, widgets: widgaStore.folderURL,
                               maxTimeout: config.microApps.maxTimeout)
    }

    func copyAgentPrompt(pasteboard: NSPasteboard = .general) {
        AgentPromptSource.copy(agentPrompt, to: pasteboard)
        toast.show(AgentPrompt.toast, kind: .confirmation)
    }

    // MARK: Editing (every edit writes the file atomically)

    func update(_ change: (inout Config) -> Void) {
        var next = config
        change(&next)
        guard next != config else { return }
        try? write(next)
    }

    /// Writes and applies `next`; on failure sets `configError` and throws an error with its text.
    private func write(_ next: Config) throws {
        do {
            try store.write(next)
        } catch {
            let message = "Cannot save \(store.displayPath): \(error.localizedDescription)"
            configError = message
            throw ConfigSaveError(message: message)
        }
        configError = nil
        apply(next)
    }

    private struct ConfigSaveError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Settings › Chatta › Save Connection: the connection and its API key change together.
    /// - The key belongs to one endpoint (its normalized `completionsURL`). A new key replaces that
    ///   endpoint's key; a blank key field keeps the key the endpoint already has.
    /// - A move to another endpoint removes the old endpoint's key, so the new endpoint uses only its
    ///   own key: the one typed here, the one saved for it before, or none.
    /// - When writing the config, the key, or removing the old key fails, the previous connection and
    ///   its key stay as they were, and so does a key the new endpoint already had.
    @discardableResult
    func saveOpenAIConnection(baseURL: String, model: String, apiKey: String) throws -> ChattaSettings.OpenAICompatible {
        let endpoint = try OpenAIChatEndpoint(baseURL)
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw OpenAIChatError.missingModel }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !apiKey.isEmpty {
            guard !key.isEmpty else { throw OpenAIChatError.invalidKey }
            try OpenAIChatClient.validateKey(key)
        }
        let credentials = chatta.openAIChat.credentials
        let previous = config.chatta.openAICompatible
        let previousEndpoint = previous.flatMap { try? OpenAIChatEndpoint($0.baseURL) }
        let movedFrom = previousEndpoint.flatMap { $0.completionsURL == endpoint.completionsURL ? nil : $0 }
        let next = ChattaSettings.OpenAICompatible(baseURL: endpoint.baseURL.absoluteString, model: name)

        // The key the endpoint has now, put back when a later step fails.
        let replacedKey = key.isEmpty ? nil : try credentials.key(for: endpoint)
        if !key.isEmpty { try credentials.setKey(key, for: endpoint) }
        func restoreKey() {
            guard !key.isEmpty else { return }
            if let replacedKey {
                try? credentials.setKey(replacedKey, for: endpoint)
            } else {
                try? credentials.removeKey(for: endpoint)
            }
        }

        var saved = config
        saved.chatta.openAICompatible = next
        if saved != config {
            do { try write(saved) } catch {
                restoreKey()
                throw error
            }
        }
        if let movedFrom {
            do { try credentials.removeKey(for: movedFrom) } catch {
                var restored = config
                restored.chatta.openAICompatible = previous
                // If even that fails, the new connection keeps its new key and stays usable.
                if (try? write(restored)) != nil { restoreKey() }
                throw error
            }
        }
        if !key.isEmpty { chatta.openAIChat.reset() }
        return next
    }

    /// Settings › Chatta › Remove API Key of the saved connection.
    func removeOpenAIKey() throws {
        guard let connection = config.chatta.openAICompatible else { return }
        try chatta.openAIChat.credentials.removeKey(for: OpenAIChatEndpoint(connection.baseURL))
        chatta.openAIChat.reset()
    }

    /// Whether the saved connection has an API key.
    func openAIConnectionHasKey() throws -> Bool {
        guard let connection = config.chatta.openAICompatible else { return false }
        return try chatta.openAIChat.credentials.key(for: OpenAIChatEndpoint(connection.baseURL)) != nil
    }

    /// A binding that writes the config on every change.
    func binding<Value>(_ keyPath: WritableKeyPath<Config, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: keyPath] },
                set: { value in self.update { $0[keyPath: keyPath] = value } })
    }

    func setLeader(_ hotkey: Hotkey) {
        update { $0.leader = hotkey }
    }

    /// nil removes the separate launcha hotkey.
    func setLaunchaHotkey(_ hotkey: Hotkey?) {
        update { $0.launcha.hotkey = hotkey }
    }

    /// nil removes the clipbawd hotkey.
    func setClipbawdHotkey(_ hotkey: Hotkey?) {
        update { $0.clipbawd.hotkey = hotkey }
    }

    /// nil removes the chatta hotkey.
    func setChattaHotkey(_ hotkey: Hotkey?) {
        update { $0.chatta.hotkey = hotkey }
    }

    /// nil removes the emojja hotkey.
    func setEmojjaHotkey(_ hotkey: Hotkey?) {
        update { $0.emojja.hotkey = hotkey }
    }

    /// nil removes the Poppa hotkey.
    func setPoppaHotkey(_ hotkey: Hotkey?) {
        update { $0.poppa.hotkey = hotkey }
    }

    /// nil removes the Switch Window hotkey.
    func setWindowSwitchHotkey(_ hotkey: Hotkey?) {
        update { $0.windowSwitch.hotkey = hotkey }
    }

    /// nil removes the My Schedule hotkey.
    func setScheduleHotkey(_ hotkey: Hotkey?) {
        update { $0.schedule.hotkey = hotkey }
    }

    /// Adds a quicklink at the end. A hotkey that is taken throws, and nothing is saved.
    func addQuicklink(_ link: Quicklink) throws {
        var next = config
        next.quicklinks.append(Quicklink(name: link.name, link: link.link, alias: link.alias, openWith: link.openWith))
        try QuicklinkRules.assign(link.hotkey, at: next.quicklinks.count - 1, in: &next)
        try store.write(next)
        configError = nil
        apply(next)
    }

    /// Changes the quicklink at `index`; its hotkey is set only through `setQuicklinkHotkey`.
    func updateQuicklink(at index: Int, _ change: (inout Quicklink) -> Void) {
        update { config in
            guard config.quicklinks.indices.contains(index) else { return }
            let hotkey = config.quicklinks[index].hotkey
            change(&config.quicklinks[index])
            config.quicklinks[index].hotkey = hotkey
        }
    }

    func removeQuicklinks(at indices: IndexSet) {
        update { $0.quicklinks.remove(atOffsets: indices) }
    }

    /// The hotkey of the quicklink at `index`; nil removes it. A refused key keeps the old one.
    func setQuicklinkHotkey(_ hotkey: Hotkey?, at index: Int) throws {
        var next = config
        try QuicklinkRules.assign(hotkey, at: index, in: &next)
        // The recorder suspends Ting's registrations first. OS conflicts fail without a save.
        if let hotkey, isRecordingHotkey, let error = hotkeys.checkAvailable(hotkey) {
            throw NSError(domain: "io.bobuk.ting.quicklinks", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
        }
        try store.write(next)
        configError = nil
        apply(next)
    }

    /// The one hotkey of a micro-app, set in Settings; nil removes it.
    func setMicroHotkey(_ hotkey: Hotkey?, for micro: String) {
        update { MicroShortcutRules.assign(hotkey, to: micro, in: &$0) }
    }

    /// The icon of a micro-app, set in Settings; nil or an empty text removes it, so the `icon` key of the file shows again.
    /// A text that is not an icon changes nothing.
    func setMicroIcon(_ icon: String?, for micro: String) {
        let text = icon?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard text.isEmpty || MicroIcon(text) != nil else { return }
        update { $0.microIcons[micro] = text.isEmpty ? nil : text }
    }

    /// The direct hotkey of a window command; nil removes it. A refused key keeps the old one.
    func setWindowHotkey(_ command: WindowCommand, hotkey: Hotkey?) throws {
        var next = config
        try WindowShortcutRules.assign(command: command, hotkey: hotkey, in: &next)
        // The recorder suspends Ting's registrations first. OS conflicts fail without a save.
        if let hotkey, isRecordingHotkey, let error = hotkeys.checkAvailable(hotkey) {
            throw NSError(domain: "io.bobuk.ting.window-shortcuts", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: error])
        }
        try store.write(next)
        configError = nil
        apply(next)
    }

    // MARK: Window layouts

    /// Captures the open windows as the layout `name`. An existing layout of that name (without
    /// regard to case) gets the new windows and keeps its hotkey; Settings asks first.
    func saveLayout(named name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WindowLayoutRules.Problem.emptyName }
        let captured = try await windowLayouts.capture(name: trimmed)
        var next = config
        try WindowLayoutRules.save(captured, in: &next)
        try store.write(next)
        configError = nil
        apply(next)
    }

    /// Renames a layout and the leader bindings that restore it. A refused name changes nothing.
    func renameLayout(_ old: String, to new: String) throws {
        var next = config
        try WindowLayoutRules.rename(old, to: new, in: &next)
        guard next != config else { return }
        try store.write(next)
        configError = nil
        apply(next)
    }

    func deleteLayout(_ name: String) {
        update { WindowLayoutRules.remove(name, in: &$0) }
    }

    /// The hotkey of a layout; nil removes it. A refused key keeps the old one.
    func setLayoutHotkey(_ name: String, hotkey: Hotkey?) throws {
        var next = config
        try WindowLayoutRules.assign(hotkey, toLayout: name, in: &next)
        // The recorder suspends Ting's registrations first. OS conflicts fail without a save.
        if let hotkey, isRecordingHotkey, let error = hotkeys.checkAvailable(hotkey) {
            throw NSError(domain: "io.bobuk.ting.layout-shortcuts", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
        }
        try store.write(next)
        configError = nil
        apply(next)
    }

    /// Restores the layout `name`; an unknown name shows a toast. Tests await the returned task.
    @discardableResult
    func restoreLayout(named name: String) -> Task<Void, Never> {
        guard let layout = config.windowManagement.layout(named: name) else {
            toast.show(WindowLayoutRules.Problem.notFound(name).description, kind: .warning)
            return Task {}
        }
        return Task { [windowLayouts] in _ = await windowLayouts.restore(layout) }
    }

    /// Saves exactly the retained app selected in launcha, never a different bundle-ID match.
    /// A micro-app or a Ting panel takes the key the same way, without a path.
    func setLaunchaShortcut(for row: LaunchaRow, hotkey: Hotkey?) throws {
        guard let target = row.shortcutTarget else { throw AppShortcutRules.Problem.invalidTarget }
        var next = config
        switch (row.kind, hotkey) {
        case (.app(let url), let hotkey?):
            try AppShortcutRules.assign(AppShortcut(id: row.id, name: row.name, path: url.path, hotkey: hotkey), in: &next)
        case (.app, nil):
            next.appHotkeys.removeAll { $0.id == row.id }
        default:
            try LaunchaShortcuts.assign(hotkey, to: target, in: &next)
        }
        // The editor suspends Ting's registrations first. OS conflicts fail without a save.
        if let hotkey, isRecordingHotkey, let error = hotkeys.checkAvailable(hotkey) {
            throw NSError(domain: "io.bobuk.ting.shortcuts", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: error])
        }
        try store.write(next)
        configError = nil
        apply(next)
    }

    private func refreshAppShortcutProblems() {
        var problems: [String: String] = [:]
        for (index, shortcut) in activeAppShortcuts.enumerated() {
            if case .failed(let reason) = hotkeys.status(.application(index)) { problems[shortcut.id] = reason }
        }
        launcha.chrome.appShortcutProblems = problems
    }

    private func refreshWindowShortcutProblems() {
        var statuses: [WindowCommand: HotkeyService.Status] = [:]
        for (index, shortcut) in activeWindowShortcuts.enumerated() {
            statuses[shortcut.command] = hotkeys.status(.window(index))
        }
        if windowHotkeyStatuses != statuses { windowHotkeyStatuses = statuses }
    }

    private func refreshLayoutShortcutProblems() {
        var statuses: [String: HotkeyService.Status] = [:]
        for (index, layout) in activeLayouts.enumerated() {
            statuses[WindowLayout.key(layout.name)] = hotkeys.status(.layout(index))
        }
        if layoutHotkeyStatuses != statuses { layoutHotkeyStatuses = statuses }
    }

    private func refreshQuicklinkShortcutProblems() {
        var problems: [Hotkey: String] = [:]
        for (index, link) in activeQuicklinks.enumerated() {
            if let hotkey = link.hotkey, case .failed(let reason) = hotkeys.status(.quicklink(index)) { problems[hotkey] = reason }
        }
        if quicklinkHotkeyProblems != problems { quicklinkHotkeyProblems = problems }
    }

    private func refreshMicroShortcutProblems() {
        var problems: [String: String] = [:]
        for (index, shortcut) in activeMicroShortcuts.enumerated() where problems[shortcut.micro] == nil {
            if case .failed(let reason) = hotkeys.status(.micro(index)) { problems[shortcut.micro] = reason }
        }
        if microHotkeyProblems != problems { microHotkeyProblems = problems }
    }

    /// Turns all hotkeys off until `owner` ends recording. A new recording cancels the
    /// previous one; the hotkeys stay off between them.
    func beginHotkeyRecording(_ owner: HotkeyRecordingOwner) {
        recordingGate.begin(owner)
    }

    /// Turns the hotkeys back on only if `owner` is the current recording.
    func endHotkeyRecording(_ owner: HotkeyRecordingOwner) {
        recordingGate.end(owner)
    }

    /// `handler` gets the extended keys (Stop, Again…) that no hotkey takes until `stop…(owner)`.
    func listenForExtendedKeys(_ owner: AnyObject, _ handler: @escaping (ExtendedKeyEvent) -> Void) {
        extendedKeyListener = (ObjectIdentifier(owner), handler)
    }

    func stopListeningForExtendedKeys(_ owner: AnyObject) {
        guard extendedKeyListener?.owner == ObjectIdentifier(owner) else { return }
        extendedKeyListener = nil
    }

    /// The reader exists only while the option is on; turning it off stops reading the keyboards.
    private func applyExtendedKeys(_ enabled: Bool) {
        if enabled, extendedKeySource == nil {
            extendedKeySource = makeExtendedKeys()
            hotkeys.extendedKeys = extendedKeySource
        } else if !enabled, let source = extendedKeySource {
            hotkeys.extendedKeys = nil
            (source as? HIDKeyMonitor)?.stop()
            extendedKeySource = nil
        }
    }

    /// An extended key no hotkey took goes to a recorder, or else to the open leader menu.
    func extendedKeyUnclaimed(_ event: ExtendedKeyEvent) {
        if let listener = extendedKeyListener {
            listener.handler(event)
            return
        }
        guard !isPaused, !isRecordingHotkey, !isMenuTracking else { return }
        leader.handleExtendedKey(event)
    }

    private func setRecordingHotkey(_ recording: Bool) {
        guard recording != isRecordingHotkey else { return }
        isRecordingHotkey = recording
        applyHotkey()
    }

    // MARK: launcha

    func openLauncha() {
        guard !isPaused, !isRecordingHotkey else { return }
        leader.close()
        clipbawdPanel.close()
        emojja.close()
        windowSwitch.close()
        schedule.close()
        launcha.open()
    }

    func openClipbawd() {
        guard !isPaused, !isRecordingHotkey else { return }
        guard config.clipbawd.enabled else {
            toast.show("Clipbawd is off. Turn it on in Settings › Clipbawd.", kind: .warning)
            return
        }
        leader.close()
        launcha.close()
        schedule.close()
        emojja.close()
        windowSwitch.close()
        clipbawdPanel.open()
    }

    func openSchedule() {
        guard !isPaused, !isRecordingHotkey else { return }
        leader.close()
        launcha.close()
        clipbawdPanel.close()
        emojja.close()
        windowSwitch.close()
        schedule.open()
    }

    func openEmojja() {
        guard !isPaused, !isRecordingHotkey else { return }
        leader.close()
        launcha.close()
        clipbawdPanel.close()
        schedule.close()
        windowSwitch.close()
        emojja.open()
    }

    /// A burst of confetti. It takes no keys or clicks, so open panels stay open.
    func firePoppa() {
        guard !isPaused, !isRecordingHotkey else { return }
        previewPoppa(config.poppa)
    }

    /// A burst with these settings, for Settings' Preview; emoji take Emojja's skin tone.
    func previewPoppa(_ settings: PoppaSettings) {
        poppa.fire(settings, skinTone: config.emojja.skinTone)
    }

    /// Switch Window: the list of open windows.
    func openWindowSwitch() {
        guard !isPaused, !isRecordingHotkey else { return }
        leader.close()
        launcha.close()
        clipbawdPanel.close()
        emojja.close()
        schedule.close()
        windowSwitch.open()
    }

    func openChatta(mode: ChattaMode? = nil, setupPrompt: String? = nil) {
        guard !isPaused, !isRecordingHotkey else { return }
        leader.close()
        launcha.close()
        clipbawdPanel.close()
        emojja.close()
        windowSwitch.close()
        schedule.close()
        chatta.open(mode: mode, setupPrompt: setupPrompt)
    }

    /// ⌘, or Settings gear in selecta, launcha, clipbawd or chatta: close the launchers, then show Settings.
    func openSettingsFromLauncher(page: SettingsPage? = nil) {
        leader.close()
        launcha.close()
        clipbawdPanel.close()
        emojja.close()
        windowSwitch.close()
        schedule.close()
        if let page {
            settingsPageOpener(page)
        } else {
            settingsOpener()
        }
    }

    /// Call only after the user read what this allows and which macOS prompts may follow.
    func setProtectedFoldersAllowed(_ allowed: Bool) {
        if allowed { launchaModel.allowProtectedFolders() } else { launchaModel.revokeProtectedFolders() }
    }

    /// Call only after the user read that macOS may ask about iCloud Drive.
    func setICloudDriveAllowed(_ allowed: Bool) {
        launchaModel.setICloudDrive(allowed)
    }

    func setScheduleShortcut(_ action: ScheduleShortcutAction, hotkey: Hotkey) {
        let hotkey = ScheduleShortcutRules.canonical(hotkey)
        guard ScheduleShortcutRules.problem(for: hotkey, action: action, in: config) == nil else { return }
        update { config in
            switch action {
            case .openEvent: config.schedule.openShortcut = hotkey
            case .joinMeeting: config.schedule.joinShortcut = hotkey
            }
        }
    }

    func resetScheduleShortcut(_ action: ScheduleShortcutAction) {
        update { config in
            let hotkey = ScheduleShortcutRules.defaultShortcut(for: action)
            switch action {
            case .openEvent:
                config.schedule.openShortcut = hotkey
                if config.schedule.joinShortcut == hotkey {
                    config.schedule.joinShortcut = ScheduleShortcutRules.defaultShortcut(for: .joinMeeting)
                }
            case .joinMeeting:
                config.schedule.joinShortcut = hotkey
                if config.schedule.openShortcut == hotkey {
                    config.schedule.openShortcut = ScheduleShortcutRules.defaultShortcut(for: .openEvent)
                }
            }
        }
    }

    func setScheduleCalendar(_ id: String, included: Bool) {
        let available = schedule.model.calendars.map(\.id)
        update { config in
            var selected = Set(config.schedule.calendars ?? available)
            if included { selected.insert(id) } else { selected.remove(id) }
            config.schedule.calendars = selected.sorted()
        }
        schedule.refresh()
    }

    func selectAllScheduleCalendars() {
        update { $0.schedule.calendars = nil }
        schedule.refresh()
    }

    func selectNoScheduleCalendars() {
        update { $0.schedule.calendars = [] }
        schedule.refresh()
    }

    @discardableResult
    func addScheduleMeetingHost(_ raw: String, platform: ScheduleMeetingPlatform) -> Bool {
        guard let entry = ScheduleMeetingHost(host: raw, platform: platform) else { return false }
        update { config in
            var hosts = config.schedule.meetingHosts
            hosts.append(entry)
            config.schedule.meetingHosts = hosts
        }
        schedule.refresh()
        return true
    }

    func removeScheduleMeetingHost(_ host: String) {
        update { config in
            config.schedule.meetingHosts = config.schedule.meetingHosts.filter { $0.host != host }
        }
        schedule.refresh()
    }

    func replaceConfig(_ imported: Config) {
        update { $0 = imported }
    }

    // MARK: Bindings

    func insertBinding(_ item: Item, at sequence: [String]) throws {
        var items = config.items
        try BindingTree.insert(item, at: sequence, in: &items)
        update { $0.items = items }
    }

    func moveBinding(from: [String], to: [String]) throws {
        var items = config.items
        try BindingTree.move(from: from, to: to, in: &items)
        update { $0.items = items }
    }

    func convertToGroup(at prefix: [String]) {
        update { try? BindingTree.convertToGroup(at: prefix, in: &$0.items) }
    }

    func updateBinding(at sequence: [String], _ change: (inout Item) -> Void) {
        update { try? BindingTree.update(at: sequence, in: &$0.items, change) }
    }

    func removeBindings(_ sequences: [[String]]) {
        // Deepest first, so removing a child before its group still works.
        update { config in
            for sequence in sequences.sorted(by: { $0.count > $1.count }) {
                try? BindingTree.remove(at: sequence, in: &config.items)
            }
        }
    }

    // MARK: Config file

    func openConfigFile() {
        let url = store.url
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil, NSWorkspace.shared.open(url) { return }
        // No app claims .json: fall back to TextEdit.
        guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }

    func revealConfigFile() {
        NSWorkspace.shared.activateFileViewerSelecting([store.url])
    }

    // MARK: Private

    private func apply(_ next: Config, reloadMicroApps: Bool = true) {
        let previous = config
        config = next
        assignments = HotkeyAssignments(next)
        issues = assignments.issues + ConfigValidator.bindingIssues(in: next)
        runner.prepare(next.items)
        leader.configure(next)
        launcha.configure(next)
        launchaModel.clipbawdEnabled = next.clipbawd.enabled
        launchaModel.scheduleEnabled = true
        launchaModel.chattaEnabled = true
        launchaModel.emojjaEnabled = true
        launchaModel.poppaEnabled = true
        launchaModel.windowSwitchEnabled = true
        windowSwitch.configure(next)
        clipbawd.configure(next.clipbawd)
        schedule.configure(next)
        clipbawdPanel.configure(next)
        chatta.configure(next.chatta, microAppsTimeLimit: next.microApps.maxTimeout)
        emojja.configure(next)
        microStore.maxTimeLimit = next.microApps.maxTimeout
        microFlow.configure(next)
        if reloadMicroApps && next.microApps.maxTimeout != previous.microApps.maxTimeout {
            applyMicroApps(microStore.load())
        } else {
            // Binding labels name the micro-apps in launcha; `microIcons` gives their icons there and in the leader menu.
            var catalog = microStore.catalog
            catalog.iconOverrides = next.microIcons
            leader.setMicroApps(catalog)
            launchaModel.setMicroApps(catalog.launchaCandidates(bindings: next.items), folder: microStore.folderURL)
        }
        if next.widga != previous.widga { syncLaunchaWidgets() }
        if next.widga.enabled != previous.widga.enabled {
            if next.widga.enabled {
                // Settings may already have loaded the missing folder. Reload even if
                // creation fails so the catalog reports the filesystem error.
                _ = widgaStore.ensureFolder()
                refreshWidgaCatalog()
            } else {
                syncWidgaCatalog()
            }
        }
        PanelTextScale.ting.value = CGFloat(next.textScale)
        syncingTheme = true
        theme.appearance = next.appearance.choice
        theme.palette = next.theme
        if presentsWindows { theme.apply() }
        syncingTheme = false
        applyExtendedKeys(next.extendedKeys)
        applyHotkey()
        if next.launchAtLogin != previous.launchAtLogin {
            loginItemError = LoginItem.setReportingError(next.launchAtLogin, openSettingsIfNeeded: false)
        }
    }

    private func applyHotkey() {
        let active = isPaused || isRecordingHotkey ? nil : assignments
        activeAppShortcuts = active?.applications ?? []
        activeMicroShortcuts = active?.micros ?? []
        activeWindowShortcuts = active?.windows ?? []
        activeLayouts = active?.layouts ?? []
        activeQuicklinks = active?.quicklinks ?? []
        hotkeys.apply(active)
        if active == nil {
            leader.close()
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            if isPaused || launcha.chrome.shortcutEditor == nil { launcha.close() }
        }
        refreshAppShortcutProblems()
        refreshMicroShortcutProblems()
        refreshQuicklinkShortcutProblems()
        refreshWindowShortcutProblems()
        refreshLayoutShortcutProblems()
        hotkeyStatus = hotkeys.status(.leader)
        alternateLeaderStatus = hotkeys.status(.alternateLeader)
        launchaHotkeyStatus = hotkeys.status(.launcha)
        clipbawdHotkeyStatus = hotkeys.status(.clipbawd)
        chattaHotkeyStatus = hotkeys.status(.chatta)
        emojjaHotkeyStatus = hotkeys.status(.emojja)
        poppaHotkeyStatus = hotkeys.status(.poppa)
        scheduleHotkeyStatus = hotkeys.status(.schedule)
        windowSwitchHotkeyStatus = hotkeys.status(.windowSwitch)
    }

    func hotkeyReleased(_ slot: HotkeyService.Slot) {
        TingLog.hotkeys.notice("release \(String(describing: slot), privacy: .public) at \(ProcessInfo.processInfo.systemUptime, format: .fixed(precision: 3), privacy: .public)")
        switch slot {
        case .leader: leader.leaderReleased()
        case .alternateLeader: leader.leaderReleased(.alternateLeader)
        case .launcha: launchaKey.release()
        case .clipbawd: clipbawdKey.release()
        case .chatta: chattaKey.release()
        case .emojja: emojjaKey.release()
        case .schedule: scheduleKey.release()
        case .windowSwitch: windowSwitchKey.release()
        case .application, .micro, .window, .layout, .quicklink, .poppa: break
        }
    }

    func hotkeyPressed(_ slot: HotkeyService.Slot, at time: TimeInterval) {
        TingLog.hotkeys.notice("press \(String(describing: slot), privacy: .public) at \(time, format: .fixed(precision: 3), privacy: .public)")
        guard !isMenuTracking else { return skipPress(slot, "menu tracking") }
        if isPaused || isRecordingHotkey {
            // Every hotkey is unregistered then, so this press came from a stale registration.
            TingLog.hotkeys.notice("press \(String(describing: slot), privacy: .public) while \(self.isPaused ? "paused" : "recording a hotkey", privacy: .public)")
        }
        switch slot {
        case .leader, .alternateLeader:
            // The leader switches from launcha back to selecta. A repeat of a held leader
            // is ignored and leaves launcha open.
            leader.leaderPressed(at: time, source: slot == .leader ? .leader : .alternateLeader) { [launcha, clipbawdPanel, emojja, schedule, windowSwitch] in
                if launcha.isOpen { launcha.close() }
                clipbawdPanel.close()
                emojja.close()
                windowSwitch.close()
                schedule.close()
            }
        case .application(let index):
            guard !isPaused, !isRecordingHotkey, activeAppShortcuts.indices.contains(index) else { return }
            let shortcut = activeAppShortcuts[index]
            leader.close()
            launcha.close()
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            let url = URL(fileURLWithPath: shortcut.path)
            if config.appHotkeysToggle, runner.hideIfFrontmost(url) { return }
            Task { [runner, launchaModel] in
                let outcome = await runner.openApp(at: url, name: shortcut.name)
                await launchaModel.record(outcome, id: shortcut.id)
            }
        case .micro(let index):
            guard !isPaused, !isRecordingHotkey, activeMicroShortcuts.indices.contains(index) else { return }
            leader.close()
            launcha.close()
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            // The app in front keeps the keyboard, so `context` and `output.to: [app]` work as from the leader.
            // A second press closes the flow it opened.
            microFlow.toggle(id: activeMicroShortcuts[index].micro)
        case .quicklink(let index):
            guard !isPaused, !isRecordingHotkey, activeQuicklinks.indices.contains(index) else { return }
            let link = activeQuicklinks[index]
            leader.close()
            launcha.close()
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            Task { [runner, launchaModel] in
                let outcome = await runner.openQuicklink(link)
                await launchaModel.record(outcome, id: link.candidate.id)
            }
        case .window(let index):
            guard !isPaused, !isRecordingHotkey, activeWindowShortcuts.indices.contains(index) else { return }
            let command = activeWindowShortcuts[index].command
            leader.close()
            launcha.close()
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            DispatchQueue.main.async { [weak self] in self?.runWindowCommand(command) }
        case .layout(let index):
            guard !isPaused, !isRecordingHotkey, activeLayouts.indices.contains(index) else { return }
            let name = activeLayouts[index].name
            leader.close()
            launcha.close()
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            DispatchQueue.main.async { [weak self] in self?.restoreLayout(named: name) }
        case .launcha:
            guard launchaKey.press(at: time, menuOpen: false, menuOpenAtRoot: false) != .ignored else {
                return skipPress(slot, "held, previous press \(launchaKey.lastPressAt ?? -1)")
            }
            if leader.isOpen { leader.close() }
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            launcha.toggle()
        case .clipbawd:
            guard config.clipbawd.enabled else { return skipPress(slot, "clipbawd off") }
            guard !isPaused, !isRecordingHotkey else { return }
            guard clipbawdKey.press(at: time, menuOpen: false, menuOpenAtRoot: false) != .ignored else {
                return skipPress(slot, "held, previous press \(clipbawdKey.lastPressAt ?? -1)")
            }
            if leader.isOpen { leader.close() }
            if launcha.isOpen { launcha.close() }
            schedule.close()
            windowSwitch.close()
            clipbawdPanel.toggle()
        case .chatta:
            guard !isPaused, !isRecordingHotkey else { return }
            guard chattaKey.press(at: time, menuOpen: false, menuOpenAtRoot: false) != .ignored else {
                return skipPress(slot, "held, previous press \(chattaKey.lastPressAt ?? -1)")
            }
            if leader.isOpen { leader.close() }
            if launcha.isOpen { launcha.close() }
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.close()
            chatta.toggle()
        case .emojja:
            guard !isPaused, !isRecordingHotkey,
                  emojjaKey.press(at: time, menuOpen: false, menuOpenAtRoot: false) != .ignored else { return }
            if leader.isOpen { leader.close() }
            if launcha.isOpen { launcha.close() }
            clipbawdPanel.close()
            schedule.close()
            windowSwitch.close()
            emojja.toggle()
        case .poppa: firePoppa()
        case .schedule:
            guard !isPaused, !isRecordingHotkey,
                  scheduleKey.press(at: time, menuOpen: false, menuOpenAtRoot: false) != .ignored else { return }
            if leader.isOpen { leader.close() }
            if launcha.isOpen { launcha.close() }
            clipbawdPanel.close()
            emojja.close()
            windowSwitch.close()
            schedule.toggle()
        case .windowSwitch:
            guard !isPaused, !isRecordingHotkey,
                  windowSwitchKey.press(at: time, menuOpen: false, menuOpenAtRoot: false) != .ignored else { return }
            if leader.isOpen { leader.close() }
            if launcha.isOpen { launcha.close() }
            clipbawdPanel.close()
            emojja.close()
            schedule.close()
            windowSwitch.toggle()
        }
    }

    /// A hotkey press that did nothing, and why.
    private func skipPress(_ slot: HotkeyService.Slot, _ reason: String) {
        TingLog.hotkeys.notice("press \(String(describing: slot), privacy: .public) skipped: \(reason, privacy: .public)")
    }

    func beginMenuTracking() {
        isMenuTracking = true
        leader.suspendKeys()
        launcha.suspendKeys()
        clipbawdPanel.suspendKeys()
        emojja.suspendKeys()
        windowSwitch.suspendKeys()
        schedule.suspendKeys()
    }

    /// The menu ended. A launcher takes keys again unless a chosen item opened another window.
    func endMenuTracking() {
        isMenuTracking = false
        leader.resumeKeys()
        launcha.resumeKeys()
        clipbawdPanel.resumeKeys()
        emojja.resumeKeys()
        windowSwitch.resumeKeys()
        schedule.resumeKeys()
    }

    /// The "ting" for an opened app, link or file: `config.sound` at `config.soundVolume`.
    private func playSound() {
        // Volume 0 plays nothing: starting a silent sound would still wake a Bluetooth output.
        guard config.playSound, config.soundVolume > 0 else { return }
        previewSound()
    }

    /// Plays the configured sound once, whatever `playSound` says (the Settings preview).
    /// A name that cannot be loaded plays the default sound. Never blocks the main thread.
    func previewSound() {
        sound.play(config.sound, volume: Float(config.soundVolume))
    }

    /// With `wakeSoundOutput`, wakes the audio output while selecta or launcha is open, so the
    /// ting of what they open plays on time (a Bluetooth output takes 300-500 ms to wake).
    /// Nothing when the ting is off.
    private func prepareSound(_ open: Bool) {
        guard open else { return sound.coolDown() }
        guard config.wakeSoundOutput, config.playSound, config.soundVolume > 0 else { return }
        sound.warmUp()
    }

    /// Opens a selecta binding and counts a successful launch once. A micro-app binding starts
    /// its flow; a missing or broken micro-app only shows its error.
    private func run(_ item: Item) {
        if case .micro(let id) = item.action {
            microFlow.start(id: id)
            return
        }
        if case .open(let panel) = item.action {
            // The leader panel is closing: open once it has handed the keyboard back.
            DispatchQueue.main.async { [weak self] in
                switch panel {
                case .launcha: self?.openLauncha()
                case .clipbawd: self?.openClipbawd()
                case .schedule: self?.openSchedule()
                case .chatta: self?.openChatta()
                case .emojja: self?.openEmojja()
                case .poppa: self?.firePoppa()
                case .windows: self?.openWindowSwitch()
                }
            }
            return
        }
        if case .window(let command) = item.action {
            runWindowCommand(command)
            return
        }
        if case .widget(let id) = item.action {
            toggleWidget(id)
            return
        }
        if case .layout(let name) = item.action {
            restoreLayout(named: name)
            return
        }
        if case .unsupported(let field, let value) = item.action {
            toast.show("\(item.label.isEmpty ? value : item.label) (\(field) \"\(value)\") needs a newer Ting.", kind: .warning)
            return
        }
        let id: String? = switch item.action {
        // A path is how launcha's index names an app without a bundle ID too.
        case .app(let target): Item.appPath(target).map { "app-path:" + $0 } ?? LaunchaCandidate.app(bundleID: target, name: "").id
        case .url(let url): LaunchaCandidate.url(url, name: "").id
        case .group, .micro, .open, .window, .layout, .widget, .unsupported: nil
        }
        let activated = runner.activateRunning(item)
        Task {
            let outcome: LaunchOutcome
            if let activated { outcome = activated } else { outcome = await runner.run(item) }
            if let id { await launchaModel.record(outcome, id: id) }
        }
    }

    /// Moves or resizes the focused window off the main thread. Without Accessibility, the guide
    /// window explains it; other failures show a toast. Tests await the returned task.
    @discardableResult
    func runWindowCommand(_ command: WindowCommand) -> Task<Void, Never> {
        let settings = config.windowManagement
        return Task { [weak self, windowManager] in
            do {
                try await windowManager.run(command, gap: settings.gap, respectStageManager: settings.respectStageManager)
            } catch WindowManagementError.accessibility {
                self?.accessibility.show()
            } catch {
                self?.toast.show(error.localizedDescription, kind: .error)
            }
        }
    }
}
