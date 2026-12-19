// Short messages near the top of the screen with the pointer ("Safari: app not found"), from Ting.
// Never activates the app and never takes keys. A toast waits until the user is back (the first
// pointer movement, click or key press in any app), then hides after its duration. Up to three
// stack, newest at the bottom. A plain toast lets clicks pass through; a clickable one takes the
// first click; a persistent one (`duration: nil`) stays until `hide()` or the next `show`.
// The lifetime rules live in BobukCore's `ToastStack`.
import AppKit
import CoreGraphics
import SwiftUI
import BobukCore

/// The status slot at the leading edge of the capsule. Every indicator takes the same square, so
/// swapping `.progress` for `.success` keeps the capsule's size.
public enum ToastIndicator: Equatable, Sendable {
    /// A spinning arc in the accent color: work is running.
    case progress
    /// A check mark in the accent color: the work finished.
    case success
    /// A cross in red: the work failed.
    case failure
}

public enum ToastMetrics {
    /// Side of the indicator square.
    public static let indicatorSize: CGFloat = 14
    /// Transparent margin around the capsule in `ToastCapsule` (room for the border's antialiasing);
    /// a toast's panel keeps it at the sides and half the spacing above and below.
    public static let margin: CGFloat = 12
    /// Gap between stacked capsules.
    public static let spacing: CGFloat = 6
    /// A confirmation's seconds after the user's first input (`ToastKind.confirmation`).
    public static let defaultDuration: TimeInterval = ToastKind.confirmation.defaultDuration
}

/// The user's last input in any app, read with `CGEventSource` (no event tap, no permission).
public enum ToastInput {
    /// Pointer movement, clicks and key presses. Hardware input only: the app's own synthetic
    /// key presses (a pasted ⌘V) do not count as the user being back.
    public static let eventTypes: [CGEventType] = [
        .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
    ]

    /// Seconds since the latest of `eventTypes`.
    public static func secondsSinceLastInput() -> TimeInterval {
        eventTypes.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }
}

/// The clock, the user's input, the timer and the screen of a `ToastController`. Tests pass fakes.
struct ToastEnvironment {
    var now: () -> TimeInterval
    var secondsSinceLastInput: () -> TimeInterval
    /// Runs `work` on the main actor after the delay; returns a cancel action.
    var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
    /// The visible frame of the screen the stack belongs on (the pointer's).
    var screenArea: @MainActor () -> CGRect?
    /// Puts the panel on screen without activating the app.
    var present: @MainActor (NSPanel) -> Void

    static let live = ToastEnvironment(
        now: { ProcessInfo.processInfo.systemUptime },
        secondsSinceLastInput: ToastInput.secondsSinceLastInput,
        schedule: { delay, work in
            let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        },
        screenArea: { Screens.underPointer?.visibleFrame },
        present: { $0.orderFrontRegardless() }
    )
}

@MainActor public final class ToastController {
    /// Distance from the top of the screen's visible area to the stack.
    public static let topInset: CGFloat = 80
    /// How often a waiting toast checks for the user's input.
    public static let pollInterval: TimeInterval = 0.2

    /// One panel per toast, so a plain toast stays click-through next to a clickable one.
    private var panels: [ToastEntry.ID: BobukPanel] = [:]
    private var stack: ToastStack
    private var indicators: [ToastEntry.ID: ToastIndicator] = [:]
    private var actions: [ToastEntry.ID: @MainActor () -> Void] = [:]
    private var area: CGRect?
    private var cancelPending: (() -> Void)?
    private let staticPalette: PickerPalette
    private let theme: ThemeStore?
    private let mark: AnyView?
    private let environment: ToastEnvironment

    /// `mark` is the app's small logo before the text.
    public convenience init(palette: PickerPalette, mark: AnyView? = nil) {
        self.init(palette: palette, theme: nil, mark: mark, environment: .live)
    }

    /// Uses live colors from `theme` each time a toast is shown.
    public convenience init(theme: ThemeStore, mark: AnyView? = nil) {
        self.init(palette: theme.pickerPalette, theme: theme, mark: mark, environment: .live)
    }

    init(palette: PickerPalette, theme: ThemeStore?, mark: AnyView?, environment: ToastEnvironment,
         capacity: Int = ToastStack.defaultCapacity) {
        self.staticPalette = palette
        self.theme = theme
        self.mark = mark
        self.environment = environment
        self.stack = ToastStack(capacity: capacity)
    }

    public var isVisible: Bool { panels.values.contains { $0.isVisible } }
    /// The toasts on screen, oldest first (the newest stands at the bottom).
    public var entries: [ToastEntry] { stack.entries }
    /// The panels of the toasts on screen, oldest (top) first.
    var windows: [BobukPanel] { stack.entries.compactMap { panels[$0.id] } }
    /// True while a check of the input or a deadline is scheduled.
    var hasPendingWork: Bool { cancelPending != nil }

