// Poppa: fullscreen confetti over every screen or the one under the pointer, on every Space, click-through.
// Two bursts from the bottom corners: a fast pop, air drag slows the pieces, then they flutter down.
// Each piece flies on one Core Animation group whose keyframes are worked out once, when the burst starts;
// the render server plays them, so nothing runs per frame on the main thread. The burst ends when its
// longest animation does; a piece still in the air after a minute fades out. With Reduce Motion a few
// pieces stand still on each display and fade.
//
// The overlay is a `BobukPanel` of kind `.hud` (transparent, click-through, never key or main, on every
// Space and over full-screen apps) raised to the screen-saver level.
import TingCore
import AppKit
import BobukUI
import QuartzCore

@MainActor
final class PoppaShow {
    /// Display frames in global screen coordinates: all of them, and the one under the pointer.
    struct Displays: Equatable {
        var all: [CGRect]
        var pointer: CGRect?

        @MainActor static var system: Displays {
            Displays(all: NSScreen.screens.map(\.frame), pointer: Screens.underPointer?.frame)
        }

        /// One laptop-sized display, for a show that presents no windows (tests).
        static let synthetic = Displays(all: [CGRect(x: 0, y: 0, width: 1440, height: 900)],
                                        pointer: CGRect(x: 0, y: 0, width: 1440, height: 900))
    }

    /// One display of a burst: its frame, its overlay (nil when no windows are presented) and its pieces.
    struct Scene {
        let frame: CGRect
        let window: BobukPanel?
        let burst: PoppaBurst
    }

    /// Calls `action` once after `delay` seconds.
    typealias Schedule = (_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> Void

    private let presentsWindow: Bool
    private let displays: () -> Displays
    private let reduceMotion: () -> Bool
    private let schedule: Schedule
    /// True while a burst is in the air.
    private(set) var isFiring = false
    private(set) var scenes: [Scene] = []
    /// Counts bursts, so the end of a burst that was stopped or replaced changes nothing.
    private(set) var generation = 0

    /// `presentsWindow` false builds the pieces and their animations but shows no window (tests).
    init(presentsWindow: Bool, displays: (() -> Displays)? = nil,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         schedule: Schedule? = nil) {
        self.presentsWindow = presentsWindow
        self.displays = displays ?? (presentsWindow ? { .system } : { .synthetic })
        self.reduceMotion = reduceMotion
        self.schedule = schedule ?? { delay, action in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                action()
            }
        }
    }

    /// The displays a burst covers: every display, or the one with the pointer.
    static func frames(for screens: PoppaSettings.Screens, in displays: Displays) -> [CGRect] {
        switch screens {
        case .all: displays.all
        case .current: displays.pointer.map { [$0] } ?? []
        }
    }

