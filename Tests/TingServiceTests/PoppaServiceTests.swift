import AppKit
import QuartzCore
import XCTest
import TingCore
@testable import Ting

@MainActor
final class PoppaServiceTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-poppa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Three displays side by side, the pointer on the middle one.
    private static let threeScreens = PoppaShow.Displays(
        all: [CGRect(x: -1920, y: 0, width: 1920, height: 1080), CGRect(x: 0, y: 0, width: 2560, height: 1440),
              CGRect(x: 2560, y: -300, width: 1080, height: 1920)],
        pointer: CGRect(x: 0, y: 0, width: 2560, height: 1440))

    /// Ends of bursts as the show schedules them, run by hand.
    private final class Ends {
        var pending: [(delay: TimeInterval, action: @MainActor @Sendable () -> Void)] = []
    }

    private func show(_ displays: PoppaShow.Displays? = nil, reduceMotion: Bool = false) -> (PoppaShow, Ends) {
        let displays = displays ?? Self.threeScreens
        let ends = Ends()
        let show = PoppaShow(presentsWindow: false, displays: { displays }, reduceMotion: { reduceMotion },
                             schedule: { delay, action in ends.pending.append((delay, action)) })
        return (show, ends)
    }

    /// A temporary config and fake hotkeys: never the person's config, real hotkeys or confetti on screen.
    private func appModel(reduceMotion: Bool = false) -> (AppModel, HotkeyService) {
        let hotkeys = HotkeyService(register: { _, _ in .active })
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                             hotkeys: hotkeys, poppa: show(reduceMotion: reduceMotion).0)
        return (model, hotkeys)
    }

    private func group(_ layer: CALayer) throws -> CAAnimationGroup {
        try XCTUnwrap(layer.animation(forKey: PoppaBurst.animationKey) as? CAAnimationGroup)
    }

    private func keyPaths(_ group: CAAnimationGroup) -> Set<String> {
        Set((group.animations ?? []).compactMap { ($0 as? CAPropertyAnimation)?.keyPath })
    }

    // MARK: The burst

    func testMaximumBurstOnThreeScreensInstallsOneBoundedGroupPerPiece() throws {
        let (show, ends) = show()
        let settings = PoppaSettings(pieces: 5000)
        XCTAssertEqual(settings.pieces, 1000)
        let clock = ContinuousClock()
        let start = clock.now
        show.fire(settings, skinTone: .none)
        let setup = clock.now - start
        print("Poppa: 6000-piece setup on three displays took \(setup)")

        XCTAssertTrue(show.isFiring)
        XCTAssertEqual(show.scenes.map(\.frame), Self.threeScreens.all)
        XCTAssertTrue(show.scenes.allSatisfy { $0.window == nil })
        let pieces = show.scenes.flatMap { $0.burst.root.sublayers ?? [] }
        XCTAssertEqual(pieces.count, 6000)
        for scene in show.scenes {
            XCTAssertEqual(scene.burst.root.bounds.size, scene.frame.size)
            XCTAssertEqual(scene.burst.root.sublayers?.count, 2000)
            // Both cannons: half the pieces start in each bottom corner.
            let starts = (scene.burst.root.sublayers ?? []).map(\.position)
            XCTAssertEqual(starts.filter { $0 == .zero }.count, 1000)
            XCTAssertEqual(starts.filter { $0 == CGPoint(x: scene.frame.width, y: 0) }.count, 1000)
        }
        for piece in pieces {
            let group = try group(piece)
            XCTAssertTrue(keyPaths(group).isSuperset(of: ["position", "position.x", "transform.rotation.z", "transform.scale.y"]))
            XCTAssertGreaterThan(group.duration, 0)
            XCTAssertLessThanOrEqual(group.duration, PoppaBurst.limit)
            let path = try XCTUnwrap(group.animations?.first { ($0 as? CAPropertyAnimation)?.keyPath == "position" } as? CAKeyframeAnimation)
            XCTAssertEqual(path.values?.count, PoppaBurst.keyframes)
        }
        // One end for the whole burst, after its longest piece.
        XCTAssertEqual(ends.pending.count, 1)
        let longest = show.scenes.map(\.burst.duration).max() ?? 0
        XCTAssertEqual(ends.pending.first?.delay ?? 0, longest + 0.1, accuracy: 0.001)
        XCTAssertLessThan(setup, .seconds(10))
    }

    func testPiecesClimbThenFallOffTheBottom() {
        let flight = Flight(origin: .zero, velocity: CGVector(dx: 900, dy: 1600), drag: 2, gravity: 650)
        let end = flight.exitTime(below: -30, limit: PoppaBurst.limit)
        XCTAssertLessThan(end, PoppaBurst.limit)
        XCTAssertGreaterThan(flight.position(at: 0.5).y, 300)
        XCTAssertEqual(flight.position(at: CGFloat(end)).y, -30, accuracy: 0.1)
        // Drag stops the sideways flight at speed / drag.
        XCTAssertEqual(flight.position(at: 60).x, 450, accuracy: 0.1)
        // Floaty settings outlast the limit and fade.
        let slow = Flight(origin: .zero, velocity: CGVector(dx: 0, dy: 5000), drag: 1.6, gravity: 100)
        XCTAssertEqual(slow.exitTime(below: -30, limit: 10), 10)
    }

    func testEndCleansUpAndStaleEndsChangeNothing() throws {
        let (show, ends) = show()
        let settings = PoppaSettings(pieces: 50)
        show.fire(settings, skinTone: .none)
        let first = show.scenes.map(\.burst.root)
        XCTAssertTrue(first.allSatisfy { $0.sublayers?.isEmpty == false })

        // Fired again: the first burst is gone at once.
        show.fire(settings, skinTone: .none)
        XCTAssertTrue(first.allSatisfy { $0.sublayers == nil })
        let second = show.scenes.map(\.burst.root)
        XCTAssertEqual(ends.pending.count, 2)
        ends.pending[0].action()
        XCTAssertTrue(show.isFiring, "the first burst's end leaves the second one")
        XCTAssertTrue(second.allSatisfy { $0.sublayers?.count == 100 })

        ends.pending[1].action()
        XCTAssertFalse(show.isFiring)
        XCTAssertTrue(show.scenes.isEmpty)
        XCTAssertTrue(second.allSatisfy { $0.sublayers == nil })

        // Stopped: its end comes later and must not touch the next burst.
        show.fire(settings, skinTone: .none)
        show.stop()
        XCTAssertFalse(show.isFiring)
        show.fire(settings, skinTone: .none)
        ends.pending[2].action()
        XCTAssertTrue(show.isFiring)
        XCTAssertEqual(show.scenes.count, 3)
        ends.pending[3].action()
        XCTAssertFalse(show.isFiring)
    }

    func testAllUsesEveryDisplayAndCurrentThePointer() {
        let displays = Self.threeScreens
        XCTAssertEqual(PoppaShow.frames(for: .all, in: displays), displays.all)
        XCTAssertEqual(PoppaShow.frames(for: .current, in: displays), [displays.all[1]])
        XCTAssertEqual(PoppaShow.frames(for: .current, in: .init(all: displays.all, pointer: nil)), [])

        let (show, _) = show()
        show.fire(PoppaSettings(screens: .current, pieces: 50), skinTone: .none)
        XCTAssertEqual(show.scenes.map(\.frame), [displays.all[1]])
        let (nowhere, ends) = self.show(.init(all: [], pointer: nil))
        nowhere.fire(PoppaSettings(screens: .current), skinTone: .none)
        XCTAssertFalse(nowhere.isFiring)
        XCTAssertTrue(ends.pending.isEmpty)
    }

    /// The overlay as built, never ordered on screen.
    func testOverlayIsAClickThroughHUDAtScreenSaverLevel() throws {
        let frame = CGRect(x: 2560, y: -300, width: 1080, height: 1920)
        let overlay = PoppaShow.overlay(frame: frame)
        XCTAssertEqual(overlay.kind, .hud)
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(overlay.frame, frame)
        XCTAssertFalse(overlay.isOpaque)
        XCTAssertEqual(overlay.backgroundColor.alphaComponent, 0)
        XCTAssertFalse(overlay.hasShadow)
        XCTAssertTrue(overlay.ignoresMouseEvents)
        XCTAssertFalse(overlay.canBecomeKey)
        XCTAssertFalse(overlay.canBecomeMain)
        XCTAssertEqual(overlay.level, .screenSaver)
        XCTAssertTrue(overlay.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(overlay.collectionBehavior.contains(.fullScreenAuxiliary))
        let layer = try XCTUnwrap(overlay.contentView?.layer)
        XCTAssertEqual(layer.bounds.size, frame.size)
    }

    // MARK: Through the app

    func testHotkeyFiresAndLeavesPanelsOpen() throws {
        let (model, hotkeys) = appModel()
        let key = try XCTUnwrap(Hotkey(string: "ctrl+option+f15"))
        model.setPoppaHotkey(key)
        XCTAssertEqual(hotkeys.status(.poppa), .active)
        model.openEmojja()
        model.hotkeyPressed(.poppa, at: 1)
        XCTAssertTrue(model.poppa.isFiring)
        XCTAssertTrue(model.emojja.isOpen)
        model.emojja.close()

        let controller = StatusItemController(model: model, makesStatusItem: false, openSettings: {}, openWelcome: {})
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        let item = try XCTUnwrap(menu.items.first { $0.title == "Fire Poppa (\(key.display))" })
        model.poppa.stop()
        let action = try XCTUnwrap(item.action)
        _ = (item.target as? NSObject)?.perform(action, with: item)
        XCTAssertTrue(model.poppa.isFiring, "the menu item fires")
    }

    func testSelectaBindingFiresPoppa() async throws {
        let (model, _) = appModel()
        // The temporary config and fake hotkeys; start wires selecta to the model.
        model.start()
        let item = Item.open("p", "Confetti", .poppa)
        model.update { $0.items = [item] }
        model.leader.onRun?(item)
        for _ in 0..<50 where !model.poppa.isFiring {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.poppa.isFiring)
    }

    func testEmojiTakeEmojjasSkinToneEverywhere() throws {
        let (model, _) = appModel()
        model.update {
            $0.emojja.skinTone = .dark
            $0.poppa = PoppaSettings(screens: .current, pieces: 50, shape: .emoji,
                                     emojiSets: [.init(name: "Hands", emoji: "👍")], emojiSet: "Hands")
        }
        let toned = try XCTUnwrap(PoppaPieces.image("👍🏿", size: 1))
        let check = { (what: String) in
            let pieces = model.poppa.scenes.flatMap { $0.burst.root.sublayers ?? [] }
            XCTAssertEqual(pieces.count, 100, what)
            XCTAssertTrue(pieces.allSatisfy { ($0.contents as CFTypeRef?) === toned }, what)
        }
        model.firePoppa()
        check("hotkey, menu, launcha and bindings")
        model.previewPoppa(model.config.poppa)
        check("Settings' Preview and the previews after a change")
    }

    func testReduceMotionShowsAFewStillPiecesThatFade() throws {
        let (model, _) = appModel(reduceMotion: true)
        model.update { $0.poppa = PoppaSettings(screens: .all, pieces: 1000) }
        for fire in [{ model.firePoppa() }, { model.previewPoppa(model.config.poppa) }] {
            fire()
            XCTAssertEqual(model.poppa.scenes.count, 3)
            for scene in model.poppa.scenes {
                let pieces = scene.burst.root.sublayers ?? []
                XCTAssertFalse(pieces.isEmpty)
                XCTAssertLessThanOrEqual(pieces.count, 12)
                for piece in pieces {
                    let group = try group(piece)
                    // Nothing moves: only the opacity changes, and only in the last half second.
                    XCTAssertEqual(keyPaths(group), ["opacity"])
                    let fade = try XCTUnwrap(group.animations?.first as? CAKeyframeAnimation)
                    XCTAssertEqual((fade.values as? [NSNumber])?.map(\.doubleValue), [1, 1, 0])
                    let fadeStart = try XCTUnwrap(fade.keyTimes?[1].doubleValue) * group.duration
                    XCTAssertEqual(group.duration - fadeStart, 0.5, accuracy: 0.0001)
                }
            }
        }
    }

    func testEmojiPicturesAreTwiceThePieceSize() throws {
        for (scale, side) in [(1.0, 44), (3.0, 132), (1.0, 44)] {
            let image = try XCTUnwrap(PoppaPieces.image("🎄", size: scale))
            XCTAssertEqual(image.width, side)
            XCTAssertEqual(image.height, side)
        }
    }

    func testEveryShapeDrawsAPieceAndEmojiFallsBackToPaper() {
        let color = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        for shape in PoppaSettings.Shape.allCases {
            XCTAssertGreaterThan(PoppaPieces.layer(shape, color: color).bounds.width, 0, shape.rawValue)
        }
        let paper = PoppaPieces.layer(.emoji, color: color)
        XCTAssertEqual(paper.backgroundColor, color)
        XCTAssertEqual(paper.cornerRadius, 1)
    }

    func testPausedTingFiresNothing() {
        let (model, _) = appModel()
        model.isPaused = true
        model.firePoppa()
        XCTAssertFalse(model.poppa.isFiring)
    }

    func testHotkeyConflictsWithEmojja() throws {
        let (model, hotkeys) = appModel()
        let key = try XCTUnwrap(Hotkey(string: "ctrl+option+f14"))
        model.setEmojjaHotkey(key)
        model.setPoppaHotkey(key)
        XCTAssertEqual(model.poppaHotkeyProblem, "\(key.display) already opens emojja.")
        XCTAssertNotEqual(hotkeys.status(.poppa), .active)
        XCTAssertTrue(model.needsAttention)
    }

    func testLaunchaFindsItAsConfetti() async {
        final class DummyOpener: LaunchaOpening {
            func openApp(at url: URL, name: String) async -> LaunchOutcome { .opened }
            func openFile(_ url: URL, name: String) async -> LaunchOutcome { .opened }
            func reveal(_ url: URL) -> LaunchOutcome { .revealed }
        }
        let model = LaunchaModel(
            opener: DummyOpener(),
            historyStore: LaunchaHistoryStore(url: dir.appendingPathComponent("history.json")),
            consent: LaunchaConsentStore(url: dir.appendingPathComponent("consent.json")),
            usageStore: LaunchaHistoryStore(url: dir.appendingPathComponent("usage.json")),
            lowkeySites: { [] },
            runningAppIDs: { LaunchaRunningApps() },
            makeServices: { _ in
                LaunchaModel.Services(index: LaunchaAppIndex(roots: []), spotlight: LaunchaSpotlight())
            }
        )
        var fired = false
        model.emojjaEnabled = true
        model.poppaEnabled = true
        model.onFirePoppa = { fired = true }
        model.open()
        for query in ["poppa", "confetti"] {
            model.query = query
            XCTAssertEqual(model.rows.first?.kind, .poppa, query)
        }
        _ = await model.activateSelection()
        XCTAssertTrue(fired)
        XCTAssertFalse(model.isOpen)
    }
}
