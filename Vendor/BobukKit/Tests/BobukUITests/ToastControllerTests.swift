import AppKit
import SwiftUI
import Testing
@testable import BobukUI

/// Toasts are ordered in off every display and never activate the app; timers are captured, not awaited.
@MainActor @Suite(.serialized) struct ToastControllerTests {
    final class Timers {
        var scheduled: [(delay: TimeInterval, work: DispatchWorkItem)] = []
        /// Fires the last timer the way the main queue would: a cancelled item does not run.
        func fireLast() {
            guard let last = scheduled.last, !last.work.isCancelled else { return }
            last.work.perform()
        }
    }

    private func makeToast(_ timers: Timers) -> ToastController {
        let toast = ToastController(palette: .bobukAmber)
        toast.placePanel = { panel, size in
            panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), display: false)
        }
        toast.schedule = { delay, work in timers.scheduled.append((delay, work)) }
        return toast
    }

    private func click(_ panel: NSWindow, at point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            panel.sendEvent(event)
        }
    }

    private func center(_ panel: NSWindow) -> CGPoint {
        CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
    }

    @Test func plainToastHidesAfterThreeSecondsAndPassesClicksThrough() throws {
        let timers = Timers()
        let toast = makeToast(timers)
        toast.show("Safari: app not found")
        let panel = try #require(toast.window)
        #expect(toast.isVisible)
        #expect(panel.ignoresMouseEvents)
        #expect(panel.contentView?.hitTest(center(panel)) == nil)
        #expect(timers.scheduled.map(\.delay) == [3])
        timers.fireLast()
        #expect(!toast.isVisible)
    }

    @Test func realTimerHidesTheToast() async throws {
        let toast = ToastController(palette: .bobukAmber)
        toast.placePanel = { panel, size in
            panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), display: false)
        }
        toast.show("Short", duration: 0.05)
        #expect(toast.isVisible)
        for _ in 0..<50 where toast.isVisible { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!toast.isVisible)
    }

    @Test func persistentToastStaysUntilHide() {
        let timers = Timers()
        let toast = makeToast(timers)
        toast.show("Running Backup", indicator: .progress, duration: nil)
        #expect(timers.scheduled.isEmpty)
        #expect(toast.isVisible)
        toast.hide()
        #expect(!toast.isVisible)
    }

    @Test func persistentToastReplacesATimedOne() {
        let timers = Timers()
        let toast = makeToast(timers)
        toast.show("Copied")
        let timed = timers.scheduled[0].work
        toast.show("Running Backup", indicator: .progress, duration: nil)
        #expect(timed.isCancelled)
        // Even a timer that already left the queue must not hide the newer toast.
        timed.perform()
        #expect(toast.isVisible)
        #expect(timers.scheduled.count == 1)
    }

    @Test func newTimedToastRestartsTheTimer() {
        let timers = Timers()
        let toast = makeToast(timers)
        toast.show("First")
        let first = timers.scheduled[0].work
        toast.show("Second", duration: 5)
        #expect(first.isCancelled)
        first.perform()
        #expect(toast.isVisible)
        #expect(timers.scheduled.map(\.delay) == [3, 5])
        timers.fireLast()
        #expect(!toast.isVisible)
    }

    @Test func firstClickRunsTheActionAndHides() throws {
        let timers = Timers()
        let toast = makeToast(timers)
        var clicks = 0
        toast.show("Running Backup", indicator: .progress, duration: nil, onClick: { clicks += 1 })
        let panel = try #require(toast.window)
        #expect(!panel.ignoresMouseEvents)
        #expect(!panel.isKeyWindow)
        #expect(panel.contentView?.acceptsFirstMouse(for: nil) == true)
        click(panel, at: center(panel))
        #expect(clicks == 1)
        #expect(!toast.isVisible)
        #expect(!panel.isKeyWindow && !panel.isMainWindow)
        #expect(NSApp.keyWindow !== panel)
    }

    @Test func clicksInTheTransparentMarginMiss() throws {
        let timers = Timers()
        let toast = makeToast(timers)
        var clicks = 0
        toast.show("Running Backup", duration: nil, onClick: { clicks += 1 })
        let panel = try #require(toast.window)
        click(panel, at: CGPoint(x: 2, y: 2))
        #expect(clicks == 0)
        #expect(toast.isVisible)
    }

    @Test func clickableHUDCannotBecomeKeyOrMain() throws {
        let timers = Timers()
        let toast = makeToast(timers)
        toast.show("Backup finished", indicator: .success, onClick: {})
        let panel = try #require(toast.window)
        #expect(panel.kind == .hud)
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        toast.hide()
    }

    @Test func plainToastDropsThePreviousClickAction() throws {
        let timers = Timers()
        let toast = makeToast(timers)
        var clicks = 0
        toast.show("Running Backup", indicator: .progress, duration: nil, onClick: { clicks += 1 })
        toast.show("Copied")
        let panel = try #require(toast.window)
        #expect(panel.ignoresMouseEvents)
        #expect(panel.contentView?.hitTest(center(panel)) == nil)
        click(panel, at: center(panel))
        #expect(clicks == 0)
        #expect(toast.isVisible)
        toast.hide()
    }

    @Test func indicatorsKeepTheCapsuleSize() {
        let sizes = [ToastIndicator.progress, .success, .failure].map { indicator in
            NSHostingView(rootView: ToastCapsule(message: "Backup Photos", indicator: indicator, palette: .bobukAmber)).fittingSize
        }
        #expect(Set(sizes.map(\.width)).count == 1)
        #expect(Set(sizes.map(\.height)).count == 1)
        let plain = NSHostingView(rootView: ToastCapsule(message: "Backup Photos", palette: .bobukAmber)).fittingSize
        #expect(plain.height == sizes[0].height)
    }
}
