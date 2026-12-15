import AppKit
import BobukSystem
import BobukUI
import EventKit
import SwiftUI
import TingCore

final class SchedulePanel: BobukPanel {
    /// ⌘+ / ⌘− (1 or -1) and ⌘0 (0): the panel text scale.
    var onTextZoom: ((Int) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let steps = PanelTextScale.zoomSteps(event), let onTextZoom { onTextZoom(steps); return true }
        return super.performKeyEquivalent(with: event)
    }

    static let width: CGFloat = 640

    var onMove: ((Int) -> Void)?
    var onJoin: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 620), kind: .launcher)
        onCommandKey = { [unowned self] event, _ in
            if KeyEquivalent.isCommand(event, latin: "r") {
                if !event.isARepeat { onRefresh?() }
                return true
            }
            if SettingsOpener.isShortcut(latin: KeyEquivalent.latin(of: event), flags: event.modifierFlags) {
                if !event.isARepeat { onOpenSettings?() }
                return true
            }
            return false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        let composing = KeyEquivalent.isComposing(in: self)
        if event.type == .keyDown,
           let delta = LaunchaPanel.navigationDelta(keyCode: event.keyCode, flags: event.modifierFlags,
                                                    composing: composing) {
            onMove?(delta)
            return
        }
        if event.type == .keyDown, VirtualKey.isReturn(event.keyCode), !composing,
           event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty {
            onJoin?()
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class ScheduleController: NSObject {
    typealias OpenURL = (URL) -> Bool
    typealias CanOpenAppURL = (URL) -> Bool

    let model: ScheduleModel
    private var panel: SchedulePanel?
    private var observers: [NSObjectProtocol] = []
    private var clockLoop: Task<Void, Never>?
    private var safetyRefreshLoop: Task<Void, Never>?
    private var eventRefresh: Task<Void, Never>?
    private var glanceEnabled = false
    private let presentsWindow: Bool
    private let openURL: OpenURL
    private let canOpenAppURL: CanOpenAppURL
    private var openTarget: ScheduleOpenTarget = .mySchedule
    var onOpenSettings: (() -> Void)?
    var onGlanceChanged: (() -> Void)?

    var isOpen: Bool { model.isOpen }

    init(model: ScheduleModel, presentsWindow: Bool = true,
         canOpenAppURL: CanOpenAppURL? = nil, openURL: OpenURL? = nil) {
        self.model = model
        self.presentsWindow = presentsWindow
        self.canOpenAppURL = canOpenAppURL ?? { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil }
        self.openURL = openURL ?? { NSWorkspace.shared.open($0) }
        super.init()
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.calendarStoreDidChange() }
            })
    }

    deinit {
        clockLoop?.cancel()
        safetyRefreshLoop?.cancel()
        eventRefresh?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func configure(_ config: Config) {
        let changedInputs = model.selectedCalendarIDs != config.schedule.calendars || model.meetingHosts != config.schedule.meetingHosts
        model.configure(config)
        openTarget = config.schedule.openTarget
        let enabled = config.schedule.showInSelecta && config.schedule.calendars != []
        if enabled != glanceEnabled {
            glanceEnabled = enabled
            safetyRefreshLoop?.cancel()
            safetyRefreshLoop = enabled ? Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refreshIfIdle()
                    do { try await Task.sleep(for: .seconds(15 * 60)) } catch { return }
                    if self == nil { return }
                }
            } : nil
        } else if enabled && changedInputs {
            refreshGlanceIfNeeded()
        }
        if !enabled && !isOpen {
            eventRefresh?.cancel()
            eventRefresh = nil
        }
        onGlanceChanged?()
    }

    func glance(at date: Date = Date()) -> ScheduleGlance? {
        glanceEnabled ? model.glance(at: date) : nil
    }

    func refreshGlanceIfNeeded() {
        guard glanceEnabled, eventRefresh == nil, model.isSnapshotStale || glance() == nil else { return }
        Task { await refreshIfIdle() }
    }

    @discardableResult
    func joinFromSelecta(_ shown: ScheduleGlance.Join, at date: Date = Date()) -> Bool {
        guard !model.isSnapshotStale, let current = glance(at: date)?.join(for: shown.eventID),
              current.url == shown.url, current.nativeAppURL == shown.nativeAppURL else { return false }
        return openMeetingURL(current.url, nativeAppURL: current.nativeAppURL)
    }

    private func openMeetingURL(_ url: URL, nativeAppURL: URL?) -> Bool {
        if let appURL = nativeAppURL, canOpenAppURL(appURL) {
            return openURL(appURL) || openURL(url)
        }
        return openURL(url)
    }

    private func refreshIfIdle() async {
        guard eventRefresh == nil, !model.isLoading else { return }
        await refreshSchedule()
    }

    private func refreshSchedule(at date: Date = Date(), calendar: Calendar = .autoupdatingCurrent) async {
        await model.refresh(at: date, calendar: calendar)
        onGlanceChanged?()
    }

    func advanceClock(to date: Date = Date(), calendar: Calendar = .autoupdatingCurrent) async {
        guard isOpen else { return }
        if eventRefresh == nil, model.needsNewScheduleWindow(at: date, calendar: calendar) {
            // A new local day or time zone moves the seven-day EventKit query window.
            await refreshSchedule(at: date, calendar: calendar)
        } else {
            model.updateNow(date)
        }
    }

    private func calendarStoreDidChange() {
        model.calendarStoreDidChange()
        guard isOpen || glanceEnabled else { return }
        eventRefresh?.cancel()
        eventRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self else { return }
            self.eventRefresh = nil
            await self.refreshSchedule()
        }
    }

    func toggle() {
        if isOpen { close() } else { open() }
    }

    /// Opens a still-visible Selecta event in My Schedule or Calendar.
    func openFromSelecta(eventID: String, at date: Date = Date()) -> Bool {
        guard !model.isSnapshotStale, let glance = glance(at: date),
              let event = [glance.current, glance.next].compactMap({ $0 }).first(where: { $0.id == eventID }) else { return false }
        switch openTarget {
        case .mySchedule:
            model.updateNow(date)
            open(eventID: event.id)
            return true
        case .calendar:
            guard let url = event.calendarURL else { return false }
            return openURL(url)
        }
    }

    func open(eventID: String? = nil) {
        if isOpen {
            if let eventID { model.selectEvent(eventID) }
            return
        }
        model.setOpen(true)
        if let eventID { model.selectEvent(eventID) }
        Task { await refreshIfIdle() }
        clockLoop?.cancel()
        clockLoop = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.isOpen else { return }
                await self.advanceClock()
            }
        }
        guard presentsWindow else { return }
        let panel = self.panel ?? makePanel()
        place(panel, in: Screens.underPointer?.visibleFrame)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func close() {
        guard isOpen else { return }
        clockLoop?.cancel()
        clockLoop = nil
        model.setOpen(false)
        panel?.orderOut(nil)
    }

    func refresh() {
        eventRefresh?.cancel()
        eventRefresh = nil
        Task { await refreshSchedule() }
    }
    func requestAccess() {
        Task {
            await model.requestAccess()
            onGlanceChanged?()
        }
    }

    func join(rowID: String? = nil) {
        guard !model.isSnapshotStale else {
            model.showMessage("Calendar changed. Try again after it refreshes.")
            return
        }
        if let rowID { model.select(rowID) }
        guard let event = model.selectedEvent else { return }
        guard let meeting = event.meeting else {
            model.showMessage("No meeting link found in \(event.title).")
            return
        }
        guard openMeetingURL(meeting.url, nativeAppURL: meeting.nativeAppURL) else {
            model.showMessage("Could not open the \(meeting.platform.title) meeting.")
            return
        }
        close()
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Size and place the panel for the panel text scale: on open, on the screen under the pointer,
    /// and again on its own screen after ⌘+ / ⌘− / ⌘0.
    private func place(_ panel: SchedulePanel, in visible: NSRect?) {
        guard let visible else { return }
        let top = PanelPlacement.top(in: visible, anchor: .upper())
        let scale = PanelTextScale.ting.value
        let height = max(400, min(680 * scale, top - visible.minY - 20))
        let width = min(SchedulePanel.width * scale, visible.width - 40)
        model.maxCardWidth = width - 40
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: top - height, width: width, height: height), display: false)
    }

    private func makePanel() -> SchedulePanel {
        let panel = SchedulePanel()
        panel.bindTheme(.ting)
        panel.onTextZoom = { [weak self, weak panel] steps in
            PanelTextScale.ting.zoom(steps)
            if let self, let panel { self.place(panel, in: panel.screen?.visibleFrame) }
        }
        panel.onDismiss = { [weak self] _ in self?.close() }
        panel.onMove = { [weak self] delta in self?.model.moveSelection(by: delta) }
        panel.onJoin = { [weak self] in self?.join() }
        panel.onRefresh = { [weak self] in self?.refresh() }
        panel.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        let view = ScheduleView(model: model,
                                onRefresh: { [weak self] in self?.refresh() },
                                onRequestAccess: { [weak self] in self?.requestAccess() },
                                onOpenPrivacy: { [weak self] in self?.openPrivacySettings() },
                                onSelect: { [weak self] id in self?.model.select(id) },
                                onJoin: { [weak self] id in self?.join(rowID: id) },
                                onOpenSettings: { [weak self] in self?.onOpenSettings?() })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    func suspendKeys() { panel?.suspendDismissal() }
    func resumeKeys() { panel?.resumeDismissal() }
}
