import BobukSystem
import BobukUI
import SwiftUI
import TingCore
import TingWidga

struct WidgaSection: View {
    let openMicroApp: (String) -> Void
    @Environment(AppModel.self) private var model
    @State private var folderError: String?

    @State private var requestingTools = false
    @State private var toolsNotice: String?

    private var entries: [WidgetCatalog.Entry] { model.widgaCatalog?.entries ?? [] }

    private func retryBadges() {
        for (id, state) in model.widgaStates where state == .accessibilityRequired {
            model.retryWidget(id)
        }
    }

    var body: some View {
        Section {
            SettingsToggle("Use Widga", detail: "Widgets can start previously approved micro-apps immediately and keep running them in the background, even while hidden.",
                           isOn: model.binding(\.widga.enabled))
            LabeledContent("Folder") {
                Text(model.widgaStore.displayPath).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
            if model.widgaStates.values.contains(.missingCommandLineTools) {
                LabeledContent("Command Line Tools") {
                    Button("Install…") {
                        requestingTools = true
                        Task {
                            let request = ChildProcessRequest(executable: "/usr/bin/xcode-select", arguments: ["--install"], timeLimit: 10)
                            let result = await ChildProcess.run(request)
                            requestingTools = false
                            toolsNotice = result.end == .exited(0)
                                ? "Finish installation in macOS, then click Reload."
                                : "If tools are installed, click Reload. Otherwise run xcode-select --install in Terminal."
                        }
                    }
                    .disabled(requestingTools)
                }
                Text(toolsNotice ?? "A widget needs Apple’s developer tools. Install them, then click Reload.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if entries.contains(where: { $0.definition?.source.isBadges == true }) {
                AccessibilitySettingsRow()
                    .onChange(of: model.accessibility.access.isTrusted) { _, trusted in
                        if trusted { retryBadges() }
                    }
                Text("Ting uses its Accessibility permission to read application badges from the Dock.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let catalog = model.widgaCatalog {
                WidgaOutline(catalog: catalog, openMicroApp: openMicroApp)
                if let issue = catalog.folderIssue {
                    Text(issue.message).font(.caption).foregroundStyle(Color.tingAmber)
                }
                if let issue = catalog.stylesIssue {
                    Text("styles.yaml:\(issue.line ?? 1): \(issue.message)")
                        .font(.caption).foregroundStyle(Color.tingAmber).textSelection(.enabled)
                }
                if let issue = catalog.layoutIssue {
                    Label("layout.yaml:\(issue.line ?? 1): \(issue.message)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Color.tingAmber)
                        .textSelection(.enabled)
                }
                if !catalog.issues.isEmpty {
                    Text("\(catalog.issues.count) catalog issue(s). Block files are checked without running micro-apps.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Open Folder") { folderError = model.openWidgaFolder() }.help("Open Folder in Finder")
                Button("Configure with Chatta") { model.openChatta(mode: .configure, setupPrompt: model.agentPrompt) }
                    .help("Ask Chatta to help edit Widga blocks and layout.")
                Button("Copy Prompt") { model.copyAgentPrompt() }
                Spacer()
                Button(model.widgaEditing ? "Done Dragging" : "Drag Widgets") {
                    model.setWidgaEditing(!model.widgaEditing)
                }
                .disabled(!model.hasActiveWidgaBlocks)
                .help("Drag any widget to move its tree. Hold ⌥ to reveal hidden blocks. Ting saves the root position to layout.yaml.")
                Button("Reload") { model.reloadWidgaCatalog() }
            }
            if model.widgaEditing {
                Label("Hold ⌥ Option to show hidden blocks while dragging.", systemImage: "eye.slash")
                    .font(.caption).foregroundStyle(.secondary)
                Label("Hover to highlight the root in green and linked widgets in yellow. Drag any member to move the tree.",
                      systemImage: "hand.draw")
                    .font(.caption).foregroundStyle(Color.tingAmber)
            }
            if let folderError {
                Text(folderError).font(.caption).foregroundStyle(Color.tingAmber)
            }
            Text("Click a micro-app name to review its code or revoke approval in Micro-apps.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { SettingsSectionTitle("Widga") }
    }
}
