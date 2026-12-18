// The real values of the agent prompt on this Mac: the format document inside Ting.app, the
// link of the running version, the micro-apps folder of the config and the Ting executable.
import AppKit
import TingCore

enum AgentPromptSource {
    /// The prompt of the running app. Reads nothing but the bundle and the environment.
    static func text(bundle: Bundle = .main,
                     environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let configURL = ConfigStore.defaultURL(environment: environment)
        return text(bundle: bundle, config: configURL,
                    micro: MicroAppStore.folderURL(configURL: configURL, environment: environment),
                    widgets: WidgaStore.folderURL(configURL: configURL, environment: environment))
    }

    static func text(bundle: Bundle = .main, config: URL, micro: URL, widgets: URL, maxTimeout: Int? = nil) -> String {
        AgentPrompt.text(formatDocument: formatDocument(bundle: bundle),
                         link: AgentPrompt.formatLink(version: version(bundle: bundle)),
                         config: config.standardizedFileURL.path, microAppsFolder: micro.standardizedFileURL.path,
                         widgetsFolder: widgets.standardizedFileURL.path, executable: executable(bundle: bundle),
                         maxTimeout: maxTimeout)
    }

    /// `Contents/Resources/FORMAT.md` when it is there and readable; nil for `swift run` and tests.
    static func formatDocument(bundle: Bundle) -> String? {
        guard let url = bundle.url(forResource: "FORMAT", withExtension: "md") else { return nil }
        let path = url.resolvingSymlinksInPath().path
        return FileManager.default.isReadableFile(atPath: path) ? path : nil
    }

    /// The marketing version of the bundle; without one (a SwiftPM build), the version of the
    /// source tree it was built from.
    static func version(bundle: Bundle) -> String {
        guard let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              !version.isEmpty else { return TingVersion.marketing }
        return version
    }

    /// The absolute path of the running Ting executable.
    static func executable(bundle: Bundle) -> String {
        let url = bundle.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Puts the text on `pasteboard`. Tests pass a private pasteboard, never the person's clipboard.
    static func copy(_ text: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
