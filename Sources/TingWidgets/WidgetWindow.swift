import AppKit
import BobukUI
import SwiftUI
import TingCore
import TingWidga

/// One panel per placement. All placements of a block share a controller.
@MainActor final class WidgetWindow {
    let panel = BobukPanel(kind: .hud)
    let instanceID: String
    var placement: WidgetLayout.Widget
    var revealed = false
    var highlight: WidgetHighlight = .neutral
    var onHover: ((Bool) -> Void)?
    var onDrag: ((CGSize, Bool) -> Void)?

    init(_ placement: WidgetLayout.Widget, block: String) {
        self.placement = placement
        instanceID = placement.id + ":" + block
        panel.ignoresMouseEvents = true
    }

    func install<Content: View>(_ content: Content, size: CGSize) {
        let view: NSHostingView<Content>
        if let existing = panel.contentView as? NSHostingView<Content> {
            existing.rootView = content
            view = existing
        } else {
            view = NSHostingView(rootView: content)
        }
        install(view, size: size)
    }

    func install<Content: View>(_ view: NSHostingView<Content>, size: CGSize) {
        view.sizingOptions = [.intrinsicContentSize]
        if panel.contentView !== view { panel.contentView = view }
        view.frame = CGRect(origin: .zero, size: size)
    }