    /// Shows `message` at the bottom of the stack for the kind's default duration: 3 s for a
    /// confirmation, 6 s for a warning or an error, counted from the user's next pointer
    /// movement, click or key press in any app. See `show(_:kind:indicator:duration:onClick:)`.
    @discardableResult
    public func show(_ message: String, kind: ToastKind = .confirmation, indicator: ToastIndicator? = nil,
                     onClick: (@MainActor () -> Void)? = nil) -> ToastStack.Admission {
        add(message, kind: kind, indicator: indicator, duration: kind.defaultDuration, onClick: onClick)
    }

    /// Shows `message` at the bottom of the stack.
    ///
    /// - `kind`: `.confirmation`, `.warning` or `.error`; a full stack drops its oldest
    ///   confirmation, and a stack of three warnings and errors drops the incoming toast.
    /// - `indicator`: a status mark before the text (`.progress`, `.success`, `.failure`).
    /// - `duration`: seconds after the user's next input; `nil` keeps the toast until `hide()` or
    ///   the next `show`, which replaces it (running work).
    /// - `onClick`: makes the capsule clickable. The first click hides that toast, then runs the
    ///   action; the app is not activated and the panel never becomes key or main. Without it,
    ///   clicks pass through to the window below.
    @discardableResult
    public func show(_ message: String, kind: ToastKind = .confirmation, indicator: ToastIndicator? = nil,
                     duration: TimeInterval?, onClick: (@MainActor () -> Void)? = nil) -> ToastStack.Admission {
        add(message, kind: kind, indicator: indicator, duration: duration, onClick: onClick)
    }

    /// Hides every toast at once, cancels their timers and drops their click actions.
    public func hide() {
        cancelPending?()
        cancelPending = nil
        stack.removeAll()
        render()
    }

    private func add(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
                     onClick: (@MainActor () -> Void)?) -> ToastStack.Admission {
        let now = environment.now()
        stack.expire(at: now)
        let admission = stack.push(message, kind: kind, duration: duration, at: now)
        if case .added(let entry, _) = admission {
            indicators[entry.id] = indicator
            actions[entry.id] = onClick
            area = environment.screenArea() ?? area
            render()
            if let panel = panels[entry.id] { environment.present(panel) }
        }
        scheduleCheck(now: now)
        return admission
    }

    private func click(_ id: ToastEntry.ID) {
        guard let action = actions[id], stack.remove(id: id) != nil else { return }
        render()
        scheduleCheck(now: environment.now())
        action()
    }

    private func check() {
        cancelPending = nil
        let now = environment.now()
        if stack.isWaitingForInput {
            stack.noteInput(at: now - environment.secondsSinceLastInput())
        }
        if !stack.expire(at: now).isEmpty { render() }
        scheduleCheck(now: now)
    }

    private func scheduleCheck(now: TimeInterval) {
        cancelPending?()
        cancelPending = nil
        guard let wait = stack.nextCheck(after: now, pollInterval: Self.pollInterval) else { return }
        cancelPending = environment.schedule(wait) { [weak self] in self?.check() }
    }

    /// Lays the stack out: one panel per toast, oldest at the top, the first capsule's top edge
    /// `topInset` + the margin below the top of `area`. Panels of gone toasts leave the screen.
    private func render() {
        let live = Set(stack.entries.map(\.id))
        indicators = indicators.filter { live.contains($0.key) }
        actions = actions.filter { live.contains($0.key) }
        for (id, panel) in panels where !live.contains(id) {
            (panel.contentView as? ToastHostView)?.onClick = nil
            panel.ignoresMouseEvents = true
            panel.orderOut(nil)
            panels[id] = nil
        }
        guard !stack.isEmpty else { return }
        let palette = theme?.pickerPalette ?? staticPalette
        var rows: [(panel: BobukPanel, size: NSSize)] = []
        for entry in stack.entries {
            let panel = panels[entry.id] ?? BobukPanel(contentRect: .zero, kind: .hud)
            panels[entry.id] = panel
            if let theme { panel.appearance = theme.chromeAppearance }
            let clicked: (() -> Void)? = actions[entry.id] == nil ? nil : { [weak self] in self?.click(entry.id) }
            let capsule = ToastCapsule(message: entry.message, kind: entry.kind, indicator: indicators[entry.id],
                                       palette: palette, mark: mark, onClick: clicked)
            let host: ToastHostView
            if let existing = panel.contentView as? ToastHostView {
                host = existing
                host.capsule = capsule
            } else {
                host = ToastHostView(capsule: capsule)
                panel.contentView = host
            }
            host.onClick = clicked
            // Only a clickable toast takes the mouse; a plain one is click-through, whatever stands near it.
            panel.ignoresMouseEvents = clicked == nil
            rows.append((panel, host.fittingSize))
        }
        let frames = ToastHostView.stackFrames(sizes: rows.map(\.size), in: area, topInset: Self.topInset)
        for (row, frame) in zip(rows, frames) { row.panel.setFrame(frame, display: true) }
    }
}

/// The content view of one toast's panel: draws its capsule and, when the toast is clickable,
/// takes the first click inside it (the panel is never key, so `acceptsFirstMouse` matters).
/// The panel is the capsule plus the horizontal margin and half the stack spacing above and
/// below, so panels of neighbouring toasts touch but never overlap.
final class ToastHostView: NSView {
    var onClick: (() -> Void)?
    private let hosting: NSHostingView<ToastCapsule>
    private var pressed = false

