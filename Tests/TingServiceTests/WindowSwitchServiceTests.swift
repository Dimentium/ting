import AppKit
import XCTest
import TingCore
@testable import Ting

/// A window source with synthetic windows: no test reads the windows of this Mac.
@MainActor
final class FakeOpenWindows: OpenWindowsSource {
    var list: [OpenWindow]
    /// Finish each collection after the first list; false keeps it open for `send`.
    var finishes = true
    private(set) var requests = 0
    private(set) var switched: [OpenWindow] = []
    private(set) var forgets = 0
    private var continuation: AsyncStream<[OpenWindow]>.Continuation?

    init(_ list: [OpenWindow] = []) { self.list = list }

    func windows() -> AsyncStream<[OpenWindow]> {
        requests += 1
        let (stream, continuation) = AsyncStream.makeStream(of: [OpenWindow].self)
        self.continuation = continuation
        continuation.yield(list)
        if finishes { continuation.finish() }
        return stream
    }

    /// More apps answered.
    func send(_ next: [OpenWindow]) {
        list = next
        continuation?.yield(next)
    }

    func switchTo(_ window: OpenWindow) async { switched.append(window) }
    func forget() { forgets += 1 }
}

/// The Accessibility permission as a test sets it.
@MainActor
final class FakeAccessibility {
    var trusted: Bool
    init(_ trusted: Bool) { self.trusted = trusted }
    var check: () -> Bool { { self.trusted } }
}

enum SampleWindows {
    static let all: [OpenWindow] = [
        OpenWindow(pid: 101, bundleID: "com.example.editor", appName: "Editor", title: "Plan.txt", index: 0),
        OpenWindow(pid: 102, bundleID: "com.example.browser", appName: "Browser", title: "Release notes", index: 0),
        OpenWindow(pid: 102, bundleID: "com.example.browser", appName: "Browser", title: "Inbox", index: 1),
        OpenWindow(pid: 103, bundleID: "com.example.mail", appName: "Mail", title: "Draft", index: 0, isMinimized: true),
        .otherSpace(pid: 104, bundleID: "com.example.music", appName: "Music"),
    ]
}

