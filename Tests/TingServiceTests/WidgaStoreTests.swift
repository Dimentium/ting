import XCTest
import TingCore
@testable import Ting

@MainActor
final class WidgaStoreTests: XCTestCase {
    private func temporaryConfig() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-widga-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("config.json")
    }

    func testFolderFollowsConfigAndEnvironmentOverride() throws {
        let config = try temporaryConfig()
        XCTAssertEqual(WidgaStore.folderURL(configURL: config, environment: [:]).path,
                       config.deletingLastPathComponent().appendingPathComponent("widgets").path)
        XCTAssertEqual(WidgaStore.folderURL(configURL: config, environment: ["TING_CONFIG": config.path]).path,
                       config.path + ".widgets")
    }

    func testUnreadableMicroFolderExplainsBrokenReferences() async throws {
        let config = try temporaryConfig()
        let apps = MicroAppStore(configURL: config, environment: [:])
        let store = WidgaStore(configURL: config, environment: [:])
        defer { store.stopWatching() }
        try Data().write(to: config.deletingLastPathComponent().appendingPathComponent("micro"))
        let catalog = apps.load()
        let message = try XCTUnwrap(catalog.folderIssue?.message)
        XCTAssertTrue(message.contains("micro-app folder"))
        try FileManager.default.createDirectory(at: store.folderURL, withIntermediateDirectories: true)
        try """
        format: ting.widga.block/1
        id: weather
        description: Weather
        source:
          micro: forecast
        view:
          text: "{value}"
        """.write(to: store.folderURL.appendingPathComponent("weather.yaml"), atomically: true, encoding: .utf8)
        store.watch(microIDs: [], microFolderIssue: message) { _ in }
        await store.pendingReload?.value
        XCTAssertEqual(store.catalog?.entries.first?.issue?.message, message)
        XCTAssertEqual(store.refreshNeeded(from: catalog, to: MicroAppCatalog()), .catalog)
    }

    func testStoppedWatchCannotPublishAnInFlightCatalog() async throws {
        let store = WidgaStore(configURL: try temporaryConfig(), environment: [:])
        store.watch(microIDs: []) { _ in XCTFail("Cancelled load delivered a catalog") }
        let pending = try XCTUnwrap(store.pendingReload)
        store.stopWatching()
        await pending.value
        XCTAssertNil(store.catalog)
    }

    func testLinkedBlockFollowsEditsAndAtomicReplacement() async throws {
        let config = try temporaryConfig()
        let store = WidgaStore(configURL: config, environment: [:])
        defer { store.stopWatching() }
        let folder = store.folderURL
        let target = config.deletingLastPathComponent().appendingPathComponent("source.yaml")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("clock.yaml"), withDestinationURL: target)
        try "format: ting.widga.layer/1\nwidgets:\n  - id: status\n    relativeTo: screen:top\n    anchor: top\n    content: [clock]\n"
            .write(to: folder.appendingPathComponent("layout.yaml"), atomically: true, encoding: .utf8)
        func save(_ name: String, atomic: Bool) throws {
            try "format: ting.widga.block/1\nid: clock\ndescription: \(name)\nsource:\n  system: clock\nview:\n  text: \"{time}\"\n"
                .write(to: target, atomically: atomic, encoding: .utf8)
        }
        try save("First", atomic: true)
        let edited = expectation(description: "edit target in place")
        let replaced = expectation(description: "replace target")
        store.watch(microIDs: []) { catalog in
            if catalog.entries.first?.definition?.description == "Second" { edited.fulfill() }
            if catalog.entries.first?.definition?.description == "Third" { replaced.fulfill() }
        }
        await store.pendingReload?.value
        XCTAssertEqual(store.catalog?.entries.first?.isPlaced, true)
        try save("Second", atomic: false)
        await fulfillment(of: [edited], timeout: 3)
        try save("Third", atomic: true)
        await fulfillment(of: [replaced], timeout: 3)
    }

    func testMicroChangesOnlyReloadAffectedConsumers() async throws {
        let store = WidgaStore(configURL: try temporaryConfig(), environment: [:])
        defer { store.stopWatching() }
        try FileManager.default.createDirectory(at: store.folderURL, withIntermediateDirectories: true)
        try """
        format: ting.widga.block/1
        id: weather
        description: Weather
        source:
          micro: forecast
        view:
          text: "{value}"
        """.write(to: store.folderURL.appendingPathComponent("weather.yaml"), atomically: true, encoding: .utf8)
        try """
        format: ting.widga.layer/1
        widgets:
          - id: status
            relativeTo: screen:top
            anchor: top
            content: [weather]
        """.write(to: store.folderURL.appendingPathComponent("layout.yaml"), atomically: true, encoding: .utf8)
        func apps(_ forecast: String, _ other: String) -> MicroAppCatalog {
            MicroAppCatalog.load([("forecast", forecast), ("other", other)].map { id, text in
                ("\(id).yaml", "format: ting.microapp/2\nid: \(id)\ndescription: Test\ninput: none\nsteps:\n  - text: \(text)")
            })
        }
        let original = apps("sun", "alpha")
        store.watch(microIDs: ["forecast", "other"]) { _ in }
        await store.pendingReload?.value
        XCTAssertEqual(store.refreshNeeded(from: original, to: apps("sun", "beta")), .none)
        XCTAssertEqual(store.refreshNeeded(from: original, to: apps("rain", "alpha")), .resident)
        XCTAssertEqual(store.refreshNeeded(from: original, to: MicroAppCatalog()), .catalog)
    }

    func testFolderCreationAndWidgetChangesReloadTheCatalog() async throws {
        let config = try temporaryConfig()
        let store = WidgaStore(configURL: config, environment: [:])
        defer { store.stopWatching() }

        let loaded = expectation(description: "load widget after creating the folder")
        let replaced = expectation(description: "observe a replacement folder")
        let edited = expectation(description: "observe in-place edits inside the replacement")
        store.watch(microIDs: []) { catalog in
            switch catalog.entries.first?.id {
            case "clock": loaded.fulfill()
            case "replacement": replaced.fulfill()
            case "edited": edited.fulfill()
            default: break
            }
        }
        await store.pendingReload?.value

        try FileManager.default.createDirectory(at: store.folderURL, withIntermediateDirectories: true)
        let clock = """
        format: ting.widga.block/1
        id: clock
        description: Local time
        source:
          system: clock
        view:
          text: "{time}"
        """
        try Data(clock.utf8).write(to: store.folderURL.appendingPathComponent("clock.yaml"))
        await fulfillment(of: [loaded], timeout: 5)
        XCTAssertEqual(store.catalog?.entries.compactMap(\.id), ["clock"])
        XCTAssertNil(store.catalog?.entries.first?.issue)

        let file = store.folderURL.appendingPathComponent("clock.yaml")
        try FileManager.default.moveItem(at: store.folderURL, to: config.appendingPathExtension("previous"))
        try FileManager.default.createDirectory(at: store.folderURL, withIntermediateDirectories: false)
        try Data(clock.replacingOccurrences(of: "id: clock", with: "id: replacement").utf8).write(to: file)
        await fulfillment(of: [replaced], timeout: 5)
        try Data(clock.replacingOccurrences(of: "id: clock", with: "id: edited").utf8).write(to: file)
        await fulfillment(of: [edited], timeout: 5)
    }
}
