import AppKit
import TingCore
import TingWidga

enum WidgetSizing {
    /// Keep a panel's current width through at most two physical pixels of shrink jitter.
    static func stableWidth(proposed: CGFloat, current: CGFloat, scale: CGFloat) -> CGFloat {
        guard current > 0, proposed < current else { return proposed }
        let pixelScale = max(1, scale)
        return current - proposed <= 2 / pixelScale ? current : proposed
    }
}

@MainActor final class WidgetHost: NSObject, NSApplicationDelegate {
    private let approvals: URL
    private var blocked: Set<String>
    private var approvalsChangedDuringReload = false
    private var approvalTask: Task<Void, Never>?
    private var session: WidgetSession
    typealias Loader = @Sendable (Int) throws -> WidgetSession
    private let reload: Loader
    private var reloadTask: Task<Void, Never>?
    private lazy var streams = WidgetStreams { [weak self] id, event in
        self?.blocks[id]?.receive(event)
    }
    private lazy var badges = WidgetBadgeClient(writer: reporter)
    private var scheduledIDs: [String] = []
    private var revisions: [String: String] = [:]
    private var hidden: Set<String>
    private var requestedSwitches = Set<String>()
    private var blocks: [String: WidgetBlockController] = [:]
    private var schedule: WidgetSchedule?
    private var active: WidgetLayout.Selection?
    private var suppressedFailureIDs: Set<String>
    private var isEditing = false
    private var revealHidden = false
    private var modifierTimer: Timer?
    private var control: WidgetControlChannel?
    private var tree = WidgetTreeLayout()
    private let drag = WidgetDrag()

    private init(_ session: WidgetSession, hidden: Set<String>, approvals: URL, reload: @escaping Loader) {
        self.hidden = hidden
        self.approvals = approvals
        blocked = WidgetApproval.blockedWidgets(in: session, at: approvals)
        self.session = session
        self.reload = reload
        suppressedFailureIDs = session.suppressedFailureIDs
        requestedSwitches = session.disabledIDs
        super.init()
    }

    private var lastReport: [String: WidgetRuntimeState]?
    private var reportPending = false
    private var reporting = false
    private let reporter = DispatchQueue(label: "io.bobuk.ting.widga.status", qos: .utility)

