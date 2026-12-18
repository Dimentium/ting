import Foundation

public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general, activation, bindings, quicklinks, windows, schedule, clipbawd, chatta, emojja, microApps, widga, advanced
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .general: "General"
        case .activation: "Keys & Launch"
        case .bindings: "Bindings"
        case .quicklinks: "Quicklinks"
        case .windows: "Windows"
        case .schedule: "My Schedule"
        case .clipbawd: "Clipbawd"
        case .chatta: "Chatta"
        case .emojja: "Emojja & Poppa"
        case .microApps: "Micro-apps"
        case .widga: "Widga"
        case .advanced: "Advanced"
        }
    }
    public var symbol: String {
        switch self {
        case .general: "gearshape"
        case .activation: "command"
        case .bindings: "keyboard"
        case .quicklinks: "link"
        case .windows: "rectangle.split.2x1"
        case .schedule: "calendar"
        case .clipbawd: "list.clipboard"
        case .chatta: "sparkles"
        case .emojja: "face.smiling"
        case .microApps: "square.stack.3d.up"
        case .widga: "rectangle.3.group"
        case .advanced: "wrench.and.screwdriver"
        }
    }
}

/// Search points to real sections, rather than matching only category names.
public struct SettingsSearchItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let page: SettingsPage
    public let title: String
    public let keywords: String
}

public enum SettingsCatalog {
    public static let items: [SettingsSearchItem] = [
        .init(id: "appearance", page: .general, title: "Appearance and theme", keywords: "system light dark theme preset palette color accent panel header selecta text size scale font bigger larger smaller zoom"),
        .init(id: "system", page: .general, title: "Login and menu bar", keywords: "launch startup icon system"),
        .init(id: "sound", page: .general, title: "Sound and volume", keywords: "ting audio mute play wake output bluetooth airpods headphones late delay"),
        .init(id: "updates", page: .general, title: "Updates and version", keywords: "automatic check homebrew sparkle"),
        .init(id: "activation", page: .activation, title: "Leader keys and menu delay", keywords: "activation second alternate unknown shake close shortcut hotkey"),
        .init(id: "extended-keys", page: .activation, title: "Extended key capture (HID)", keywords: "stop again undo cut copy paste find f21 f22 f23 f24 hid input monitoring karabiner special extra keyboard keys"),
        .init(id: "emojja", page: .emojja, title: "Emojja emoji picker", keywords: "emoji emojis symbols smiley picker skin tone hotkey characters"),
        .init(id: "poppa", page: .emojja, title: "Poppa confetti", keywords: "confetti party popper celebrate celebration burst cannon emoji sets palette colors gravity spread hotkey screen display monitor skin tone reduce motion"),
        .init(id: "launcha", page: .activation, title: "launcha", keywords: "hotkey double tap interval calculator converter units dates protected folders desktop documents downloads icloud drive cloud search access rank ranking frequent usage switch switching running open apps windows window titles fuzzy system settings preferences panes wifi bluetooth sound shortcuts automation app shortcut hide toggle second press keyboard layout russian ukrainian cyrillic wrong language files"),
        .init(id: "launcha-ignore", page: .activation, title: "Ignored files", keywords: "launcha file search ignore exclude skip hide patterns glob node_modules pycache gitignore global excludesfile git repository folders"),
        .init(id: "bindings", page: .bindings, title: "Bindings and app shortcuts", keywords: "sequence group application key url open direct hotkey conflict window resize move"),
        .init(id: "quicklinks", page: .quicklinks, title: "Quicklinks", keywords: "link url bookmark deeplink deep link file folder alias open with browser app hotkey shortcut launcha search"),
        .init(id: "windows", page: .windows, title: "Window management", keywords: "window resize move half quarter third two thirds maximize height width center restore display monitor screen hotkey shortcut gap tile respect stage manager recent apps strip layout layouts profile save restore arrangement"),
        .init(id: "window-switch", page: .windows, title: "Switch Window", keywords: "switch window windows open list search find raise focus minimized spaces hotkey shortcut accessibility"),
        .init(id: "schedule", page: .schedule, title: "My Schedule calendars", keywords: "calendar events agenda availability free busy daily plan today upcoming permission access select"),
        .init(id: "schedule-hotkey", page: .schedule, title: "My Schedule hotkey", keywords: "schedule calendar agenda open global hotkey shortcut key"),
        .init(id: "schedule-selecta", page: .schedule, title: "Now and Next in Selecta",
              keywords: "schedule calendar leader meeting join open shortcut hotkey record show hide event titles privacy " +
                  "position top bottom target keep current visible duration percentage"),
        .init(id: "schedule-servers", page: .schedule, title: "Meeting servers", keywords: "schedule calendar meeting self-hosted custom server host domain conference jitsi trueconf zoom webex teams"),
        .init(id: "clipbawd", page: .clipbawd, title: "Clipboard and hotkey", keywords: "clipbawd enable recording copy paste plain text rich formatting image video markdown"),
        .init(id: "storage", page: .clipbawd, title: "Clipboard history storage", keywords: "persistent persistence disk memory count size megabytes mib mb days age retention clear limit"),
        .init(id: "privacy", page: .clipbawd, title: "Clipboard privacy and exclusions", keywords: "never keep apps prefixes passwords private windows incognito browser automation permission"),
        .init(id: "links", page: .clipbawd, title: "Link previews", keywords: "clipboard clipbawd fetch titles icons images network"),
        .init(id: "chatta", page: .chatta, title: "Chatta agent chat", keywords: "chatta ai agent chat acp antigravity codex claude pi kimi gemini opencode model effort hotkey idle timeout sandbox tools web search configure text size font zoom scale bigger smaller send return enter key"),
        .init(id: "micro-apps", page: .microApps, title: "Micro-apps and permissions", keywords: "folder yaml errors broken reload agent prompt accessibility automation timeout max width text font size panel result"),
        .init(id: "widga", page: .widga, title: "Widga widgets and layout", keywords: "widgets bar desktop panel folder yaml status enable disable layout notch clock reload configure agent prompt renderer"),
        .init(id: "config", page: .advanced, title: "Configuration file", keywords: "json path location finder editor reload ting_config"),
        .init(id: "backup", page: .advanced, title: "Import and export", keywords: "backup configuration json restore"),
    ]

    public static func search(_ query: String) -> [SettingsSearchItem] {
        let words = NameMatcher.words(in: NameMatcher.fold(query))
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let haystack = NameMatcher.fold("\(item.title) \(item.page.title) \(item.keywords)")
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}
