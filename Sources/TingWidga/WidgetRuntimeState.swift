/// A resident reports only panel state. Source data stays in the renderer.
public enum WidgetRuntimeState: String, Codable, Sendable {
    case needsApproval, waiting, retrying, visible, hidden, hiddenByStyle, failed
    case invalidJSON, bindingFailed, tooLarge, invalidSize, timeout, stepFailed
    case accessibilityRequired, dockUnavailable
    case invalidRecord, streamEnded, launchFailed, missingPython, missingCommandLineTools, swiftBuildFailed

    public var failureDetail: String? {
        switch self {
        case .needsApproval, .waiting, .retrying, .visible, .hidden, .hiddenByStyle: nil
        case .accessibilityRequired: "Allow Ting to read Dock badges in Accessibility settings."
        case .dockUnavailable: "Could not read the Dock. Widga will retry automatically."
        case .failed: "The source could not produce a result."
        case .invalidJSON: "Expected valid JSON. Check source.decode and the program output."
        case .bindingFailed: "A field in the view could not be read. Check the template against the source data."
        case .tooLarge: "The result or the expanded view exceeds 1 MiB."
        case .invalidSize: "The panel must be between 1 and 8192 points on each side."
        case .timeout: "The micro-app exceeded its time limit."
        case .stepFailed: "A micro-app step failed. Check the program and its dependencies."
        case .invalidRecord: "Each stream line must be UTF-8 and at most 1 MiB."
        case .streamEnded: "The stream ended. Widga will reconnect automatically."
        case .launchFailed: "The stream could not start. Widga will retry automatically."
        case .missingCommandLineTools: "Install Command Line Tools with xcode-select --install and reload Widga."
        case .swiftBuildFailed: "Swift compilation failed. Check the source and reload Widga."
        case .missingPython: "Install Python 3 and reload Widga."
        }
    }

    public var canRetry: Bool {
        switch self {
        case .accessibilityRequired, .dockUnavailable, .failed, .timeout, .stepFailed, .invalidJSON, .tooLarge, .bindingFailed: true
        default: false
        }
    }
}
