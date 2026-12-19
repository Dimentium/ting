import Foundation

/// The agent prompt: a ready English text for a coding agent (Claude Code, Codex, pi, …) that
/// says how to change Ting: micro-apps, libraries and bindings. The person adds their own task
/// after its last line.
///
/// Pure logic: the menu item, the Settings button and `Ting --agent-prompt` all give these values
/// and get the same text.
public enum AgentPrompt {
    public static let option = "--agent-prompt"
    public static let toast = "Agent prompt copied"

    /// `arguments` are the process arguments without the program name. True when they ask for the prompt.
    public static func handles(_ arguments: [String]) -> Bool {
        arguments.first == option
    }

    /// The raw GitHub file of the format document at the tag of `version`, e.g.
    /// `https://raw.githubusercontent.com/bobuk-io/ting/v0.4.0/docs/micro-apps/FORMAT.md`.
    /// A run without a bundle passes `TingVersion.marketing`, the version of its source tree.
    public static func formatLink(version: String) -> String {
        "https://raw.githubusercontent.com/bobuk-io/ting/v\(version)/docs/micro-apps/FORMAT.md"
    }

    /// The guide for configuring Ting, next to FORMAT.md in the app or in the repository.
    public static func guide(forFormat path: String) -> String {
        (path as NSString).deletingLastPathComponent + "/CONFIGURING.md"
    }

    /// The link of the guide: `docs/CONFIGURING.md` at the same tag as the format link.
    public static func guideLink(forFormatLink link: String) -> String {
        link.replacingOccurrences(of: "docs/micro-apps/FORMAT.md", with: "docs/CONFIGURING.md")
    }

    public static func text(formatDocument: String?, link: String, config: String, microAppsFolder: String,
                            widgetsFolder: String, executable: String, maxTimeout: Int? = nil) -> String {
        let guideLink = guideLink(forFormatLink: link)
        let read: String
        if let formatDocument {
            read = "1. Read the guide `\(guide(forFormat: formatDocument))` and follow it; if it cannot be read, use \(guideLink) instead. " +
                "For micro-apps it points to the format document `\(formatDocument)` (or \(link))."
        } else {
            read = "1. Read the guide \(guideLink) and follow it. For micro-apps it points to the format document \(link)."
        }
        let folder = shellQuoted(microAppsFolder)
        let bin = (executable as NSString).deletingLastPathComponent
        // Even the default config path can select an isolated profile via TING_CONFIG.
        let environment = microAppsFolder == config + ".micro" ? "TING_CONFIG=\(shellQuoted(config))" : "env -u TING_CONFIG"
        let micro = "\(environment) \(shellQuoted(bin + "/ting-micro"))"
        let libs = shellQuoted(microAppsFolder + "/libs")
        let check = "\(shellQuoted(bin + "/ting-widgets")) check --folder \(shellQuoted(widgetsFolder))"
        let timeout = maxTimeout.map { " --max-timeout \($0)" } ?? ""
        let timeoutNote = maxTimeout == nil ? " If microApps.maxTimeout is set in the active config, append --max-timeout with its value." : ""
        let widgetGuide = formatDocument.map { "`\(($0 as NSString).deletingLastPathComponent)/WIDGETS.md`" }
            ?? link.replacingOccurrences(of: "docs/micro-apps/FORMAT.md", with: "docs/widgets/WIDGETS.md")
        return [
            "Change my Ting setup. Ting is a leader-key launcher for macOS with YAML micro-apps and Widga widgets.",
            "Active profile uses config `\(config)`, micro-apps folder `\(microAppsFolder)` and widget folder `\(widgetsFolder)`.",
            "Inspect existing files first. Resolve conflicting paths before editing. Preserve unrelated files, comments, IDs and settings.",
            "",
            read,
            "2. For Widga or a micro-app used by a block, read \(widgetGuide). Use one ting.widga.block/1 file per block and layout.yaml (ting.widga.layer/1) for placement.",
            "For a visibility shortcut prefer a Selecta binding. For a Launcha toggle set launcha: true on the widget in layout.yaml. In a micro-app launched in Ting use the widga step (show, hide, toggle, status) with a widget ID from layout.yaml or widga for all. Never put control steps in a background source. Use hidden: true for source-only micro-apps to omit them from Launcha.",
            "3. Before implementing a data source, briefly explain the approach, dependencies, update mechanism, persistent processes and permissions. Proceed unless a real trade-off needs my decision. Prefer built-ins, reuse and reliable events over frequent polling.",
            "4. Write each micro-app as one file named `<id>.yaml` with a kebab-case id in a temporary folder. Check with `\(micro) check --libs \(libs) <file>` until it reports no problem (exit 0). Install in the micro-apps folder `\(microAppsFolder)`, e.g. `mkdir -p \(folder) && mv <file> \(folder)/`.",
            "5. Change config.json only for the bindings and settings I ask for. If changed, run `\(micro) check-config`.",
            "6. After installation, recheck changed micro-apps in place. For any Widga change, including a referenced micro-app, run `\(check) --micro-dir \(folder)\(timeout)`. Only omit --micro-dir when the folder is absent and every source is built in.\(timeoutNote)",
            "7. Validate the actual profile, never a merged or substitute catalog. Verify requested placements (placed) and order. Report checks, failures and remaining steps including Use Widga and Ting Settings → Micro-apps → Review. Static checks do not prove live behavior.",
            "8. Never put API keys into files or change ~/Library/Application Support/Ting/. Do not execute micro-apps, contact services, edit approvals or grant permissions to validate changes.",
            "",
            "My task: ",
        ].joined(separator: "\n")
    }

    /// A path for the shell, in single quotes; a single quote inside becomes `'\''`.
    public static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
