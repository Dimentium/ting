/// Declaration order is the precedence used when reading a hand-written config.
public enum LauncherHotkey: CaseIterable, Sendable {
    case leader, alternateLeader, launcha, clipbawd, chatta, emojja, schedule, windowSwitch, poppa

    public func configured(in config: Config) -> Hotkey? {
        switch self {
        case .leader: config.leader
        case .alternateLeader: config.alternateLeader
        case .launcha: config.launcha.hotkey
        case .clipbawd: config.clipbawd.activeHotkey
        case .chatta: config.chatta.hotkey
        case .emojja: config.emojja.hotkey
        case .schedule: config.schedule.hotkey
        case .windowSwitch: config.windowSwitch.hotkey
        case .poppa: config.poppa.hotkey
        }
    }

    public var role: String {
        switch self {
        case .leader, .alternateLeader: "be a leader"
        case .launcha: "open launcha"
        case .clipbawd: "open clipbawd"
        case .chatta: "open chatta"
        case .emojja: "open emojja"
        case .schedule: "open My Schedule"
        case .windowSwitch: "open Switch Window"
        case .poppa: "fire Poppa"
        }
    }

    public static func owner(of key: Hotkey, in config: Config, excluding edited: Self? = nil) -> Self? {
        allCases.first { $0 != edited && $0.configured(in: config) == key }
    }

    public func conflict(for key: Hotkey) -> String {
        switch self {
        case .leader, .alternateLeader: "\(key.display) is already a leader key."
        case .launcha: "\(key.display) already opens launcha."
        case .clipbawd: "\(key.display) already opens clipbawd."
        case .chatta: "\(key.display) already opens chatta."
        case .emojja: "\(key.display) already opens emojja."
        case .schedule: "\(key.display) already opens My Schedule."
        case .windowSwitch: "\(key.display) already opens Switch Window."
        case .poppa: "\(key.display) already fires Poppa."
        }
    }

    fileprivate func issue(conflict: Bool) -> ConfigIssue.Kind {
        switch self {
        case .leader: .invalidLeader
        case .alternateLeader: .invalidAlternateLeader
        case .launcha: conflict ? .launchaHotkeyConflict : .invalidLaunchaHotkey
        case .clipbawd: conflict ? .clipbawdHotkeyConflict : .invalidClipbawdHotkey
        case .chatta: conflict ? .chattaHotkeyConflict : .invalidChattaHotkey
        case .emojja: conflict ? .emojjaHotkeyConflict : .invalidEmojjaHotkey
        case .schedule: conflict ? .scheduleHotkeyConflict : .invalidScheduleHotkey
        case .windowSwitch: conflict ? .windowSwitchHotkeyConflict : .invalidWindowSwitchHotkey
        case .poppa: conflict ? .poppaHotkeyConflict : .invalidPoppaHotkey
        }
    }
}

/// Winners and diagnostics from the same walk, independent of macOS registration.
/// Precedence in a hand-written file: Ting's launcher keys, then micro-app hotkeys, window
/// commands, window layouts, quicklinks and last app shortcuts. A key that an earlier kind holds
/// is not registered for a later one, which gets a ConfigIssue.
public struct HotkeyAssignments: Sendable {
    public private(set) var launchers: [LauncherHotkey: Hotkey] = [:]
    public private(set) var applications: [AppShortcut] = []
    public private(set) var micros: [MicroShortcut] = []
    public private(set) var windows: [WindowShortcut] = []
    /// Layouts whose hotkey is registered, in config order.
    public private(set) var layouts: [WindowLayout] = []
    /// Why a layout's hotkey is not registered, by `WindowLayout.key` of its name.
    public private(set) var layoutProblems: [String: String] = [:]
    /// Quicklinks whose hotkey is registered, in config order.
    public private(set) var quicklinks: [Quicklink] = []
    /// Why a window command's hotkey is not registered, by command.
    public private(set) var windowProblems: [WindowCommand: String] = [:]
    public private(set) var issues: [ConfigIssue] = []