@MainActor
final class WindowSwitchServiceTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-window-switch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A temporary config and fake hotkeys: never the person's config or real global hotkeys.
    private func appModel(source: FakeOpenWindows, access: FakeAccessibility) -> (AppModel, HotkeyService) {
        let hotkeys = HotkeyService(register: { _, _ in .active })
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                             hotkeys: hotkeys, openWindows: source, accessibilityCheck: access.check)
        return (model, hotkeys)
    }

    private func controller(source: FakeOpenWindows, access: FakeAccessibility) -> WindowSwitchController {
        WindowSwitchController(source: source, access: AccessibilityAccess(check: access.check), presentsWindow: false)
    }

    private func wait(_ message: String, timeout: Duration = .seconds(3), until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition() {
            guard clock.now < end else { return XCTFail("Timed out waiting for \(message)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Accessibility

    func testWithoutAccessibilityThePanelExplainsAndNeverAsksTheSource() throws {
        let source = FakeOpenWindows(SampleWindows.all)
        let access = FakeAccessibility(false)
        let (model, _) = appModel(source: source, access: access)
        model.openWindowSwitch()
        XCTAssertTrue(model.windowSwitch.isOpen)
        XCTAssertTrue(model.windowSwitch.state.needsAccess)
        XCTAssertEqual(source.requests, 0)
        XCTAssertTrue(model.windowSwitch.state.rows.isEmpty)
        // The button opens Ting's existing Accessibility window.
        XCTAssertFalse(model.accessibility.isOpen)
        model.windowSwitch.requestAccess()
        XCTAssertTrue(model.accessibility.isOpen)
        XCTAssertTrue(model.windowSwitch.isOpen, "the panel stays open while access is granted")
        model.accessibility.close()
        model.windowSwitch.close()
    }

    func testGrantingAccessLoadsTheOpenPanelWithoutARestart() async throws {
        let source = FakeOpenWindows(SampleWindows.all)
        let access = FakeAccessibility(false)
        let switcher = controller(source: source, access: access)
        switcher.open()
        switcher.checkAccess()
        XCTAssertEqual(source.requests, 0)
        XCTAssertTrue(switcher.state.needsAccess)
        access.trusted = true
        switcher.checkAccess()
        XCTAssertFalse(switcher.state.needsAccess)
        XCTAssertEqual(source.requests, 1)
        try await wait("rows") { switcher.state.rows == SampleWindows.all }
        switcher.close()
    }

    // MARK: List and switching

    func testSecondRowIsSelectedOnAnEmptyQueryAndTheFirstWhileTyping() async throws {
        let source = FakeOpenWindows(SampleWindows.all)
        let switcher = controller(source: source, access: FakeAccessibility(true))
        switcher.open()
        XCTAssertEqual(source.requests, 1)
        try await wait("rows") { switcher.state.rows.count == SampleWindows.all.count }
        XCTAssertEqual(switcher.state.selection, 1)
        XCTAssertEqual(switcher.state.selected, SampleWindows.all[1])
        // Typing only filters the list it already has.
        switcher.state.query = "inbox"
        XCTAssertEqual(switcher.state.rows.map(\.title), ["Inbox"])
        XCTAssertEqual(switcher.state.selection, 0)
        switcher.state.query = "brow"
        XCTAssertEqual(switcher.state.rows.map(\.title), ["Release notes", "Inbox"])
        XCTAssertEqual(switcher.state.selection, 0)
        switcher.state.move(by: 1)
        XCTAssertEqual(switcher.state.selected?.title, "Inbox")
        XCTAssertEqual(source.requests, 1)
        switcher.close()
    }

    func testRowsArrivingLaterKeepTheChosenWindow() async throws {
        let source = FakeOpenWindows(Array(SampleWindows.all.prefix(2)))
        source.finishes = false
        let switcher = controller(source: source, access: FakeAccessibility(true))
        switcher.open()
        try await wait("first rows") { switcher.state.rows.count == 2 }
        XCTAssertEqual(switcher.state.selection, 1)
        switcher.state.move(by: -1)
        XCTAssertEqual(switcher.state.selected, SampleWindows.all[0])
        source.send(SampleWindows.all)
        try await wait("all rows") { switcher.state.rows.count == SampleWindows.all.count }
        XCTAssertEqual(switcher.state.selected, SampleWindows.all[0])
        switcher.close()
    }

    func testReturnSwitchesToTheSelectedWindowAndCloses() async throws {
        let source = FakeOpenWindows(SampleWindows.all)
        let access = FakeAccessibility(true)
        let (model, _) = appModel(source: source, access: access)
        model.openWindowSwitch()
        try await wait("rows") { model.windowSwitch.state.rows.count == SampleWindows.all.count }
        let task = try XCTUnwrap(model.windowSwitch.choose())
        await task.value
        XCTAssertEqual(source.switched, [SampleWindows.all[1]])
        XCTAssertFalse(model.windowSwitch.isOpen)
        // The other-Space row goes to its app.
        model.openWindowSwitch()
        try await wait("rows again") { model.windowSwitch.state.rows.count == SampleWindows.all.count }
        model.windowSwitch.state.query = "music"
        await model.windowSwitch.choose()?.value
        XCTAssertEqual(source.switched.last?.isOnOtherSpace, true)
        XCTAssertEqual(source.switched.last?.pid, 104)
    }

    func testTitlesLiveOnlyWhileTheListIsOpen() async throws {
        let source = FakeOpenWindows(SampleWindows.all)
        source.finishes = false
        let switcher = controller(source: source, access: FakeAccessibility(true))
        XCTAssertEqual(source.requests, 0, "nothing is read before the panel opens")
        switcher.open()
        try await wait("rows") { !switcher.state.rows.isEmpty }
        switcher.close()
        XCTAssertTrue(switcher.state.windows.isEmpty)
        XCTAssertTrue(switcher.state.rows.isEmpty)
        XCTAssertEqual(source.forgets, 1)
        // A late answer after closing is dropped.
        source.send(SampleWindows.all)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(switcher.state.windows.isEmpty)
        XCTAssertEqual(source.requests, 1)
    }

    func testOpeningFromTheHotkeyMenuAndBinding() async throws {
        let source = FakeOpenWindows(SampleWindows.all)
        let (model, _) = appModel(source: source, access: FakeAccessibility(true))
        model.update { $0.windowSwitch.hotkey = Hotkey(string: "ctrl+option+f15") }
        model.hotkeyPressed(.windowSwitch, at: 1)
        XCTAssertTrue(model.windowSwitch.isOpen)
        // Another panel closes it.
        model.openEmojja()
        XCTAssertFalse(model.windowSwitch.isOpen)
        model.emojja.close()
        // The menu item names the hotkey.
        let controller = StatusItemController(model: model, makesStatusItem: false, openSettings: {}, openWelcome: {})
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        XCTAssertTrue(menu.items.contains { $0.title == "Switch Window (\(Hotkey(string: "ctrl+option+f15")!.display))" })
    }

    // MARK: Hotkey and config

    func testHotkeyConflictsWithEmojja() throws {
        let (model, hotkeys) = appModel(source: FakeOpenWindows(), access: FakeAccessibility(true))
        let key = try XCTUnwrap(Hotkey(string: "ctrl+option+f14"))
        model.setEmojjaHotkey(key)
        model.setWindowSwitchHotkey(key)
        XCTAssertEqual(model.windowSwitchHotkeyProblem, "\(key.display) already opens emojja.")
        XCTAssertNotEqual(hotkeys.status(.windowSwitch), .active)
        XCTAssertEqual(hotkeys.status(.emojja), .active)
        XCTAssertTrue(model.needsAttention)
        let other = try XCTUnwrap(Hotkey(string: "ctrl+option+f15"))
        model.setWindowSwitchHotkey(other)
        XCTAssertNil(model.windowSwitchHotkeyProblem)
        XCTAssertEqual(hotkeys.status(.windowSwitch), .active)
        // launcha shows it and refuses it for Emojja.
        XCTAssertEqual(model.launcha.chrome.hotkeys[.launcher(.windowSwitch)], other)
        XCTAssertNotNil(LaunchaShortcuts.problem(for: other, target: .launcher(.emojja), in: model.config))
    }

    func testOpenWindowsBindingSurvivesSaveAndLoad() throws {
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var config = Config()
        config.items = [.open("w", "Windows", .windows)]
        config.windowSwitch.hotkey = Hotkey(string: "ctrl+option+w")
        config.launcha.windows = false
        try store.write(config)
        let loaded = try store.load().get()
        XCTAssertEqual(loaded.items.first?.action, .open(.windows))
        XCTAssertEqual(loaded.windowSwitch.hotkey, Hotkey(string: "ctrl+option+w"))
        XCTAssertFalse(loaded.launcha.windows)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertTrue(text.contains(#""open" : "windows""#) || text.contains(#""open":"windows""#), text)
        XCTAssertTrue(TingPanel.allCases.contains(.windows), "Bindings › + › Open lists it")
    }

    // MARK: The real collector, with fake apps

    func testRowsComeBeforeAHungAppAndItsTimeoutGivesNoRows() async throws {
        let release = DispatchSemaphore(value: 0)
        addTeardownBlock { release.signal() }
        let fast = WindowSwitchTarget(pid: 201, bundleID: "com.example.fast", name: "Fast")
        let hung = WindowSwitchTarget(pid: 202, bundleID: "com.example.hung", name: "Hung")
        let source = SystemOpenWindows(
            runningApps: { [hung, fast] },
            readScreen: { WindowSwitchScreen(frontToBack: [202, 201], withWindows: [201, 202]) },
            readApp: { app in
                if app.pid == 202 {
                    // An app that never answers in time.
                    _ = release.wait(timeout: .now() + 5)
                    return (WindowSwitchApp(pid: app.pid, bundleID: app.bundleID, name: app.name,
                                            windows: [.init(title: "Late")]), [])
                }
                return (WindowSwitchApp(pid: app.pid, bundleID: app.bundleID, name: app.name,
                                        windows: [.init(title: "Notes")]), [])
            },
            deadline: .milliseconds(300))
        let clock = ContinuousClock()
        let start = clock.now
        var lists: [[OpenWindow]] = []
        for await list in source.windows() { lists.append(list) }
        let elapsed = clock.now - start
        XCTAssertEqual(lists.first?.map(\.displayTitle), ["Notes"], "the fast app's rows come first")
        XCTAssertFalse(lists.joined().contains { $0.appName == "Hung" }, "a hung app gives an empty result")
        XCTAssertLessThan(elapsed, .seconds(2), "the hung app does not hold the list")
        // A window that is gone (no element kept) only activates its app; nothing crashes.
        await source.switchTo(OpenWindow(pid: Int32.max - 7, bundleID: nil, appName: "Gone", title: "Gone", index: 3))
        source.forget()
    }
}
