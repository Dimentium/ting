import BobukTestSupport
import AppKit
import SwiftUI
import XCTest
import TingCore
import BobukUI
@testable import Ting

@MainActor
final class SettingsLayoutTests: XCTestCase {
    func testSettingsPagesRenderWithoutShowingWindows() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")))
        let cases: [(String, SettingsRoot)] = SettingsPage.allCases.map { ($0.rawValue, SettingsRoot(page: $0)) }
            + [("search", SettingsRoot(query: "days")), ("empty-search", SettingsRoot(query: "not-a-setting"))]
        for (name, root) in cases {
            let hosting = ChromeWindow.hosting(root.environment(model))
            let size = NSSize(width: 1040, height: 720)
            let window = SettingsWindow.make(contentSize: size)
            window.isReleasedWhenClosed = false
            window.setContent(hosting)
            hosting.setFrameSize(size)
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertLessThanOrEqual(hosting.fittingSize.width, size.width)
            XCTAssertLessThanOrEqual(hosting.fittingSize.height, size.height)
            XCTAssertFalse(window.isVisible)
            if let path = ProcessInfo.processInfo.environment["TING_SETTINGS_PREVIEW_DIR"] {
                let output = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("\(name).png"))
            }
            window.close()
        }
    }

    func testFormsCenterInWideWindowAndTablesFillDetailPane() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")))
        // The detail pane runs from the sidebar's 1 pt divider to the trailing edge of the body.
        let paneLeading = SettingsSidebar.width + 1
        let wide: CGFloat = 1740

        let (windowsWindow, windowsHosting) = hiddenSettings(.windows, model: model)
        defer { windowsWindow.close() }
        for width in [SettingsWindow.minimumContentSize.width, wide] {
            try await resize(windowsWindow, hosting: windowsHosting, bodyWidth: width)
            let form = try markedScrollView(WindowSettingsView.formMarker, in: windowsHosting)
            let frame = form.convert(form.bounds, to: windowsHosting)
            let leadingMargin = frame.minX - paneLeading, trailingMargin = width - frame.maxX
            if width == wide {
                XCTAssertLessThanOrEqual(frame.width, SettingsRoot.formMaxWidth + 1, "form \(frame) at \(width)")
                XCTAssertEqual(leadingMargin, trailingMargin, accuracy: 1, "form \(frame) at \(width)")
            } else {
                XCTAssertEqual(leadingMargin, 0, accuracy: 1, "form \(frame) at \(width)")
                XCTAssertEqual(trailingMargin, 0, accuracy: 1, "form \(frame) at \(width)")
            }
        }
        XCTAssertFalse(windowsWindow.isVisible)

        for page in [SettingsPage.bindings, .quicklinks] {
            let (window, hosting) = hiddenSettings(page, model: model)
            defer { window.close() }
            try await resize(window, hosting: hosting, bodyWidth: wide)
            let tables = views(of: NSTableView.self, in: hosting)
            XCTAssertEqual(tables.count, 1, "\(page): expected one table, found \(tables.count)")
            let scroll = try XCTUnwrap(tables.first?.enclosingScrollView, "\(page): the table has no scroll view")
            let frame = scroll.convert(scroll.bounds, to: hosting)
            XCTAssertEqual(frame.minX, paneLeading, accuracy: 1, "\(page) table \(frame)")
            XCTAssertEqual(frame.maxX, wide, accuracy: 1, "\(page) table \(frame)")
            XCTAssertFalse(window.isVisible)
        }
    }

    private func hiddenSettings(_ page: SettingsPage, model: AppModel) -> (ChromeWindow, NSView) {
        let hosting = ChromeWindow.hosting(SettingsRoot(page: page).environment(model))
        let window = SettingsWindow.make(contentSize: SettingsWindow.minimumContentSize)
        window.isReleasedWhenClosed = false
        window.setContent(hosting)
        return (window, hosting)
    }

    /// Resizes the body and waits, for at most two seconds, until SwiftUI has laid out the new width.
    private func resize(_ window: ChromeWindow, hosting: NSView, bodyWidth: CGFloat) async throws {
        window.setContentSize(ChromeMetrics.windowSize(forBody: NSSize(width: bodyWidth, height: 600)))
        let deadline = Date().addingTimeInterval(2)
        var previous: [NSRect] = []
        while Date() < deadline {
            hosting.layoutSubtreeIfNeeded()
            let frames = views(of: NSScrollView.self, in: hosting).map { $0.convert($0.bounds, to: hosting) }
            // Done when the body has the new width and the scroll views kept their frames for one more pass.
            if abs(hosting.bounds.width - bodyWidth) < 0.5, !frames.isEmpty, frames == previous { return }
            previous = frames
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Settings did not lay out a \(bodyWidth) pt body within 2 s (body \(hosting.bounds.width) pt)")
    }

    /// The scroll view that encloses the marker view inside a form; fails when it is missing or ambiguous.
    private func markedScrollView(_ id: NSUserInterfaceItemIdentifier, in root: NSView) throws -> NSScrollView {
        let markers = views(of: NSView.self, in: root).filter { $0.identifier == id }
        guard markers.count == 1 else {
            struct LookupFailure: Error, CustomStringConvertible { let description: String }
            throw LookupFailure(description: "expected one form marker \(id.rawValue), found \(markers.count)")
        }
        return try XCTUnwrap(markers[0].enclosingScrollView, "marker \(id.rawValue) is not inside a scroll view")
    }

    private func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(of: type, in: $0) }
    }

    func testWidgaBlockUsageAndStatus() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let config = try temp.file("config.json")
        try Data("{}".utf8).write(to: config)
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config))
        let folder = model.widgaStore.folderURL
        let micro = model.microStore.folderURL
        for url in [folder, micro] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("format: ting.microapp/2\nid: sample\ndescription: Example\ninput: none\nsteps:\n  - command: echo test\n".utf8)
            .write(to: micro.appendingPathComponent("sample.yaml"))
        try Data("invalid: true".utf8).write(to: folder.appendingPathComponent("broken.yaml"))
        for (id, source) in [("unused", "system: clock"), ("activity", "micro: sample\n  mode: stream"), ("clock", "system: clock"),
                             ("mail", "system: badges\n  bundleID: com.apple.mail")] {
            let text = id == "clock" ? "{time}" : (id == "mail" ? "Mail {label}" : "{value}")
            try Data("""
            format: ting.widga.block/1
            id: \(id)
            description: Test
            source:
              \(source)
            view:
              text: "\(text)"
              background: "#243348"
              foreground: "#C3E4F9"
              padding: [3, 7]
              radius: 6
            """.utf8)
                .write(to: folder.appendingPathComponent("\(id).yaml"))
        }
        try Data("format: ting.widga.layer/1\nwidgets:\n  - id: main\n    relativeTo: screen:top\n    anchor: top\n    gap: 5\n    content: [activity, clock, mail]\n  - id: linked\n    relativeTo: widget:main:right\n    anchor: left\n    content: [clock]\n".utf8)
            .write(to: folder.appendingPathComponent("layout.yaml"))
        model.reload()
        XCTAssertNil(model.widgaCatalog)
        model.update { $0.widga.enabled = true }
        await model.widgaStore.pendingReload?.value
        let entries = try XCTUnwrap(model.widgaCatalog?.entries)
        let unused = try XCTUnwrap(entries.first { $0.id == "unused" })
        let broken = try XCTUnwrap(entries.first { $0.file == "broken.yaml" })
        XCTAssertEqual(WidgaRow(unused, model: model).status, .unplaced)
        XCTAssertEqual(WidgaRow(broken, model: model).status, .invalid)
        let stream = try XCTUnwrap(entries.first { $0.id == "activity" })
        let clock = try XCTUnwrap(entries.first { $0.id == "clock" })
        XCTAssertEqual(WidgaRow(clock, model: model).status, .waiting)
        model.widgaStates = ["activity": .visible, "clock": .failed]
        XCTAssertEqual(WidgaRow(stream, model: model).status, .approval)
        XCTAssertNotNil(WidgaRow(stream, model: model).micro)
        XCTAssertEqual(WidgaRow(clock, model: model).status, .failed)
        model.setWidgetEnabled(false, id: "main")
        XCTAssertThrowsError(try model.widgetVisibility("linked", .show))
        XCTAssertEqual(clock.owners, ["main", "linked"])
        XCTAssertEqual(stream.owners, ["main"])
        XCTAssertEqual(WidgaRow(stream, model: model).status, .disabled)
        model.setWidgetEnabled(true, id: "main")
        model.widgaStates = ["clock": .visible]
        XCTAssertEqual(WidgaRow(clock, model: model).status, .visible)
        model.widgaStates["clock"] = .hidden
        model.toggleWidget("linked")
        XCTAssertEqual(WidgaRow(clock, model: model).status, .hidden)
        model.toggleWidget("main")
        XCTAssertEqual(WidgaRow(clock, model: model).status, .hiddenBySelecta)
        let saved = model.config
        XCTAssertThrowsError(try model.widgetVisibility("unknown", .toggle))
        let child = try model.widgetVisibility("linked", .show)
        XCTAssertFalse(child.hidden)
        XCTAssertFalse(child.visible)
        XCTAssertTrue(try model.widgetVisibility("main", .status).hidden)
        XCTAssertTrue(try model.widgetVisibility("main", .show).visible)
        XCTAssertTrue(try model.widgetVisibility("main", .show).visible)
        XCTAssertFalse(try model.widgetVisibility("widga", .hide).visible)
        XCTAssertFalse(try model.widgetVisibility("linked", .status).visible)
        XCTAssertTrue(try model.widgetVisibility("widga", .toggle).visible)
        XCTAssertTrue(try model.widgetVisibility("linked", .status).visible)
        XCTAssertEqual(model.config, saved)
        model.widgaStates["clock"] = .retrying
        XCTAssertEqual(WidgaRow(clock, model: model).status, .retrying)
        let mail = try XCTUnwrap(entries.first { $0.id == "mail" })
        model.widgaStates["mail"] = .hiddenByStyle
        XCTAssertEqual(WidgaRow(mail, model: model).status, .hiddenByStyle)
        model.widgaStates["mail"] = .accessibilityRequired
        let denied = WidgaRow(mail, model: model)
        XCTAssertEqual(denied.status, .accessibility)
        XCTAssertFalse(denied.canRetry)
        XCTAssertNil(denied.micro)
        model.widgaStates["mail"] = .dockUnavailable
        XCTAssertTrue(WidgaRow(mail, model: model).canRetry)
        model.widgaStates["clock"] = .bindingFailed
        let failed = WidgaRow(clock, model: model)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(failed.detail.contains("template"))
        XCTAssertFalse(failed.canRetry)
        XCTAssertEqual(model.widgaCatalog?.entries.filter(\.isPlaced).count, 3)
    }

    func testMicroAppTypes() throws {
        for (steps, title, labels) in [
            ("  - swift: print(1)", "Swift", ["Swift"]),
            ("  - python: print(1)", "Python", ["Python"]),
            ("  - text: hello\n  - swift: print(1)", "Pipeline", ["Text", "Swift"])
        ] {
            let code = "format: ting.microapp/2\ndescription: Example\ninput: none\nsteps:\n" + steps
            let app = try MicroAppChecker.check(code, fileName: "example.yaml").get()
            let entry = MicroAppEntry(file: "example.yaml", app: app, issues: [])
            XCTAssertEqual(entry.typeTitle, title)
            XCTAssertEqual(entry.stepTypes, labels)
        }
        XCTAssertEqual(MicroAppEntry(file: "broken.yaml", app: nil, issues: []).typeTitle, "—")
    }

    func testHiddenMicroAppApprovalAndRevocation() throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let config = try temp.file("config.json")
        try Data("{}".utf8).write(to: config)
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config))
        let folder = model.microStore.folderURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = "widga-example-source"
        let file = folder.appendingPathComponent("source.yaml")
        let code = """
        format: ting.microapp/2
        id: \(id)
        description: Example
        hidden: true
        input: none
        steps:
          - command: echo test
        """
        try Data(code.utf8).write(to: file)
        model.reload()
        let entry = try XCTUnwrap(model.microApps.first)
        XCTAssertTrue(entry.isHidden)
        XCTAssertEqual(entry.typeTitle, "Shell")
        let grants = temp.url.appendingPathComponent("test-grants.json")
        let revision = model.widgaRevision
        model.setMicroAppApproval(entry, approved: true, at: grants)
        XCTAssertEqual(model.widgaRevision, revision)
        XCTAssertTrue(model.isMicroAppApproved(entry))
        model.setMicroAppApproval(entry, approved: false, at: grants)
        XCTAssertEqual(model.widgaRevision, revision)
        XCTAssertFalse(model.isMicroAppApproved(entry))
        try Data((code + "\n# edited").utf8).write(to: file)
        model.reload()
        model.setMicroAppApproval(entry, approved: true, at: grants)
        XCTAssertFalse(MicroAppApprovalStore(url: grants).isApproved(id: id, hash: entry.contentHash))
    }

    func testExpandedRetentionAndPrivacyFitMinimumWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")))
        for target in ["storage", "privacy"] {
            let hosting = ChromeWindow.hosting(SettingsRoot(page: .clipbawd, target: target).environment(model))
            let size = NSSize(width: 900, height: 600)
            let window = SettingsWindow.make(contentSize: size)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.setContent(hosting)
            window.setContentSize(ChromeMetrics.windowSize(forBody: size))
            hosting.setFrameSize(size)
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderBack(nil) // Render the actual Settings window without taking focus.
            try await Task.sleep(for: .milliseconds(200))
            hosting.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertEqual(hosting.bounds.width, size.width, accuracy: 0.5)
            if let path = ProcessInfo.processInfo.environment["TING_SETTINGS_PREVIEW_DIR"], let full = window.contentView?.superview {
                let bitmap = try XCTUnwrap(full.bitmapImageRepForCachingDisplay(in: full.bounds))
                full.cacheDisplay(in: full.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent("expanded-\(target).png"))
            }
        }
    }

    func testMenuGroupsSecondaryActionsAndKeepsPrimaryActions() {
        let model = AppModel(presentsWindows: false)
        let controller = StatusItemController(model: model, makesStatusItem: false, openSettings: {}, openWelcome: {})
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.items.first { $0.title == "Settings…" })
        XCTAssertNotNil(menu.items.first { $0.title == "Open launcha" })
        XCTAssertNotNil(menu.items.first { $0.title == "Open Chatta" })
        XCTAssertNotNil(menu.items.first { $0.title == "Pause Ting" })
        XCTAssertNil(menu.items.first { $0.title == "Open Config File" })
        XCTAssertEqual(menu.items.first { $0.title == "Tools" }?.submenu?.items.map(\.title),
                       ["Open Config File", "Configure Ting with Chatta", "Copy Agent Prompt", "Reload Config and Micro-apps"])
        XCTAssertNotNil(menu.items.first { $0.title == "Ting" }?.submenu?.items.first { $0.title == "About Ting" })
    }
}