    /// Starts a burst with emoji in `skinTone`; one already running is replaced.
    func fire(_ settings: PoppaSettings, skinTone: EmojjaSkinTone) {
        stop()
        generation += 1
        let frames = Self.frames(for: settings.screens, in: displays())
        guard !frames.isEmpty else { return }
        isFiring = true
        let still = reduceMotion()
        // The windows go up empty first, so the animations start in a layer tree that is on screen.
        let windows = frames.map { presentsWindow ? Self.overlay(frame: $0) : nil }
        windows.forEach { $0?.orderFrontRegardless() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scenes = zip(frames, windows).map { frame, window in
            let burst = PoppaBurst(size: frame.size, settings: settings, skinTone: skinTone, still: still)
            window?.contentView?.layer?.addSublayer(burst.root)
            return Scene(frame: frame, window: window, burst: burst)
        }
        CATransaction.commit()
        let current = generation
        let duration = scenes.map(\.burst.duration).max() ?? 0
        schedule(duration + 0.1) { [weak self] in self?.burstEnded(current) }
    }

    /// The scheduled end of burst `generation`: cleans up, unless that burst was already stopped or replaced.
    func burstEnded(_ generation: Int) {
        guard generation == self.generation, isFiring else { return }
        stop()
    }

    func stop() {
        isFiring = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for scene in scenes {
            scene.burst.root.sublayers = nil
            scene.burst.root.removeFromSuperlayer()
            scene.window?.orderOut(nil)
        }
        CATransaction.commit()
        scenes = []
    }

    /// The click-through overlay of one display; not yet on screen.
    static func overlay(frame: CGRect) -> BobukPanel {
        let panel = BobukPanel(contentRect: frame, kind: .hud)
        panel.level = .screenSaver
        panel.setFrame(frame, display: false)
        // A layer-hosting view: the pieces are plain sublayers AppKit leaves alone.
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.layer = CALayer()
        view.wantsLayer = true
        panel.contentView = view
        return panel
    }
}

private func random(_ range: ClosedRange<CGFloat>) -> CGFloat { CGFloat.random(in: range) }

/// The pieces of one display, each with its animation group installed.
@MainActor
final class PoppaBurst {
    static let animationKey = "poppa"
    /// A piece still in the air after this many seconds fades out over `fadeTime`.
    static let limit: CFTimeInterval = 60
    static let fadeTime: CFTimeInterval = 1.2
    /// Position keyframes per flying piece.
    static let keyframes = 24
    /// Reduce Motion: pieces per display, how long they stay, then how long they fade.
    static let stillPieces = 12
    static let stillHold: CFTimeInterval = 1.5
    static let stillFade: CFTimeInterval = 0.5

    /// Holds every piece; it fills the display.
    let root = CALayer()
    /// When the last piece's animation ends, in seconds from the start.
    private(set) var duration: CFTimeInterval = 0

    init(size: CGSize, settings: PoppaSettings, skinTone: EmojjaSkinTone, still: Bool) {
        root.frame = CGRect(origin: .zero, size: size)
        let colors = settings.rgb.map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
        let emoji = settings.pieceEmoji
        let scale = CGFloat(settings.size)
        let make: () -> CALayer = {
            // Each toned picture is drawn once and cached.
            guard let pick = emoji.randomElement(),
                  let image = PoppaPieces.image(skinTone.apply(to: pick), size: scale) else {
                return PoppaPieces.layer(settings.shape, color: colors.randomElement()!)
            }
            return PoppaPieces.layer(image)
        }
        if still {
            for _ in 0..<min(Self.stillPieces, settings.pieces * 2) {
                add(Self.standing(make(), in: size, scale: scale))
            }
            return
        }
        let gravity = CGFloat(settings.gravity)
        let spread = CGFloat(settings.spread) * .pi / 180
        // Each cannon aims at the middle of the top edge, so the two bursts fill most of the screen.
        let target = CGVector(dx: size.width * 0.5, dy: size.height * 1.05)
        let aim = atan2(target.dy, target.dx)
        let reach = hypot(target.dx, target.dy)
        for (origin, aim) in [(CGPoint.zero, aim), (CGPoint(x: size.width, y: 0), .pi - aim)] {
            for _ in 0..<settings.pieces {
                let direction = aim + random(-spread / 2...spread / 2)
                add(Self.flying(make(), from: origin, aim: direction, reach: reach, gravity: gravity, scale: scale))
            }
        }
    }

    private func add(_ piece: (layer: CALayer, duration: CFTimeInterval)) {
        root.addSublayer(piece.layer)
        duration = max(duration, piece.duration)
    }

    /// Reduce Motion: a piece somewhere on the display that stays, then fades.
    private static func standing(_ layer: CALayer, in size: CGSize, scale: CGFloat) -> (layer: CALayer, duration: CFTimeInterval) {
        layer.position = CGPoint(x: size.width * random(0.1...0.9), y: size.height * random(0.15...0.85))
        layer.transform = CATransform3DScale(CATransform3DMakeRotation(random(0...(2 * .pi)), 0, 0, 1), scale, scale, 1)
        let total = stillHold + stillFade
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, NSNumber(value: stillHold / total), 1]
        layer.add(group([fade], duration: total), forKey: animationKey)
        return (layer, total)
    }

