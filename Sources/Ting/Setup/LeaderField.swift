// Record any non-modifier key, alone or with modifiers.
import AppKit
import SwiftUI
import TingCore
import BobukSystem

@MainActor
@Observable
final class HotkeyRecording: HotkeyRecordingOwner {
    /// What the recorded key is for: a Ting key, a local schedule action, a micro-app, a window command or a layout.
    enum Target: Equatable {
        case launcher(LauncherHotkey)
        case schedule(ScheduleShortcutAction)
        case micro(String)
        case window(WindowCommand)
        /// A saved window layout, by name.
        case layout(String)
        /// A quicklink by its index in `Config.quicklinks`; nil for a new one, which gets the key through `onRecord`.
        case quicklink(Int?)
    }

    /// Takes the key of a new quicklink instead of saving it.
    @ObservationIgnored var onRecord: ((Hotkey) -> Void)?

    private(set) var isRecording = false
    private(set) var preview = ""
    private(set) var warning: String?
    @ObservationIgnored private let monitor = KeyMonitor()
    @ObservationIgnored private var model: AppModel?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var target = Target.launcher(.leader)

    func start(model: AppModel, target: LauncherHotkey = .leader) {
        start(model: model, for: .launcher(target))
    }

    func start(model: AppModel, command: WindowCommand) {
        start(model: model, for: .window(command))
    }

    func start(model: AppModel, schedule action: ScheduleShortcutAction) {
        start(model: model, for: .schedule(action))
    }