    /// The transparent margin cut from the top and the bottom of the capsule's view.
    static let verticalTrim = ToastMetrics.margin - ToastMetrics.spacing / 2

    init(capsule: ToastCapsule) {
        hosting = NSHostingView(rootView: capsule)
        super.init(frame: .zero)
        addSubview(hosting)
        setFrameSize(fittingSize)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var capsule: ToastCapsule {
        get { hosting.rootView }
        set {
            hosting.rootView = newValue
            setFrameSize(fittingSize)
            layoutHosting()
        }
    }

    override var fittingSize: NSSize {
        let size = hosting.fittingSize
        return NSSize(width: size.width, height: max(0, size.height - 2 * Self.verticalTrim))
    }

    /// The capsule without its transparent margin.
    var capsuleRect: CGRect {
        bounds.insetBy(dx: ToastMetrics.margin, dy: ToastMetrics.margin - Self.verticalTrim)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutHosting() }

    private func layoutHosting() {
        hosting.frame = bounds.insetBy(dx: 0, dy: -Self.verticalTrim)
    }

    /// Frames of the stacked panels of `sizes` (oldest first), centered, the first capsule where a
    /// single toast's capsule stands: `topInset` + margin below the top of `area`.
    static func stackFrames(sizes: [NSSize], in area: CGRect?, topInset: CGFloat) -> [CGRect] {
        guard !sizes.isEmpty else { return [] }
        let total = NSSize(width: sizes.map(\.width).max() ?? 0,
                           height: sizes.map(\.height).reduce(0, +) + 2 * verticalTrim)
        let stack = area.map { PanelPlacement.frame(size: total, in: $0, anchor: .top(inset: topInset), margin: 0) }
            ?? CGRect(origin: .zero, size: total)
        var top = stack.maxY - verticalTrim
        return sizes.map { size in
            defer { top -= size.height }
            return CGRect(x: (stack.midX - size.width / 2).rounded(), y: top - size.height,
                          width: size.width, height: size.height)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard onClick != nil, let superview else { return nil }
        return capsuleRect.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        pressed = onClick != nil && capsuleRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, capsuleRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }
}

/// The shared capsule of `ToastController`: the app's mark, an optional status indicator in a
/// fixed square, and up to two lines of text. Warnings and errors get an accent border. Public for
/// previews and gallery renders.
public struct ToastCapsule: View {
    let message: String
    let kind: ToastKind
    let indicator: ToastIndicator?
    let palette: PickerPalette
    let mark: AnyView?
    let onClick: (() -> Void)?

    public init(message: String, kind: ToastKind = .confirmation, indicator: ToastIndicator? = nil,
                palette: PickerPalette, mark: AnyView? = nil) {
        self.init(message: message, kind: kind, indicator: indicator, palette: palette, mark: mark, onClick: nil)
    }

    init(message: String, kind: ToastKind, indicator: ToastIndicator?, palette: PickerPalette, mark: AnyView?,
         onClick: (() -> Void)?) {
        self.message = message
        self.kind = kind
        self.indicator = indicator
        self.palette = palette
        self.mark = mark
        self.onClick = onClick
    }

    public var body: some View {
        let urgent = kind != .confirmation
        let capsule = HStack(spacing: 8) {
            if let mark { mark }
            if let indicator { ToastIndicatorView(indicator: indicator, palette: palette) }
            Text(message).font(.system(size: 12)).foregroundStyle(Color(nsColor: palette.text)).lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 420)
        .background(Color(nsColor: palette.surface), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(nsColor: urgent ? palette.accent : palette.border),
                                        lineWidth: urgent ? 1.5 : 0.75))
        .padding(ToastMetrics.margin)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        if let onClick {
            capsule.accessibilityAddTraits(.isButton).accessibilityAction { onClick() }
        } else {
            capsule
        }
    }

    private var accessibilityText: String {
        var parts: [String] = []
        switch kind {
        case .confirmation: break
        case .warning: parts.append("Warning:")
        case .error: parts.append("Error:")
        }
        if let indicator { parts.append("\(ToastIndicatorView.label(indicator)):") }
        parts.append(message)
        return parts.joined(separator: " ")
    }
}

private struct ToastIndicatorView: View {
    let indicator: ToastIndicator
    let palette: PickerPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = ToastMetrics.indicatorSize
        Group {
            switch indicator {
            case .progress:
                if reduceMotion {
                    arc(angle: .zero)
                } else {
                    TimelineView(.animation) { context in
                        arc(angle: .degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                    }
                }
            case .success:
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(nsColor: palette.accent))
            case .failure:
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(nsColor: .systemRed))
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel(Self.label(indicator))
    }

    private func arc(angle: Angle) -> some View {
        Circle().trim(from: 0, to: 0.72)
            .stroke(Color(nsColor: palette.accent), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            .padding(1.5)
            .rotationEffect(angle)
    }

    static func label(_ indicator: ToastIndicator) -> String {
        switch indicator {
        case .progress: "Running"
        case .success: "Done"
        case .failure: "Failed"
        }
    }
}
