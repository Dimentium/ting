import Darwin
import Foundation
import Testing
import TingWidga
@testable import ting_widgets

@Suite struct WidgetCatalogTests {
    @Test func rejectsPipesBeforeReadingLayoutOrStyles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in ["styles.yaml", "layout.yaml"] {
            try #require(mkfifo(folder.appendingPathComponent(file).path, 0o600) == 0)
        }
        let catalog = WidgetCatalog.load(folder: folder)
        #expect(catalog.layoutIssue?.message.contains("regular") == true)
        #expect(catalog.stylesIssue?.message.contains("regular") == true)
    }

    @Test func keepsValidWidgetsWhenAnotherFileIsBroken() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        format: ting.widga.block/1
        id: weather
        description: Weather
        source:
          micro: forecast
          decode: json
        view:
          text: "{temperature}"
        """.write(to: folder.appendingPathComponent("weather.yaml"), atomically: true, encoding: .utf8)
        try "format: ting.widga.block/9\n".write(to: folder.appendingPathComponent("broken.yaml"), atomically: true, encoding: .utf8)
        try "format: ting.widget.styles/1\nstyles:\n  default:\n    radius: 5\n".write(to: folder.appendingPathComponent("styles.yaml"), atomically: true, encoding: .utf8)
        try """
        format: ting.widga.layer/1
        widgets:
          - id: status
            relativeTo: screen:top
            anchor: top
            content: [weather]
        """.write(to: folder.appendingPathComponent("layout.yaml"), atomically: true, encoding: .utf8)

        let catalog = WidgetCatalog.load(folder: folder, microIDs: ["forecast"])
        #expect(catalog.entries.count == 2)
        #expect(catalog.validDefinitions.map(\.id) == ["weather"])
        #expect(catalog.entries.first(where: { $0.file == "weather.yaml" })?.isPlaced == true)
        #expect(catalog.entries.first(where: { $0.file == "broken.yaml" })?.issue?.line == 1)
        #expect(catalog.layoutIssue == nil)
        #expect(catalog.issues.count == 1)
        let layout = folder.appendingPathComponent("layout.yaml")
        func referencing(_ id: String) throws -> WidgetCatalog {
            try """
            format: ting.widga.layer/1
            widgets:
              - id: status
                relativeTo: screen:top
                anchor: top
                content: [weather, \(id)]
            """.write(to: layout, atomically: true, encoding: .utf8)
            return WidgetCatalog.load(folder: folder, microIDs: ["forecast"])
        }
        let partial = try referencing("broken")
        #expect(partial.layoutIssue?.message.contains("broken") == true)
        #expect(partial.entries.first(where: { $0.id == "weather" })?.isPlaced == true)
        try "id: renamed\nformat: broken\n".write(to: folder.appendingPathComponent("broken.yaml"), atomically: true, encoding: .utf8)
        #expect(try referencing("renamed").layout != nil)
        let dangling = try referencing("broken")
        #expect(dangling.layout == nil && dangling.layoutYAML == nil)
        #expect(dangling.layoutIssue?.line != nil)
        #expect(!dangling.entries.contains(where: { $0.isPlaced }))
    }

    @Test func listsValidWidgetsWithoutLayoutAsUnplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        format: ting.widga.block/1
        id: clock
        description: Clock
        source:
          system: clock
        view:
          text: "{time}"
        """.write(to: folder.appendingPathComponent("clock.yaml"), atomically: true, encoding: .utf8)

        let catalog = WidgetCatalog.load(folder: folder) { _ in
            Issue.record("A system clock should not load the micro-app catalog")
            return false
        }
        #expect(catalog.entries.count == 1)
        #expect(catalog.entries[0].isValid)
        #expect(!catalog.entries[0].isPlaced)
        #expect(catalog.layout == nil)
        #expect(catalog.issues.isEmpty)
    }

    @Test func catalogRejectsPlacementInsideWidgetFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        format: ting.widga.block/1
        id: clock
        description: Clock
        source:
          system: clock
        placement:
          anchor: topCenter
        view:
          text: "{time}"
        """.write(to: folder.appendingPathComponent("clock.yaml"), atomically: true, encoding: .utf8)

        let catalog = WidgetCatalog.load(folder: folder)
        #expect(catalog.entries[0].issue?.message == "widget.placement: placement belongs in layout.yaml")
    }
}