    public init(_ config: Config) {
        if config.leaders.isEmpty {
            issues.append(ConfigIssue(kind: .missingLeader, sequence: [], message: "No leader key yet."))
        }
        for slot in LauncherHotkey.allCases {
            guard let key = slot.configured(in: config) else { continue }
            if !key.isValid {
                issues.append(ConfigIssue(kind: slot.issue(conflict: false), sequence: [],
                    message: "\(key.display) cannot \(slot.role). Choose a key that is not a modifier."))
            } else if let owner = LauncherHotkey.owner(of: key, in: config), owner != slot {
                issues.append(ConfigIssue(kind: slot.issue(conflict: true), sequence: [], message: owner.conflict(for: key)))
            } else {
                launchers[slot] = key
            }
        }

        var microKeys: Set<Hotkey> = []
        for shortcut in config.microHotkeys {
            let reason: String
            if !shortcut.hasTarget {
                reason = "Name the micro-app to start."
            } else if let reserved = AppShortcutRules.reservedProblem(for: shortcut.hotkey, in: config) {
                reason = reserved.description
            } else if !microKeys.insert(shortcut.hotkey).inserted {
                reason = "\(shortcut.hotkey.display) already starts another micro-app."
            } else {
                micros.append(shortcut)
                continue
            }
            let name = shortcut.hasTarget ? shortcut.micro : "Micro-app hotkey \(shortcut.hotkey.display)"
            issues.append(ConfigIssue(kind: .microHotkey, sequence: [], message: "\(name): \(reason)"))
        }

        var windowCommands: Set<WindowCommand> = []
        var windowKeys: Set<Hotkey> = []
        for shortcut in config.windowManagement.shortcuts {
            let reason: String
            if windowCommands.contains(shortcut.command) {
                reason = "This command is assigned more than once."
            } else if let reserved = AppShortcutRules.reservedProblem(for: shortcut.hotkey, in: config) {
                reason = reserved.description
            } else if microKeys.contains(shortcut.hotkey) {
                // A micro-app hotkey in a hand-written file wins, as it does over app shortcuts.
                reason = AppShortcutRules.Problem.micro.description
            } else if windowKeys.contains(shortcut.hotkey) {
                reason = "A window shortcut is assigned more than once."
            } else {
                windowCommands.insert(shortcut.command)
                windowKeys.insert(shortcut.hotkey)
                windows.append(shortcut)
                continue
            }
            let message = "\(shortcut.command.title): \(reason)"
            windowProblems[shortcut.command] = message
            issues.append(ConfigIssue(kind: .windowHotkey, sequence: [], message: message))
        }

        var layoutKeys: Set<Hotkey> = []
        for layout in config.windowManagement.activeLayouts {
            guard let hotkey = layout.hotkey else { continue }
            let reason: String
            if let reserved = AppShortcutRules.reservedProblem(for: hotkey, in: config) {
                reason = reserved.description
            } else if microKeys.contains(hotkey) {
                reason = AppShortcutRules.Problem.micro.description
            } else if let window = windows.first(where: { $0.hotkey == hotkey }) {
                // A window command wins over a layout on the same key.
                reason = AppShortcutRules.Problem.window(window.command.title).description
            } else if let other = layouts.first(where: { $0.hotkey == hotkey }) {
                reason = WindowLayoutRules.conflict(layout: other.name)
            } else {
                layoutKeys.insert(hotkey)
                layouts.append(layout)
                continue
            }
            let message = "Layout \(layout.name): \(reason)"
            layoutProblems[WindowLayout.key(layout.name)] = message
            issues.append(ConfigIssue(kind: .layoutHotkey, sequence: [], message: message))
        }

        var linkKeys: Set<Hotkey> = []
        for link in config.quicklinks {
            guard let hotkey = link.hotkey else { continue }
            let reason: String
            if let reserved = AppShortcutRules.reservedProblem(for: hotkey, in: config) {
                reason = reserved.description
            } else if microKeys.contains(hotkey) {
                reason = AppShortcutRules.Problem.micro.description
            } else if let window = windows.first(where: { $0.hotkey == hotkey }) {
                reason = AppShortcutRules.Problem.window(window.command.title).description
            } else if let layout = layouts.first(where: { $0.hotkey == hotkey }) {
                reason = WindowLayoutRules.conflict(layout: layout.name)
            } else if !linkKeys.insert(hotkey).inserted {
                reason = "\(hotkey.display) already opens another quicklink."
            } else {
                quicklinks.append(link)
                continue
            }
            issues.append(ConfigIssue(kind: .quicklinkHotkey, sequence: [], message: "\(link.title): \(reason)"))
        }

        var ids: Set<String> = []
        var keys: Set<Hotkey> = []
        for shortcut in config.appHotkeys {
            let reason: String
            if !shortcut.hasValidTarget {
                reason = AppShortcutRules.Problem.invalidTarget.description
            } else if let reserved = AppShortcutRules.problem(for: shortcut.hotkey, in: config) {
                reason = reserved.description
            } else if let window = windows.first(where: { $0.hotkey == shortcut.hotkey }) {
                reason = AppShortcutRules.Problem.window(window.command.title).description
            } else if let layout = layouts.first(where: { $0.hotkey == shortcut.hotkey }) {
                reason = WindowLayoutRules.conflict(layout: layout.name)
            } else if ids.contains(shortcut.id) || keys.contains(shortcut.hotkey) {
                reason = "An application or shortcut is assigned more than once."
            } else {
                ids.insert(shortcut.id)
                keys.insert(shortcut.hotkey)
                applications.append(shortcut)
                continue
            }
            issues.append(ConfigIssue(kind: .appHotkey, sequence: [], message: "\(shortcut.name): \(reason)"))
        }
    }
}