    /// A piece shot from `origin`: the path through the air, sway, spin and flutter, in one group.
    private static func flying(_ layer: CALayer, from origin: CGPoint, aim direction: CGFloat, reach: CGFloat,
                               gravity: CGFloat, scale: CGFloat) -> (layer: CALayer, duration: CFTimeInterval) {
        let drag = random(1.6...2.6)
        // Distance before drag stops a piece is about speed / drag: 45–125% of the reach.
        let speed = reach * random(0.45...1.25) * drag
        let path = Flight(origin: origin, velocity: CGVector(dx: cos(direction) * speed, dy: sin(direction) * speed),
                          drag: drag, gravity: gravity)
        let end = path.exitTime(below: -30 * max(1, scale), limit: limit)
        let angle = random(0...(2 * .pi))
        layer.position = origin
        layer.transform = CATransform3DScale(CATransform3DMakeRotation(angle, 0, 0, 1), scale, scale, 1)

        // Denser keyframes early, where the pop is fast; the fall after it is nearly straight.
        let times = (0..<keyframes).map { pow(Double($0) / Double(keyframes - 1), 2) }
        let position = CAKeyframeAnimation(keyPath: "position")
        position.values = times.map { NSValue(point: path.position(at: CGFloat($0 * end))) }
        position.keyTimes = times.map { NSNumber(value: $0) }
        position.calculationMode = .cubic

        // Sway once the pop is over, as paper does in the air.
        let swaySpeed = random(2...4)
        let amplitude = 60 / swaySpeed
        let sway = CAKeyframeAnimation(keyPath: "position.x")
        sway.values = (0...8).map { amplitude * sin(CGFloat($0) * .pi / 4) }
        sway.calculationMode = .cubic
        sway.isAdditive = true
        sway.beginTime = Double(random(0.6...1.2))
        sway.duration = Double(2 * .pi / swaySpeed)
        sway.repeatCount = .greatestFiniteMagnitude

        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = angle
        spin.toValue = angle + random(-6...6) * CGFloat(end)

        // Flutter: the piece turns over, its height going through zero to the back and again.
        let flipSpeed = random(4...10)
        let flip = CABasicAnimation(keyPath: "transform.scale.y")
        flip.fromValue = scale
        flip.toValue = -scale
        flip.duration = Double(.pi / flipSpeed)
        flip.autoreverses = true
        flip.repeatCount = .greatestFiniteMagnitude
        flip.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        flip.timeOffset = Double(random(0...(2 * .pi / flipSpeed)))

        var animations: [CAAnimation] = [position, sway, spin, flip]
        if end >= limit {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, NSNumber(value: (end - fadeTime) / end), 1]
            animations.append(fade)
        }
        layer.add(group(animations, duration: end), forKey: animationKey)
        return (layer, end)
    }

    /// One group per piece; it holds its last frame (off screen or faded) until the burst is cleaned up.
    private static func group(_ animations: [CAAnimation], duration: CFTimeInterval) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        return group
    }
}

/// A piece's path under linear air drag and gravity, in closed form:
/// v̇x = −k·vx, v̇y = −g − k·vy.
struct Flight {
    let origin: CGPoint
    let velocity: CGVector
    let drag: CGFloat
    let gravity: CGFloat

    func position(at t: CGFloat) -> CGPoint {
        let decay = (1 - exp(-drag * t)) / drag
        let terminal = gravity / drag
        return CGPoint(x: origin.x + velocity.dx * decay,
                       y: origin.y + (velocity.dy + terminal) * decay - terminal * t)
    }

    /// When the piece is back below `floor` and falling; `limit` if it is still up then.
    func exitTime(below floor: CGFloat, limit: CFTimeInterval) -> CFTimeInterval {
        let terminal = gravity / drag
        // Past the top of the arc the height only falls.
        let peak = velocity.dy > 0 ? log((velocity.dy + terminal) / terminal) / drag : 0
        var low = peak
        var high = CGFloat(limit)
        guard position(at: high).y < floor else { return limit }
        if position(at: low).y < floor { return Double(low) }
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if position(at: mid).y < floor { high = mid } else { low = mid }
        }
        return Double(high)
    }
}