    func applyFrame(_ frame: CGRect, visible: Bool, isEditing: Bool) {
        guard visible, frame.width > 0, frame.height > 0 else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        if isEditing {
            panel.level = .popUpMenu
        } else {
            switch placement.position.level {
            case .normal: panel.level = .normal
            case .floating: panel.level = .floating
            case .statusBar: panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            }
        }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

@MainActor final class WidgetBlockController {
    private struct Loaded: Sendable {
        let widget: WidgetDefinition
        let data: Data
        let snapshot: WidgetSnapshot

        nonisolated static func bind(_ widget: WidgetDefinition, data: Data) async throws -> Self {
            try Self(widget: widget, data: data, snapshot: WidgetSnapshot(widget: widget, data: data))
        }
    }

    private var widget: WidgetDefinition
    var id: String { widget.id }
    let approvalHash: String
    var source: WidgetDefinition.Source { widget.source }
    private(set) var windows: [WidgetWindow] = []
    var onLayoutChange: (() -> Void)?

    func reconcileWindows(_ placements: [WidgetLayout.Widget], configure: (WidgetWindow) -> Void) {
        var old = Dictionary(uniqueKeysWithValues: windows.map { ($0.placement.id, $0) })
        windows = placements.map { placement in
            if let window = old.removeValue(forKey: placement.id) {
                window.placement = placement
                setHighlight(.neutral, on: window)
                return window
            }
            let window = WidgetWindow(placement, block: id)
            window.panel.ignoresMouseEvents = !isEditing
            configure(window)
            render(window)
            return window
        }
        for window in old.values { window.panel.orderOut(nil) }
    }

    func setHighlight(_ value: WidgetHighlight, on window: WidgetWindow) {
        guard window.highlight != value else { return }
        window.highlight = value
        render(window)
    }

    func setRevealed(_ revealed: Bool, on window: WidgetWindow) {
        guard window.revealed != revealed else { return }
        window.revealed = revealed
        render(window)
    }

    var collapsedByStyle: Bool { current?.snapshot.style.hidden == true && size == .zero }

    private var declaredSize: CGSize {
        let style = current?.snapshot.style ?? widget.view.style
        let (width, height) = style.dimensions(for: widget)
        return CGSize(width: ceil(width ?? 0), height: ceil(height ?? 0))
    }

    private var dragSize: CGSize {
        let declared = declaredSize
        return CGSize(width: declared.width > 0 ? declared.width : 96,
                      height: declared.height > 0 ? declared.height : 24)
    }

    func layoutSize(vertical: Bool, revealHidden: Bool = false) -> CGSize {
        if isEnabled && revealHidden && collapsedByStyle { return dragSize }
        if isEnabled && size != .zero { return size }
        return vertical ? CGSize(width: declaredSize.width, height: 0)
                        : CGSize(width: 0, height: declaredSize.height)
    }
    var isEnabledForLayout: Bool { isEnabled }
    var isVisible: Bool { windows.contains { !$0.revealed && $0.panel.isVisible } }
    var panelSize: CGSize { size }
    private var isFailureSuppressed = false
    private var isEditing = false
    private var isEnabled = true
    private var blocked = false
    var canRun: Bool { isEnabled && !blocked }
    private var latest: Data?
    var onStatusChange: (() -> Void)?
    var runtimeState: WidgetRuntimeState {
        if blocked { return .needsApproval }
        if retrying { return .retrying }
        if let failure { return failure }
        guard let loaded = deferred ?? current else { return .waiting }
        if loaded.snapshot.style.hidden { return .hiddenByStyle }
        return isVisible ? .visible : .hidden
    }
    private var hasFailure: Bool { failure != nil }
    private var failure: WidgetRuntimeState? {
        didSet {
            guard failure != oldValue else { return }
            refreshSurface()
            onStatusChange?()
        }
    }
    private var sourceFailed = false
    private var retrying = false {
        didSet { if retrying != oldValue { onStatusChange?() } }
    }

    func beginRetry() {
        retrying = true
    }

    private var delivery: Task<Void, Never>?
    private var queuedSnapshot: Data?

    private func cancelDelivery() {
        delivery?.cancel()
        delivery = nil
        queuedSnapshot = nil
    }
    private var current: Loaded?
    private var deferred: Loaded?
    private var presentationHidden = false

    // Selecta hides entire subtrees. Keep binding data, but only measure and
    // render when at least one instance can contribute to a visible tree.
    func setPresentationHidden(_ hidden: Bool) {
        presentationHidden = hidden
        guard !hidden, let loaded = deferred else { return }
        deferred = nil
        do { try present(loaded) }
        catch { if !sourceFailed { handle(error) } }
    }
    private var measurement = WidgetMeasurement()
    private var size = CGSize.zero

    init(_ entry: WidgetSession.Entry) {
        widget = entry.widget
        approvalHash = entry.approvalHash
    }

    // Only the catalog owns file observation. Rebind the last result when
    // presentation changes without starting another source or losing errors.
    func updateDefinition(_ next: WidgetDefinition) {
        guard widget != next else { return }
        cancelDelivery()
        widget = next
        if canRun, let latest { enqueue(latest) }
        else if current == nil { refreshSurface() }
    }

    func setEnabled(_ enabled: Bool, blocked: Bool) {
        guard isEnabled != enabled || self.blocked != blocked else { return }
        let approvalChanged = self.blocked != blocked
        self.blocked = blocked
        isEnabled = enabled
        if !canRun {
            retrying = false
            cancelDelivery()
            for window in windows { window.panel.orderOut(nil) }
        }
        // A disabled subscription has ended. Selecta visibility never calls
        // this path. A still-running shared stream can replay its own latest event.
        if !enabled || approvalChanged {
            deferred = nil
            current = nil
            latest = nil
            sourceFailed = false
            if hasFailure { failure = nil } else { refreshSurface() }
        }
        onLayoutChange?()
    }

    func setFailureSuppressed(_ suppressed: Bool) {
        guard isFailureSuppressed != suppressed else { return }
        isFailureSuppressed = suppressed
        refreshSurface()
    }

    func setEditing(_ editing: Bool) {
        guard isEditing != editing else { return }
        isEditing = editing
        for window in windows { window.panel.ignoresMouseEvents = !editing }
        refreshSurface()
    }

    func receive(_ result: Result<Data, Error>) {
        guard canRun else { return }
        switch result {
        case .failure(let error):
            sourceFailed = true
            handle(error)
        case .success(let data):
            sourceFailed = false
            if delivery == nil, !hasFailure, !retrying, alreadyBound(data) { return }
            latest = data
            enqueue(data)
        }
    }

    private func alreadyBound(_ data: Data) -> Bool {
        guard let last = deferred ?? current else { return false }
        return last.data == data && last.widget == widget
    }

    private func enqueue(_ data: Data) {
        // Coalesce bursts without cancelling a render in progress.
        queuedSnapshot = data
        guard delivery == nil else { return }
        delivery = Task { [weak self] in await self?.drainSnapshots() }
    }

    private func drainSnapshots() async {
        while !Task.isCancelled, let data = queuedSnapshot {
            queuedSnapshot = nil
            do {
                if !alreadyBound(data) {
                    let loaded = try await Loaded.bind(widget, data: data)
                    try Task.checkCancellation()
                    if presentationHidden {
                        let before = runtimeState
                        deferred = loaded
                        if before != runtimeState { onStatusChange?() }
                    } else {
                        try present(loaded)
                    }
                }
                // A received record can still fail to decode, bind or render.
                if !Task.isCancelled, !sourceFailed {
                    failure = nil
                    retrying = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                if sourceFailed { continue }
                handle(error)
            }
        }
        if !Task.isCancelled { delivery = nil }
    }

    func stop() {
        cancelDelivery()
        for window in windows { window.panel.orderOut(nil) }
        windows.removeAll()
    }

    private func handle(_ error: Error) {
        retrying = false
        failure = (error as? WidgetError)?.category ?? .failed
        FileHandle.standardError.write(Data("\(id): \(error)\n".utf8))
    }

    private func present(_ loaded: Loaded) throws {
        let previous = current?.widget == loaded.widget ? current?.snapshot : nil
        if let previous, previous == loaded.snapshot {
            current = loaded
            return
        }
        if loaded.snapshot.style.hidden {
            let wasHidden = current?.snapshot.style.hidden == true
            current = loaded
            if !wasHidden { onStatusChange?() }
            refreshSurface()
            if isEditing || previous?.style.width != loaded.snapshot.style.width ||
                previous?.style.height != loaded.snapshot.style.height { onLayoutChange?() }
            return
        }
        guard let first = windows.first else { return }
        let panel = first.panel
        let hostingView = panel.contentView as? NSHostingView<WidgetSurface>
        let surface = makeSurface(loaded, first)
        let view: NSHostingView<WidgetSurface>
        if let hostingView {
            hostingView.rootView = surface
            view = hostingView
        } else {
            view = NSHostingView(rootView: surface)
        }
        let previousSize = size
        let measured = measurement.knownSize(widget: loaded.widget, snapshot: loaded.snapshot,
                                             previous: previous, size: size) ?? view.fittingSize
        let allowed = 1...CGFloat(WidgetDefinition.maxDimension)
        guard allowed.contains(measured.width), allowed.contains(measured.height) else {
            if let current { hostingView?.rootView = makeSurface(current, first) }
            throw WidgetError("expected a nonempty panel up to 8192 points per side, got \(measured)", category: .invalidSize)
        }
        let scale = panel.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        size = CGSize(width: WidgetSizing.stableWidth(proposed: ceil(measured.width), current: size.width, scale: scale),
                      height: ceil(measured.height))
        first.install(view, size: size)
        current = loaded
        for window in windows.dropFirst() { render(window) }
        if previousSize != size { onLayoutChange?() }
    }

    private func makeSurface(_ loaded: Loaded, _ window: WidgetWindow) -> WidgetSurface {
        WidgetSurface(widget: loaded.widget, snapshot: loaded.snapshot,
                      failure: isFailureSuppressed ? nil : failure,
                      isEditing: isEditing, revealed: window.revealed, highlight: window.highlight, onHover: window.onHover, onDrag: window.onDrag)
    }

    private func refreshSurface() {
        let previousSize = size
        if current == nil || current?.snapshot.style.hidden == true {
            size = blocked || (hasFailure && !isFailureSuppressed)
                ? CGSize(width: CGFloat(widget.width.points ?? 28), height: CGFloat(widget.height.points ?? 24))
                : .zero
        }
        for window in windows { render(window) }
        if previousSize != size { onLayoutChange?() }
    }

    private func render(_ window: WidgetWindow) {
        if let current, !current.snapshot.style.hidden {
            window.install(makeSurface(current, window), size: size)
        } else if size != .zero {
            window.install(WidgetPlaceholder(blocked: blocked, needsAccess: failure == .accessibilityRequired,
                                             isEditing: isEditing, revealed: window.revealed, highlight: window.highlight,
                                             onHover: window.onHover, onDrag: window.onDrag), size: size)
        } else if window.revealed && isEditing && collapsedByStyle {
            window.install(HiddenBlockLabel(id: id, highlight: window.highlight, onHover: window.onHover,
                                            onDrag: window.onDrag), size: dragSize)
        } else if window.panel.contentView != nil {
            window.panel.orderOut(nil)
            window.panel.contentView = nil
        }
    }
}