    func start(model: AppModel, for target: Target) {
        // Starting again first stops this recording's monitor and observer.
        stopListening()
        self.model = model
        self.target = target
        isRecording = true
        preview = ""
        warning = nil
        // Cancels any other recording and keeps the hotkeys off until this one ends.
        model.beginHotkeyRecording(self)
        monitor.start { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        // Stop, Again and other keys that macOS never reports, while extended key capture is on.
        model.listenForExtendedKeys(self) { [weak self] event in
            guard event.pressed else { return }
            self?.consider(event.hotkey)
        }
        // Leaving Ting stops recording, so the old shortcut never stays switched off.
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    func cancel() {
        guard isRecording else { return }
        isRecording = false
        preview = ""
        stopListening()
        model?.endHotkeyRecording(self)
    }

    private func stopListening() {
        monitor.stop()
        model?.stopListeningForExtendedKeys(self)
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let modifiers = ModifierSet(event.modifierFlags).subtracting(.function)
        switch event.type {
        case .flagsChanged:
            // Modifiers may be held as part of a combination, but are never leaders alone.
            preview = modifiers.symbols
            return nil
        case .keyDown:
            consider(.combo(keyCode: event.keyCode, modifiers: modifiers))
            return nil
        default:
            return event
        }
    }

    private func consider(_ hotkey: Hotkey) {
        guard isRecording else { return }
        if case .combo(let keyCode, _) = hotkey, KeyCodes.name(for: keyCode) == nil || !hotkey.isValid {
            warning = "A modifier alone cannot \(role). Press any other key."
        } else if let conflict = conflict(for: hotkey) {
            warning = conflict + " Press another key."
        } else {
            finish(hotkey)
        }
    }

    private var role: String {
        switch target {
        case .launcher(let launcher): launcher.role
        case .schedule(.openEvent): "open a schedule event"
        case .schedule(.joinMeeting): "join a meeting"
        case .micro: "start a micro-app"
        case .window: "move a window"
        case .layout: "restore a window layout"
        case .quicklink: "open a quicklink"
        }
    }

    private func conflict(for hotkey: Hotkey) -> String? {
        guard let config = model?.config else { return nil }
        switch target {
        case .launcher(let launcher):
            return LauncherHotkey.owner(of: hotkey, in: config, excluding: launcher)?.conflict(for: hotkey)
        case .schedule(let action):
            return ScheduleShortcutRules.problem(for: hotkey, action: action, in: config)
        case .micro(let micro):
            return MicroShortcutRules.problem(for: hotkey, micro: micro, in: config)
        case .window(let command):
            return WindowShortcutRules.problem(for: hotkey, command: command, in: config)?.description
        case .layout(let name):
            return WindowLayoutRules.problem(for: hotkey, layout: name, in: config)?.description
        case .quicklink(let index):
            return QuicklinkRules.problem(for: hotkey, at: index, in: config)
        }
    }

    private func finish(_ hotkey: Hotkey) {
        warning = nil
        if case .quicklink(let index) = target {
            guard let index else {
                onRecord?(hotkey)
                return cancel()
            }
            do {
                try model?.setQuicklinkHotkey(hotkey, at: index)
                cancel()
            } catch {
                warning = error.localizedDescription
            }
            return
        }
        if case .window(let command) = target {
            // Saved while still recording, so an OS conflict is probed with Ting's keys off;
            // a refused key keeps recording and shows why.
            do {
                try model?.setWindowHotkey(command, hotkey: hotkey)
                cancel()
            } catch {
                warning = error.localizedDescription
            }
            return
        }
        if case .layout(let name) = target {
            do {
                try model?.setLayoutHotkey(name, hotkey: hotkey)
                cancel()
            } catch {
                warning = error.localizedDescription
            }
            return
        }
        cancel()
        switch target {
        case .launcher(.leader): model?.setLeader(hotkey)
        case .launcher(.alternateLeader): model?.update { $0.alternateLeader = hotkey }
        case .launcher(.launcha): model?.setLaunchaHotkey(hotkey)
        case .launcher(.clipbawd): model?.setClipbawdHotkey(hotkey)
        case .launcher(.chatta): model?.setChattaHotkey(hotkey)
        case .launcher(.emojja): model?.setEmojjaHotkey(hotkey)
        case .launcher(.schedule): model?.setScheduleHotkey(hotkey)
        case .launcher(.windowSwitch): model?.setWindowSwitchHotkey(hotkey)
        case .launcher(.poppa): model?.setPoppaHotkey(hotkey)
        case .schedule(let action): model?.setScheduleShortcut(action, hotkey: hotkey)
        case .micro(let micro): model?.setMicroHotkey(hotkey, for: micro)
        case .window, .layout, .quicklink: break
        }
    }
}

/// Large "press your leader" surface, used in Welcome and General settings.
struct LeaderField: View {
    @Environment(AppModel.self) private var model
    @State private var recording = HotkeyRecording()
    var alternate = false
    var large = false
    /// Welcome starts listening at once: the user just presses the leader.
    var autoStart = false

    var body: some View {
        let target: LauncherHotkey = alternate ? .alternateLeader : .leader
        let key = target.configured(in: model.config)
        let name = alternate ? "Second leader key" : "Leader key"
        let isRecording = recording.isRecording
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if isRecording { recording.cancel() } else { recording.start(model: model, target: target) }
            } label: {
                HStack(spacing: 10) {
                    if isRecording {
                        Circle().fill(Color.tingAmber).frame(width: 7, height: 7)
                        let preview = recording.preview
                        Text(preview.isEmpty ? "Press your leader…" : preview)
                            .foregroundStyle(preview.isEmpty ? Color.tingMuted : Color.tingInk)
                    } else if let hotkey = key {
                        Text(hotkey.display)
                    } else {
                        Text("Click to record").foregroundStyle(Color.tingMuted)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: large ? 20 : 13, weight: .semibold, design: .monospaced))
                .padding(.horizontal, large ? 16 : 10)
                .frame(minWidth: large ? 0 : 200, maxWidth: large ? .infinity : 200)
                .frame(height: large ? 56 : 28)
                .contentShape(Rectangle())
                .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: large ? 10 : 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: large ? 10 : 6, style: .continuous)
                    .strokeBorder(isRecording ? Color.tingAmber : Color.tingInk.opacity(0.12),
                                  style: StrokeStyle(lineWidth: isRecording ? 1.5 : 1, dash: isRecording ? [4, 3] : [])))
            }
            .buttonStyle(.plain)
            .onAppear { if autoStart && model.config.leaders.isEmpty { recording.start(model: model, target: target) } }
            .onDisappear { recording.cancel() }
            // The config file changed the leader while recording: show the new one.
            .onChange(of: key) { recording.cancel() }
            .accessibilityLabel(key.map { "\(name) \($0.display). Click to change." } ?? "Record \(name)")

