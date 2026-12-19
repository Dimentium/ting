import AppKit
import SwiftUI
import TingCore

struct WindowSettingsView: View {
    /// Identifier of a marker view inside the form; layout tests find the form's scroll view through it.
    static let formMarker = NSUserInterfaceItemIdentifier("io.bobuk.ting.settings.windows-form")
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                let access = model.accessibility.access
                LabeledContent("Accessibility") {
                    HStack(spacing: 8) {
                        if access.isTrusted {
                            Label("Allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        } else {
                            Text("Not allowed").foregroundStyle(Color.tingAmber)
                            Button("Allow…") { model.accessibility.show() }
                        }
                    }
                }
                .background(SettingsFormMarker(id: WindowSettingsView.formMarker))
                .onAppear { access.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    access.refresh()
                }
                Text("macOS lets Ting move and resize other apps' windows only with Accessibility. Moving windows does not need Input Monitoring.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Gap") {
                    HStack {
                        Slider(value: model.binding(\.windowManagement.gap),
                               in: WindowManagementSettings.gapRange, step: 1)
                            .frame(width: 180)
                        Text("\(Int(model.config.windowManagement.gap)) pt")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .leading)
                    }
                }
                Text("The same gap is used at display edges and between adjacent tiles.")
                    .font(.caption).foregroundStyle(.secondary)
                SettingsToggle("Respect Stage Manager",
                               detail: "Leave room for recent apps when macOS is set to show them.",
                               isOn: model.binding(\.windowManagement.respectStageManager))
                    .toggleStyle(.checkbox)
            } header: { SettingsSectionTitle("Layout") }
            .id("windows")

            Section {
                LabeledContent("Hotkey") { WindowSwitchHotkeyField() }
                Text("Lists the open windows of every app: type to filter, ↑↓ to choose, Return to switch. "
                    + "It needs Accessibility. Windows on another Space or in full screen show as one row per app, which goes to that app.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { SettingsSectionTitle("Switch Window") }
            .id("window-switch")

            WindowLayoutsSection()

            commandSection("Halves", commands: [.leftHalf, .rightHalf, .topHalf, .bottomHalf])
            commandSection("Quarters", commands: [.topLeftQuarter, .topRightQuarter,
                                                   .bottomLeftQuarter, .bottomRightQuarter])
            commandSection("Thirds", commands: [.firstThird, .centerThird, .lastThird,
                                                .firstTwoThirds, .centerTwoThirds, .lastTwoThirds, .cycleThirds])
            commandSection("Width", commands: [.smallerWidth, .largerWidth, .cycleLeftWidth, .cycleRightWidth])
            commandSection("Position and Displays", commands: [.maximize, .maximizeHeight, .maximizeWidth, .center, .restore,
                                                                 .previousDisplay, .nextDisplay])
        }
        .tingSettingsForm()
    }

    private func commandSection(_ title: String, commands: [WindowCommand]) -> some View {
        Section {
            ForEach(commands) { command in
                LabeledContent {
                    ShortcutRecorderField(
                        target: .window(command), title: command.title,
                        hotkey: model.config.windowManagement.shortcuts.first { $0.command == command }?.hotkey,
                        problem: model.windowHotkeyProblem(command),
                        clear: { try model.setWindowHotkey(command, hotkey: nil) })
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(command.title)
                        Text(command.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { SettingsSectionTitle(title) }
    }
}

/// Records the direct hotkey of a window command or a layout; the model saves it while recording.
private struct ShortcutRecorderField: View {
    let target: HotkeyRecording.Target
    let title: String
    let hotkey: Hotkey?
    let problem: String?
    let clear: () throws -> Void
    @Environment(AppModel.self) private var model
    @State private var recording = HotkeyRecording()
    @State private var clearError: String?

    var body: some View {
        let isRecording = recording.isRecording
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    if isRecording {
                        recording.cancel()
                    } else {
                        clearError = nil
                        recording.start(model: model, for: target)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isRecording {
                            Circle().fill(Color.tingAmber).frame(width: 7, height: 7)
                            let preview = recording.preview
                            Text(preview.isEmpty ? "Press a key…" : preview)
                                .foregroundStyle(preview.isEmpty ? Color.tingMuted : Color.tingInk)
                        } else if let hotkey {
                            Text(hotkey.display)
                        } else {
                            Text("Not set").foregroundStyle(Color.tingMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 9)
                    .frame(width: 145, height: 26)
                    .contentShape(Rectangle())
                    .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? Color.tingAmber : Color.tingInk.opacity(0.12),
                                      style: StrokeStyle(lineWidth: isRecording ? 1.5 : 1,
                                                         dash: isRecording ? [4, 3] : [])))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hotkey.map { "\(title) hotkey \($0.display). Click to change." }
                                    ?? "Record a hotkey for \(title)")
                if hotkey != nil, !isRecording {
                    Button("Clear") {
                        do {
                            try clear()
                            clearError = nil
                        } catch {
                            clearError = error.localizedDescription
                        }
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Clear the \(title) hotkey")
                }
            }
            if let warning = recording.warning ?? clearError ?? problem, !isRecording {
                Text(warning).font(.caption2).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let warning = recording.warning {
                Text(warning).font(.caption2).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { recording.cancel() }
        .onChange(of: hotkey) { recording.cancel() }
    }
}

/// Settings › Windows › Layouts: save the open windows under a name, rename, give a hotkey,
/// update and delete.
private struct WindowLayoutsSection: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var isSaving = false

    var body: some View {
        let layouts = model.config.windowManagement.layouts
        Section {
            ForEach(Array(layouts.enumerated()), id: \.offset) { _, layout in
                WindowLayoutRow(layout: layout, isSaving: $isSaving, error: $error)
            }
            HStack {
                Button("Save Current Windows…", action: saveNew).disabled(isSaving)
                if isSaving { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.issues.filter { $0.kind == .layoutName }, id: \.message) { issue in
                Label(issue.message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("A layout keeps where each window of every app is, on which display. A leader binding "
                + "(Window › Layout) or the layout's hotkey puts the windows back and opens apps that are not running. "
                + "Minimized and full-screen windows and windows on other Spaces are not saved. It needs Accessibility.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: { SettingsSectionTitle("Layouts") }
        .id("window-layouts")
    }

    private func saveNew() {
        error = nil
        guard let name = LayoutPrompts.askName() else { return }
        if let existing = model.config.windowManagement.layout(named: name),
           !LayoutPrompts.confirm("Replace the layout \(existing.name)?",
                                  detail: "Its windows are replaced with the windows open now. Its hotkey and bindings stay.",
                                  button: "Replace") { return }
        save(name)
    }

    private func save(_ name: String) {
        isSaving = true
        Task {
            defer { isSaving = false }
            do { try await model.saveLayout(named: name) } catch { self.error = error.localizedDescription }
        }
    }
}

private struct WindowLayoutRow: View {
    let layout: WindowLayout
    @Binding var isSaving: Bool
    @Binding var error: String?
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                ShortcutRecorderField(target: .layout(layout.name), title: layout.name, hotkey: layout.hotkey,
                                      problem: model.layoutHotkeyProblem(layout.name),
                                      clear: { try model.setLayoutHotkey(layout.name, hotkey: nil) })
                Button("Update", action: update).controlSize(.small).disabled(isSaving)
                    .help("Save the windows open now in this layout")
                    .accessibilityLabel("Update \(layout.name) with the windows open now")
                Button(role: .destructive, action: delete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete this layout")
                    .accessibilityLabel("Delete the layout \(layout.name)")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .onSubmit(rename)
                    .accessibilityLabel("Layout name")
                Text("\(layout.windows.count) window\(layout.windows.count == 1 ? "" : "s") of \(layout.apps.count) app\(layout.apps.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { draft = layout.name }
        .onChange(of: layout.name) { draft = layout.name }
    }

    private func rename() {
        guard draft != layout.name else { return }
        do {
            try model.renameLayout(layout.name, to: draft)
            error = nil
        } catch {
            self.error = error.localizedDescription
            draft = layout.name
        }
    }

    private func update() {
        error = nil
        isSaving = true
        let name = layout.name
        Task {
            defer { isSaving = false }
            do { try await model.saveLayout(named: name) } catch { self.error = error.localizedDescription }
        }
    }

    private func delete() {
        guard LayoutPrompts.confirm("Delete the layout \(layout.name)?",
                                    detail: "Leader bindings that restore it stay and report that the layout is missing.",
                                    button: "Delete") else { return }
        model.deleteLayout(layout.name)
    }
}

@MainActor
private enum LayoutPrompts {
    /// Asks for the name of a new layout; nil when cancelled or empty.
    static func askName() -> String? {
        let alert = NSAlert()
        alert.messageText = "Save Current Windows"
        alert.informativeText = "Name the layout, for example work-laptop."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Layout name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func confirm(_ message: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// An empty AppKit view with an identifier, so tests can find the scroll view that holds a form.
struct SettingsFormMarker: NSViewRepresentable {
    let id: NSUserInterfaceItemIdentifier

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = id
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
