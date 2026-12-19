// A short message near the top of the screen with the pointer ("Safari: app not found"), from Ting.
// Never activates the app and never takes keys. A plain toast lets clicks pass through and hides
// itself; a clickable one takes the first click, and a persistent one (`duration: nil`) stays
// until `hide()` or the next `show`.
import AppKit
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
    /// Transparent margin around the capsule inside the panel (room for the border's antialiasing).
    public static let margin: CGFloat = 12
    /// `show(_:)` without a duration hides after this many seconds.
    public static let defaultDuration: TimeInterval = 3
}

@MainActor public final class ToastController {
    private var panel: BobukPanel?
    private var host: ToastHostView?
    private var hideWork: DispatchWorkItem?
    private var generation = 0
    private let staticPalette: PickerPalette
    private let theme: ThemeStore?
    private let mark: AnyView?

    /// Puts the panel on screen at its size. Tests move it off every display.
    var placePanel: (BobukPanel, NSSize) -> Void = { panel, size in
        panel.place(size: size, anchor: .top(inset: 80), margin: 0, display: true)
    }
    /// Runs `work` after `delay` seconds. Tests capture it instead of waiting.
    var schedule: (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// `mark` is the app's small logo before the text.
    public init(palette: PickerPalette, mark: AnyView? = nil) {
        self.staticPalette = palette
        self.theme = nil
        self.mark = mark
    }

    /// Uses live colors from `theme` each time a toast is shown.
    public init(theme: ThemeStore, mark: AnyView? = nil) {
        self.staticPalette = theme.pickerPalette
        self.theme = theme
        self.mark = mark
    }

    public var isVisible: Bool { panel?.isVisible == true }
    /// The panel of the current toast; nil before the first `show`.
    var window: BobukPanel? { panel }

    /// Shows `message`, replacing the toast on screen together with its timer and click action.
    ///
    /// - `indicator`: a status mark before the text (`.progress`, `.success`, `.failure`).
    /// - `duration`: seconds until the toast hides itself, 3 by default; `nil` keeps it until
    ///   `hide()` or the next `show`.
    /// - `onClick`: makes the capsule clickable. The first click hides the toast, then runs the
    ///   action; the app is not activated and the panel never becomes key or main. Without it,
    ///   clicks pass through to the window below.
    public func show(_ message: String, indicator: ToastIndicator? = nil,
                     duration: TimeInterval? = ToastMetrics.defaultDuration,
                     onClick: (@MainActor () -> Void)? = nil) {
        let panel = self.panel ?? BobukPanel(contentRect: .zero, kind: .hud)
        if let theme { panel.appearance = theme.chromeAppearance }
        self.panel = panel
        let palette = theme?.pickerPalette ?? staticPalette
        let clicked: (() -> Void)? = onClick.map { action in { [weak self] in self?.click(action) } }
        let host = ToastHostView(rootView: ToastCapsule(message: message, indicator: indicator, palette: palette,
                                                        mark: mark, onClick: clicked))
        host.onClick = clicked
        self.host = host
        panel.contentView = host
        panel.ignoresMouseEvents = onClick == nil
        placePanel(panel, host.fittingSize)
        panel.orderFrontRegardless()

        hideWork?.cancel()
        hideWork = nil
        generation += 1
        guard let duration else { return }
        let current = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.hide()
            }
        }
        hideWork = work
        schedule(duration, work)
    }

    public func hide() {
        hideWork?.cancel()
        hideWork = nil
        generation += 1
        host?.onClick = nil
        panel?.ignoresMouseEvents = true
        panel?.orderOut(nil)
    }

    private func click(_ action: @MainActor () -> Void) {
        hide()
        action()
    }
}

/// The content view of the toast panel: draws the capsule and, when the toast is clickable,
/// takes the first click inside it (the panel is never key, so `acceptsFirstMouse` matters).
final class ToastHostView: NSView {
    var onClick: (() -> Void)?
    private let hosting: NSHostingView<ToastCapsule>
    private var pressed = false

    init(rootView: ToastCapsule) {
        hosting = NSHostingView(rootView: rootView)
        super.init(frame: CGRect(origin: .zero, size: hosting.fittingSize))
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var fittingSize: NSSize { hosting.fittingSize }
    /// The capsule without the transparent margin.
    var capsuleRect: CGRect { bounds.insetBy(dx: ToastMetrics.margin, dy: ToastMetrics.margin) }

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
/// fixed square, and up to two lines of text. Public for previews and gallery renders.
public struct ToastCapsule: View {
    let message: String
    let indicator: ToastIndicator?
    let palette: PickerPalette
    let mark: AnyView?
    let onClick: (() -> Void)?

    public init(message: String, indicator: ToastIndicator? = nil, palette: PickerPalette, mark: AnyView? = nil) {
        self.init(message: message, indicator: indicator, palette: palette, mark: mark, onClick: nil)
    }

    init(message: String, indicator: ToastIndicator?, palette: PickerPalette, mark: AnyView?, onClick: (() -> Void)?) {
        self.message = message
        self.indicator = indicator
        self.palette = palette
        self.mark = mark
        self.onClick = onClick
    }

    public var body: some View {
        let capsule = HStack(spacing: 8) {
            if let mark { mark }
            if let indicator { ToastIndicatorView(indicator: indicator, palette: palette) }
            Text(message).font(.system(size: 12)).foregroundStyle(Color(nsColor: palette.text)).lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 420)
        .background(Color(nsColor: palette.surface), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75))
        .padding(ToastMetrics.margin)
        .accessibilityElement(children: .combine)
        if let onClick {
            capsule.accessibilityAddTraits(.isButton).accessibilityAction { onClick() }
        } else {
            capsule
        }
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
        .accessibilityLabel(label)
    }

    private func arc(angle: Angle) -> some View {
        Circle().trim(from: 0, to: 0.72)
            .stroke(Color(nsColor: palette.accent), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            .padding(1.5)
            .rotationEffect(angle)
    }

    private var label: String {
        switch indicator {
        case .progress: "Running"
        case .success: "Done"
        case .failure: "Failed"
        }
    }
}