            if let warning = recording.warning {
                hint(warning, symbol: "exclamationmark.triangle", color: .tingAmber)
            } else if let problem = model.leaderProblem(alternate: alternate), !isRecording {
                hint(problem, symbol: "exclamationmark.triangle", color: .tingAmber)
            } else if large {
                Text("Press any key: Home, Space, A, F13, or a combination such as ⌥⇧⌘F. Modifiers alone cannot be leaders.")
                    .font(.caption).foregroundStyle(Color.tingMuted)
            }
        }
    }

    private func hint(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Records the separate launcha hotkey. It starts unset; Clear removes it.
struct LaunchaHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .launcha) }
}

/// Records the clipbawd hotkey. It starts unset; Clear removes it.
struct ClipbawdHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .clipbawd) }
}

/// Records the Chatta hotkey. It starts unset; Clear removes it.
struct ChattaHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .chatta) }
}

/// Records the Emojja hotkey. It starts unset; Clear removes it.
struct EmojjaHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .emojja) }
}

/// Records the hotkey that opens My Schedule. It starts unset; Clear removes it.
struct MyScheduleHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .schedule) }
}

/// Records the hotkey that opens Switch Window. It starts unset; Clear removes it.
struct WindowSwitchHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .windowSwitch) }
}

/// Records the hotkey that fires Poppa. It starts unset; Clear removes it.
struct PoppaHotkeyField: View {
    var body: some View { WindowHotkeyField(target: .poppa) }
}

/// The hotkey of a Ting window (launcha, clipbawd, chatta, emojja, My Schedule or Switch Window) or Poppa.
private struct WindowHotkeyField: View {
    let target: LauncherHotkey
    @Environment(AppModel.self) private var model
    @State private var recording = HotkeyRecording()

    private var name: String {
        switch target {
        case .clipbawd: "Clipbawd"
        case .chatta: "Chatta"
        case .emojja: "Emojja"
        case .schedule: "My Schedule"
        case .windowSwitch: "Switch Window"
        case .poppa: "Poppa"
        default: "launcha"
        }
    }
    private var hotkey: Hotkey? {
        switch target {
        case .clipbawd: model.config.clipbawd.hotkey
        case .chatta: model.config.chatta.hotkey
        case .emojja: model.config.emojja.hotkey
        case .schedule: model.config.schedule.hotkey
        case .windowSwitch: model.config.windowSwitch.hotkey
        case .poppa: model.config.poppa.hotkey
        default: model.config.launcha.hotkey
        }
    }
    private var problem: String? {
        switch target {
        case .clipbawd: model.clipbawdHotkeyProblem
        case .chatta: model.chattaHotkeyProblem
        case .emojja: model.emojjaHotkeyProblem
        case .schedule: model.scheduleHotkeyProblem
        case .windowSwitch: model.windowSwitchHotkeyProblem
        case .poppa: model.poppaHotkeyProblem
        default: model.launchaHotkeyProblem
        }
    }
    private func set(_ hotkey: Hotkey?) {
        switch target {
        case .clipbawd: model.setClipbawdHotkey(hotkey)
        case .chatta: model.setChattaHotkey(hotkey)
        case .emojja: model.setEmojjaHotkey(hotkey)
        case .schedule: model.setScheduleHotkey(hotkey)
        case .windowSwitch: model.setWindowSwitchHotkey(hotkey)
        case .poppa: model.setPoppaHotkey(hotkey)
        default: model.setLaunchaHotkey(hotkey)
        }
    }

    var body: some View {
        let isRecording = recording.isRecording
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if isRecording { recording.cancel() } else { recording.start(model: model, target: target) }
                } label: {
                    HStack(spacing: 10) {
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
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(width: 160)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? Color.tingAmber : Color.tingInk.opacity(0.12),
                                      style: StrokeStyle(lineWidth: isRecording ? 1.5 : 1, dash: isRecording ? [4, 3] : [])))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hotkey.map { "\(name) hotkey \($0.display). Click to change." }
                                    ?? "Record a \(name) hotkey")
                if hotkey != nil, !isRecording {
                    Button("Clear") { set(nil) }
                        .accessibilityLabel("Clear the \(name) hotkey")
                }
            }
            .onDisappear { recording.cancel() }
            .onChange(of: hotkey) { recording.cancel() }

            if let warning = recording.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let problem, !isRecording {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