    // Layout can touch several windows in one pass. Publish only the settled changes.
    private func reportStatus() {
        guard !reportPending else { return }
        reportPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.reporting else { return }
            self.reportPending = false
            let states = Dictionary(uniqueKeysWithValues: self.blocks.values.filter(\.isEnabledForLayout).map {
                ($0.id, $0.runtimeState)
            })
            guard states != self.lastReport else { return }
            self.lastReport = states
            self.reporting = true
            self.reporter.async { [weak self] in
                defer {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.reporting = false
                        if self.reportPending {
                            self.reportPending = false
                            self.reportStatus()
                        }
                    }
                }
                guard var data = try? JSONEncoder().encode(states) else { return }
                data.append(10)
                try? FileHandle.standardOutput.write(contentsOf: data)
            }
        }
    }

    private func configure(_ window: WidgetWindow) {
        window.onHover = { [weak self, weak window] inside in
            guard let self, let window, self.isEditing else { return }
            if inside { self.drag.hovered = window }
            else if self.drag.hovered === window { self.drag.hovered = nil }
            self.highlightTree()
        }
        window.onDrag = { [weak self, weak window] translation, ended in
            guard let self, let window, self.isEditing else { return }
            self.drag.move(window, translation: translation, ended: ended, session: self.session, tree: self.tree) { [weak self] in
                self?.highlightTree()
                self?.layoutSurfaces()
            }
        }
    }

    private func reconcileSchedule() {
        let running = session.entries.filter { blocks[$0.id]?.canRun == true }
        streams.reconcile(running)
        let scheduled = running.filter { !$0.source.isStream }
        let programs = Dictionary(scheduled.compactMap { entry in
            entry.live.map { (entry.source.schedulerID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let bundleIDs = Set(scheduled.compactMap { $0.source.bundleID })
        let fetch: WidgetSchedule.Fetch = { [badges] id in
            if id == "system:clock" { return try .single(Self.clockSnapshot()) }
            if id == "system:badges" { return try await .badges(badges.read()) }
            guard let program = programs[id] else { throw WidgetError("unknown source \(id)") }
            return try await .single(program.fetch())
        }
        let ids = scheduled.map { $0.id }
        let sources = scheduled.map { $0.source }
        let receive: (Int, Result<WidgetSchedule.Output, Error>) -> Void = { [weak self] index, result in
            let data = result.flatMap { output -> Result<Data, Error> in
                switch output {
                case .single(let data): return .success(data)
                case .badges(let snapshots):
                    guard let key = sources[index].bundleID, let data = snapshots[key] else {
                        return .failure(WidgetError("missing Dock result", category: .dockUnavailable))
                    }
                    return .success(data)
                }
            }
            self?.blocks[ids[index]]?.receive(data)
        }
        var hashes = Dictionary(scheduled.map { ($0.source.schedulerID, $0.approvalHash) },
                                uniquingKeysWith: { first, _ in first })
        // A newly subscribed app cannot use a batch already in flight for other IDs.
        if !bundleIDs.isEmpty { hashes["system:badges"] = bundleIDs.sorted().joined(separator: ",") }
        let changed = Set(hashes.keys.filter { hashes[$0] != revisions[$0] })
        if let schedule {
            schedule.reconcile(previous: scheduledIDs, ids: ids, sources: sources, changed: changed,
                               fetch: fetch, receive: receive)
        } else {
            schedule = WidgetSchedule(sources: sources, fetch: fetch, receive: receive)
            schedule?.start()
        }
        scheduledIDs = ids
        revisions = hashes
    }

    private func reloadCatalog(limit: Int) {
        let reload = self.reload
        approvalTask?.cancel()
        reloadTask?.cancel()
        approvalsChangedDuringReload = false
        reloadTask = Task { [weak self, approvals] in
            do {
                let (next, denied) = try await Task.detached(priority: .utility) {
                    let next = try reload(limit)
                    return (next, WidgetApproval.blockedWidgets(in: next, at: approvals))
                }.value
                guard !Task.isCancelled, let self else { return }
                // A revoke may arrive after the background read but before
                // the new catalog is committed. Never enable with stale grants.
                var latest = denied
                while approvalsChangedDuringReload {
                    approvalsChangedDuringReload = false
                    latest = await Task.detached(priority: .utility) {
                        WidgetApproval.blockedWidgets(in: next, at: approvals)
                    }.value
                    guard !Task.isCancelled else { return }
                }
                reloadTask = nil
                blocked = latest
                applyCatalog(next)
            } catch {
                guard !Task.isCancelled, let self else { return }
                // Drop stale subscriptions even if the file changed during the parent's reload.
                blocks.values.forEach { $0.stop() }
                NSApp.terminate(nil)
                NSLog("Widga reload failed: %@", String(describing: error))
            }
        }
    }

    private func applyCatalog(_ next: WidgetSession) {
        drag.reload(next.layoutYAML)
        lastReport = nil
        session = next
        var old = blocks
        blocks.removeAll(keepingCapacity: true)
        for entry in next.entries {
            let block: WidgetBlockController
            if let prior = old[entry.id], prior.source == entry.source, prior.approvalHash == entry.approvalHash {
                old.removeValue(forKey: entry.id)
                block = prior
                block.onLayoutChange = nil
                block.updateDefinition(entry.widget)
            } else {
                block = WidgetBlockController(entry)
                block.onStatusChange = { [weak self] in self?.reportStatus() }
            }
            block.setEditing(isEditing)
            block.setFailureSuppressed(suppressedFailureIDs.contains(entry.id))
            blocks[entry.id] = block
        }
        for block in old.values { block.stop() }
        applySelection()
    }

    nonisolated private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    nonisolated private static func clockSnapshot() throws -> Data {
        return try JSONSerialization.data(withJSONObject: ["time": clockFormatter.string(from: Date())])
    }

    static func run(_ session: WidgetSession, hidden: Set<String>, approvals: URL, reload: @escaping Loader) {
        let app = NSApplication.shared
        let host = WidgetHost(session, hidden: hidden, approvals: approvals, reload: reload)
        app.delegate = host
        withExtendedLifetime(host) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { [self] in
            applyCatalog(session)
            startControlChannel()
        }
    }

    private var drainingPrograms = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !drainingPrograms else { return .terminateCancel }
        modifierTimer?.invalidate()
        control?.stop()
        approvalTask?.cancel()
        reloadTask?.cancel()
        let streamsToStop = streams.shutdown()
        blocks.values.forEach { $0.stop() }
        // Both finite programs and stream builds may own separate process groups.
        let pending = streamsToStop + (schedule?.stop() ?? [])
        guard !pending.isEmpty else { return .terminateNow }
        // The modal loop entered by terminateLater can starve the main-actor
        // tasks we are waiting for. Resume the normal run loop until they exit.
        drainingPrograms = true
        Task {
            for task in pending { await task.value }
            drainingPrograms = false
            sender.terminate(nil)
        }
        return .terminateCancel
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        layoutSurfaces()
    }

    private var layoutPending = false

    private func requestLayout() {
        guard !layoutPending else { return }
        layoutPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.layoutPending else { return }
            self.layoutSurfaces()
        }
    }

    private func layoutSurfaces() {
        layoutPending = false
        defer { reportStatus() }
        guard let screen = NSScreen.screens.first else { return }
        let screenFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        var sizes: [String: CGSize] = [:]
        for block in blocks.values {
            for window in block.windows {
                sizes[window.instanceID] = block.layoutSize(vertical: window.placement.vertical, revealHidden: revealHidden)
            }
        }
        var cutout: CGRect?
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea, !left.isEmpty, !right.isEmpty, right.minX > left.maxX {
            cutout = CGRect(x: left.maxX, y: screenFrame.maxY - screen.safeAreaInsets.top,
                            width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        }
        tree = WidgetTreeLayout(session.layer, sizes: sizes, screen: screenFrame,
                                visible: visibleFrame, cutout: cutout, moved: drag.moved, revealHidden: revealHidden)
        for block in blocks.values {
            for window in block.windows {
                let id = window.placement.id
                let hidden = active?.visible.contains(id) != true || tree.hidden.contains(id) || block.collapsedByStyle
                block.setRevealed(revealHidden && hidden, on: window)
                let visible = block.isEnabledForLayout && (revealHidden || !hidden)
                window.applyFrame(tree.items[window.instanceID] ?? .zero, visible: visible, isEditing: isEditing)
            }
        }
    }

    private func startControlChannel() {
        control = WidgetControlChannel { [weak self] command in
            guard let self else { return }
            switch command {
            case .reload(let limit, let retryBuilds):
                if retryBuilds {
                    self.streams.clearBuildFailures()
                    self.schedule?.clearBuildFailures()
                }
                self.reloadCatalog(limit: limit)
            case .refreshApprovals: self.refreshApprovals()
            case .badges(let response): self.badges.receive(response)
            case .retry(let id):
                guard let index = self.scheduledIDs.firstIndex(of: id),
                      let surface = self.blocks[id],
                      surface.runtimeState.canRetry else { return }
                surface.beginRetry()
                self.schedule?.retry(index)
            case .hidden(let ids):
                self.hidden = ids
                let selection = self.selection
                self.active = selection
                for block in self.blocks.values {
                    self.updatePresentation(block)
                }
                self.drag.resetFocus()
                self.highlightTree()
                self.layoutSurfaces()
            case .editing(let enabled): self.setEditing(enabled)
            case .disabled(let ids, let suppressed):
                self.setDisabledIDs(ids)
                self.setSuppressedFailureIDs(suppressed)
            }
        }
    }

    private func setEditing(_ enabled: Bool) {
        guard isEditing != enabled else { return }
        isEditing = enabled
        drag.resetFocus()
        modifierTimer?.invalidate()
        modifierTimer = nil
        if enabled {
            // Read only the current modifier state during editing. No global
            // key monitor or Input Monitoring access is required.
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateReveal() }
            }
            RunLoop.main.add(timer, forMode: .common)
            modifierTimer = timer
        }
        blocks.values.forEach { $0.setEditing(enabled) }
        updateReveal()
        highlightTree()
        layoutSurfaces()
    }

    private func updatePresentation(_ block: WidgetBlockController) {
        let visible = block.windows.contains { active?.visible.contains($0.placement.id) == true }
        block.setPresentationHidden(!revealHidden && !visible)
    }

    private func updateReveal() {
        let reveal = isEditing && NSEvent.modifierFlags.contains(.option)
        guard !drag.isDragging, revealHidden != reveal else { return }
        revealHidden = reveal
        drag.hovered = nil
        for block in blocks.values {
            updatePresentation(block)
        }
        highlightTree()
        layoutSurfaces()
    }

    private func highlightTree() {
        let focused = drag.focusedRoot
        for block in blocks.values {
            for window in block.windows {
                let widget = window.placement
                let highlight: WidgetHighlight = widget.id == widget.root ? .root : .linked
                block.setHighlight(widget.root == focused ? highlight : .neutral, on: window)
            }
        }
    }

    private func setDisabledIDs(_ requested: Set<String>) {
        guard active == nil || requestedSwitches != requested else { return }
        requestedSwitches = requested
        refreshApprovals(switchesChanged: true)
    }

    private func refreshApprovals(switchesChanged: Bool = false) {
        approvalTask?.cancel()

        // Stop removed subscriptions immediately. Newly enabled programs must
        // wait for fresh grants, even if they were approved on the last toggle.
        let selected = selection.blocks
        let live = session.entries.filter { $0.live != nil && selected.contains($0.id) }
        let pending = Set(live.filter { blocks[$0.id]?.isEnabledForLayout != true }.map(\.id))
        if switchesChanged { applySelection(waitingFor: pending) }
        if reloadTask != nil {
            approvalsChangedDuringReload = true
            return
        }
        guard !live.isEmpty else { return }
        approvalTask = Task { [weak self, session, approvals] in
            guard !Task.isCancelled else { return }
            let denied = await Task.detached(priority: .utility) {
                WidgetApproval.blockedWidgets(in: session, at: approvals)
            }.value
            guard !Task.isCancelled, let self, !pending.isEmpty || blocked != denied else { return }
            blocked = denied
            applySelection()
        }
    }

    private var selection: WidgetLayout.Selection {
        WidgetLayout.Selection(session.layer.widgets, disabled: requestedSwitches, hidden: hidden)
    }

    private func applySelection(waitingFor pending: Set<String> = []) {
        let selection = self.selection
        active = selection
        // Disabled trees need no panels. Selecta temporarily hides existing panels.
        var placements: [String: [WidgetLayout.Widget]] = [:]
        for widget in session.layer.widgets where selection.widgets.contains(widget.id) {
            for id in widget.content { placements[id, default: []].append(widget) }
        }
        for block in blocks.values {
            // Commit the entire selection before computing geometry once.
            block.onLayoutChange = nil
            block.setEnabled(selection.blocks.contains(block.id) && !pending.contains(block.id), blocked: blocked.contains(block.id))
            block.reconcileWindows(placements[block.id] ?? [], configure: configure)
            self.updatePresentation(block)
            block.onLayoutChange = { [weak self] in self?.requestLayout() }
        }
        if isEditing { highlightTree() }
        reconcileSchedule()
        layoutSurfaces()
    }

    private func setSuppressedFailureIDs(_ requested: Set<String>) {
        suppressedFailureIDs = requested
        for surface in blocks.values {
            surface.setFailureSuppressed(suppressedFailureIDs.contains(surface.id))
        }
    }
}
