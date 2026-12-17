import XCTest
import TingCore
@testable import Ting

@MainActor
private final class RecordingOpener: LaunchaOpening {
    private(set) var opened: [URL] = []
    func openApp(at url: URL, name: String) async -> LaunchOutcome {
        opened.append(url)
        return .opened
    }
    func openFile(_ url: URL, name: String) async -> LaunchOutcome { .opened }
    func reveal(_ url: URL) -> LaunchOutcome { .revealed }
}

/// launcha's block of open windows, with a fake window source and a fake Accessibility check.
@MainActor
final class LaunchaWindowsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ting-launcha-windows-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        root = try XCTUnwrap(LaunchaPathPolicy.realURL(url))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Seven "Zeta" windows of an editor and one more.
    private let windows: [OpenWindow] = (0..<7).map {
        OpenWindow(pid: 301, bundleID: "com.example.editor", appName: "Editor", title: "zeta draft \($0 + 1)", index: $0)
    } + [OpenWindow(pid: 302, bundleID: "com.example.mail", appName: "Mail", title: "Inbox", index: 0)]

    private struct Fixture {
        var model: LaunchaModel
        var source: FakeOpenWindows
        var access: FakeAccessibility
        var opener: RecordingOpener
        var history: LaunchaHistoryStore
        var historyURL: URL
        var note: URL
    }

    private func makeModel(trusted: Bool = true, source custom: OpenWindowsSource? = nil) throws -> Fixture {
        let apps = root.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        for (name, id) in [("Zeta", "io.bobuk.zeta"), ("Alpha", "io.bobuk.alpha")] {
            let contents = apps.appendingPathComponent(name + ".app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": name, "CFBundleIdentifier": id, "CFBundlePackageType": "APPL"],
                                               format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let note = root.appendingPathComponent("Projects/zeta-note.txt")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: note)
        let source = FakeOpenWindows(windows)
        let access = FakeAccessibility(trusted)
        let opener = RecordingOpener()
        let home = root!
        let historyURL = root.appendingPathComponent("history.json")
        let history = LaunchaHistoryStore(url: historyURL)
        let model = LaunchaModel(opener: opener, historyStore: history,
                                 consent: LaunchaConsentStore(url: root.appendingPathComponent("consent.json")),
                                 usageStore: LaunchaHistoryStore(url: root.appendingPathComponent("usage.json")),
                                 home: home, windows: custom ?? source, windowsAccess: access.check,
                                 makeServices: { policy in
            LaunchaModel.Services(
                index: LaunchaAppIndex(home: home, protectedFolders: policy, roots: [apps]),
                spotlight: LaunchaSpotlight(home: home, protectedFolders: policy, debounce: .zero) { _ in [note] })
        }, requestFolderAccess: { _ in })
        return Fixture(model: model, source: source, access: access, opener: opener, history: history,
                       historyURL: historyURL, note: note)
    }

    private func wait(_ message: String, timeout: Duration = .seconds(3), until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition() {
            guard clock.now < end else { return XCTFail("Timed out waiting for \(message)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum Block: Equatable { case app, window, file, other }

    private func blocks(_ rows: [LaunchaRow]) -> [Block] {
        rows.map { row in
            switch row.kind {
            case .app: .app
            case .window: .window
            case .file: .file
            default: .other
            }
        }
    }

    func testWindowsComeAfterAppsAndBeforeFilesAtMostFive() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        model.windowSwitchEnabled = true
        model.open()
        try await wait("index") { model.hasIndex }
        model.query = "zeta"
        try await wait("windows and files") { model.rows.contains(where: \.isWindow) && model.rows.contains(where: \.isFile) }
        XCTAssertEqual(blocks(model.rows), [.app, .window, .window, .window, .window, .window, .file])
        XCTAssertEqual(model.rows.filter(\.isWindow).map(\.name), (1...5).map { "zeta draft \($0)" })
        XCTAssertEqual(model.rows.first(where: \.isWindow)?.detail, "Editor")
        // The best app stays selected while windows and files arrive.
        XCTAssertEqual(model.selectedRow?.name, "Zeta")
        XCTAssertEqual(fixture.source.requests, 1)
        // Typing more filters the windows already read.
        model.query = "zeta draft 7"
        XCTAssertEqual(model.rows.filter(\.isWindow).first?.name, "zeta draft 7")
        XCTAssertEqual(fixture.source.requests, 1)
        model.close()
        XCTAssertEqual(fixture.source.forgets, 1)
    }

    func testOtherLaunchaRowsComeBeforeWindowsAndTheCalculatorFirst() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        fixture.source.list = [OpenWindow(pid: 401, bundleID: nil, appName: "Sheets", title: "12*3 budget", index: 0),
                               OpenWindow(pid: 401, bundleID: nil, appName: "Sheets", title: "Switch plan", index: 1)]
        model.windowSwitchEnabled = true
        model.quicklinks = [Quicklink(name: "Switch notes", link: "https://example.com/switch")]
        model.open()
        try await wait("index") { model.hasIndex }
        model.query = "switch"
        try await wait("windows") { model.rows.contains(where: \.isWindow) }
        let kinds = model.rows.map(\.kind)
        let windowIndex = try XCTUnwrap(kinds.firstIndex { if case .window = $0 { true } else { false } })
        let quicklink = try XCTUnwrap(kinds.firstIndex { if case .quicklink = $0 { true } else { false } })
        let switchRow = try XCTUnwrap(kinds.firstIndex(of: .windowSwitch))
        XCTAssertLessThan(quicklink, windowIndex)
        XCTAssertLessThan(switchRow, windowIndex)
        model.query = "12*3"
        XCTAssertTrue(model.rows.first?.isCalculation == true)
        XCTAssertEqual(model.rows.first(where: \.isWindow)?.name, "12*3 budget")
        XCTAssertTrue(model.selectedRow?.isCalculation == true)
        model.close()
    }

    func testNoWindowsOnAnEmptyQueryOrWhenTurnedOff() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        model.open()
        try await wait("index") { model.hasIndex }
        XCTAssertFalse(model.rows.contains(where: \.isWindow))
        XCTAssertEqual(fixture.source.requests, 0, "an empty query never reads windows")
        model.close()

        model.windowsEnabled = false
        model.open()
        model.query = "zeta"
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(model.rows.contains(where: \.isWindow))
        XCTAssertEqual(fixture.source.requests, 0)
        model.close()

        var config = Config()
        config.launcha.windows = false
        let controller = LaunchaController(model: model, presentsWindow: false)
        controller.configure(config)
        XCTAssertFalse(model.windowsEnabled)
        config.launcha.windows = true
        controller.configure(config)
        XCTAssertTrue(model.windowsEnabled)
    }

    func testSwitchingToAWindowKeepsHistoryAndRankingUnchanged() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        model.open()
        try await wait("index") { model.hasIndex }
        model.query = "zeta"
        try await wait("windows") { model.rows.contains(where: \.isWindow) }
        let ranked = model.rows.filter(\.isApp).map(\.id)
        let before = await fixture.history.load().history
        let window = try XCTUnwrap(model.rows.first(where: \.isWindow))
        model.select(window.id)
        let outcome = await model.activateSelection()
        XCTAssertNil(outcome)
        XCTAssertEqual(fixture.source.switched, [windows[0]])
        XCTAssertTrue(fixture.opener.opened.isEmpty)
        XCTAssertFalse(model.isOpen)
        let after = await fixture.history.load().history
        XCTAssertEqual(before, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.historyURL.path), "nothing is written for a window")
        model.open()
        model.query = "zeta"
        XCTAssertEqual(model.rows.filter(\.isApp).map(\.id), ranked)
        XCTAssertNil(window.shortcutTarget)
        model.close()
    }

    /// Activating a window row closes launcha, which forgets the collected elements; the switch
    /// still brings that window forward, not only its app.
    func testActivatingAWindowRowBringsTheCollectedWindowForward() async throws {
        let system = RecordingSystemWindows(titles: ["zeta front", "zeta minimized"])
        let fixture = try makeModel(source: system.source)
        let model = fixture.model
        model.windowSwitchEnabled = true
        model.open()
        try await wait("index") { model.hasIndex }
        model.query = "zeta minimized"
        try await wait("window row") { model.rows.contains(where: \.isWindow) }
        let row = try XCTUnwrap(model.rows.first(where: \.isWindow))
        XCTAssertEqual(row.name, "zeta minimized")
        model.select(row.id)
        let outcome = await model.activateSelection()
        XCTAssertNil(outcome)
        XCTAssertFalse(model.isOpen)
        XCTAssertEqual(system.broughtForward, [AXUIElementGetPidOf(RecordingSystemWindows.element(1))])
        XCTAssertEqual(system.activated, [RecordingSystemWindows.app.pid])
        XCTAssertTrue(fixture.opener.opened.isEmpty)
    }

    func testWithoutAccessibilityNoBlockAndNoCallsAndNoPermissionWindow() async throws {
        let source = FakeOpenWindows(windows)
        let access = FakeAccessibility(false)
        let dir = root.appendingPathComponent("app")
        let app = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                           hotkeys: HotkeyService(register: { _, _ in .active }),
                           openWindows: source, accessibilityCheck: access.check)
        app.launcha.open()
        app.launcha.model.query = "zeta"
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(app.launcha.model.rows.contains(where: \.isWindow))
        XCTAssertEqual(source.requests, 0)
        XCTAssertFalse(app.accessibility.isOpen, "launcha never asks for the permission")
        app.launcha.close()

        // Same with the model alone.
        let fixture = try makeModel(trusted: false)
        fixture.model.open()
        fixture.model.query = "zeta"
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(fixture.model.rows.contains(where: \.isWindow))
        XCTAssertEqual(fixture.source.requests, 0)
        fixture.model.close()
    }
}
