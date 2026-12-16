import Foundation

/// What a global shortcut set in launcha starts. An app also needs its retained path, so
/// its shortcut is saved with `AppShortcutRules.assign`.
public enum LaunchaShortcutTarget: Hashable, Sendable {
    case app(id: String)
    /// A micro-app id, as `microHotkeys` names it.
    case micro(String)
    case launcher(LauncherHotkey)
    /// A quicklink by its link, as `Config.quicklinks` holds it; the first one with that link.
    case quicklink(String)
}

/// Why launcha refuses a shortcut, in one line.
public struct LaunchaShortcutProblem: LocalizedError, Equatable, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Global shortcuts as launcha shows and edits them: apps, micro-apps, quicklinks and Ting's own panels.
public enum LaunchaShortcuts {
    /// The configured key of every target; the first entry of an app or a micro-app wins.
    public static func all(in config: Config) -> [LaunchaShortcutTarget: Hotkey] {
        var keys: [LaunchaShortcutTarget: Hotkey] = [:]
        for slot in LauncherHotkey.allCases {
            if let hotkey = slot.configured(in: config) { keys[.launcher(slot)] = hotkey }
        }
        for shortcut in config.microHotkeys where keys[.micro(shortcut.micro)] == nil {
            keys[.micro(shortcut.micro)] = shortcut.hotkey
        }
        for link in config.quicklinks where keys[.quicklink(link.link)] == nil {
            if let hotkey = link.hotkey { keys[.quicklink(link.link)] = hotkey }
        }
        for shortcut in config.appHotkeys where keys[.app(id: shortcut.id)] == nil {
            keys[.app(id: shortcut.id)] = shortcut.hotkey
        }
        return keys
    }

    /// Why `hotkey` cannot go to `target`. An app shortcut of the same key is no problem:
    /// it is removed on save (see `replaced`).
    public static func problem(for hotkey: Hotkey, target: LaunchaShortcutTarget, in config: Config) -> String? {
        if !hotkey.isValid { return AppShortcutRules.Problem.invalidKey.description }
        let launcher: LauncherHotkey?
        switch target {
        case .app: return AppShortcutRules.problem(for: hotkey, in: config)?.description
        case .micro, .quicklink: launcher = nil
        case .launcher(let slot): launcher = slot
        }
        if let owner = LauncherHotkey.owner(of: hotkey, in: config, excluding: launcher) { return owner.conflict(for: hotkey) }
        if let other = config.microHotkeys.first(where: { $0.hotkey == hotkey && target != .micro($0.micro) }) {
            return "\(hotkey.display) already starts \(other.micro)."
        }
        if let window = config.windowManagement.shortcuts.first(where: { $0.hotkey == hotkey }) {
            return "\(hotkey.display) already runs \(window.command.title)."
        }
        if let link = config.quicklinks.first(where: { $0.hotkey == hotkey && target != .quicklink($0.link) }) {
            return "\(hotkey.display) already opens \(link.title)."
        }
        return nil
    }

    /// The name of another app whose shortcut `hotkey` takes over.
    public static func replaced(by hotkey: Hotkey, target: LaunchaShortcutTarget, in config: Config) -> String? {
        config.appHotkeys.first { $0.hotkey == hotkey && target != .app(id: $0.id) }?.name
    }

    /// Sets the key of a micro-app, a quicklink or a panel and frees it from apps; nil removes it.
    /// A refused key changes nothing.
    public static func assign(_ hotkey: Hotkey?, to target: LaunchaShortcutTarget, in config: inout Config) throws {
        if case .app = target { throw AppShortcutRules.Problem.invalidTarget }
        if let hotkey {
            if let problem = problem(for: hotkey, target: target, in: config) { throw LaunchaShortcutProblem(message: problem) }
            config.appHotkeys.removeAll { $0.hotkey == hotkey }
        }
        switch target {
        case .app: break
        case .micro(let id): MicroShortcutRules.assign(hotkey, to: id, in: &config)
        case .launcher(let slot): slot.set(hotkey, in: &config)
        case .quicklink(let text):
            guard let index = config.quicklinks.firstIndex(where: { $0.link == text }) else { return }
            config.quicklinks[index].hotkey = hotkey
        }
    }
}

extension LauncherHotkey {
    public func set(_ hotkey: Hotkey?, in config: inout Config) {
        switch self {
        case .leader: config.leader = hotkey
        case .alternateLeader: config.alternateLeader = hotkey
        case .launcha: config.launcha.hotkey = hotkey
        case .clipbawd: config.clipbawd.hotkey = hotkey
        case .chatta: config.chatta.hotkey = hotkey
        case .emojja: config.emojja.hotkey = hotkey
        case .schedule: config.schedule.hotkey = hotkey
        }
    }
}
