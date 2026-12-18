import Testing
import TingCore
import TingWidga
import Foundation

@Suite struct WidgetLayoutEditorTests {
    @Test func movesOneWidgetAndPreservesCommentsAndOtherEntries() throws {
        let yaml = """
        format: ting.widga.layer/1
        widgets: # keep the section comment
          - id: status # keep this bar
            anchor: top:left
            relativeTo: screen:top:left
            offset: [2, 3] # preserve this note
            content: [clock]
          - id: other
            anchor: bottom:right
            relativeTo: screen:bottom:right
            content: [weather]
          - id: floating
            anchor: center
            relativeTo: visibleFrame:center
            content: [card]
        """

        let moved = try WidgetLayoutEditor.settingPosition(in: yaml, target: .init("status", .screen),
                                                            anchor: .topRight, dx: 21, dy: 8)
        #expect(moved.contains("- id: status # keep this bar"))
        #expect(moved.contains("widgets: # keep the section comment"))
        #expect(moved.contains("anchor: top:right"))
        #expect(moved.contains("offset: [21, 8] # preserve this note"))
        #expect(moved.contains("- id: other\n    anchor: bottom:right"))
        #expect(moved.contains("- id: floating\n    anchor: center"))
        #expect(try WidgetLayout.parse(moved).widgets.count == 3)
    }

    @Test func nearestAnchorRetainsAreaAndLevel() {
        let screen = CGRect(x: -1200, y: -200, width: 1200, height: 900)
        let visible = CGRect(x: -1200, y: -140, width: 1200, height: 810)
        let initial = WidgetDefinition.Placement(area: .screen, level: .statusBar,
                                                  anchor: .topLeft, dx: 0, dy: 0)
        let frame = CGRect(x: -1176, y: 642, width: 100, height: 40)
        let moved = WidgetLayoutEditor.nearestPlacement(to: frame, screen: screen, visible: visible,
                                                        basedOn: initial)
        #expect(moved == .init(area: .screen, level: .statusBar, anchor: .topLeft, dx: 24, dy: 18))
    }

    @Test func preservesCRLFAndHandlesCoordinatesBeforeID() throws {
        let yaml = "format: ting.widga.layer/1\r\nwidgets:\r\n    - anchor: top # first\r\n      id: clock\r\n      relativeTo: screen:top\r\n      content: [clock]\r\n"
        let moved = try WidgetLayoutEditor.settingPosition(in: yaml, target: .init("clock", .screen),
                                                            anchor: .bottomLeft, dx: 4, dy: 8)
        #expect(moved.contains("    - anchor: bottom:left # first\r\n      id: clock\r\n      offset: [4, 8]\r\n      relativeTo: screen:bottom:left\r\n"))
        #expect(throws: YAMLError.self) {
            try WidgetLayoutEditor.settingPosition(in: yaml, target: .init("clock", .screen), anchor: .center,
                                                    dx: .greatestFiniteMagnitude, dy: 0)
        }
    }

    @Test func mixedLineEndingsAndSymlinkSave() async throws {
        let yaml = layer + "\r\n"
        let moved = try WidgetLayoutEditor.settingPosition(in: yaml, target: .init("main", .screen),
                                                           anchor: .bottomLeft, dx: 4, dy: 8)
        #expect(try WidgetLayout.parse(moved).widgets.first?.position.dx == 4)
        let updated = try WidgetLayoutEditor.settingContent(in: yaml, widgetID: "spare", content: ["weather"])
        #expect(try WidgetLayout.parse(updated).widgets.first { $0.id == "spare" }?.content == ["weather"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("dotfile.yaml")
        let link = folder.appendingPathComponent("layout.yaml")
        try Data(yaml.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "dotfile.yaml")
        let saved = try await WidgetLayoutEditor.edit(yaml, at: link) { original in
            #expect(!Thread.isMainThread)
            return try WidgetLayoutEditor.settingContent(in: original, widgetID: "spare", content: ["weather"])
        }
        #expect(saved == updated)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "dotfile.yaml")
        #expect(try Data(contentsOf: target) == Data(updated.utf8))
        #expect(throws: YAMLError.self) { try WidgetLayoutEditor.save(moved, replacing: yaml, at: link) }
    }

    private var layer: String {
        """
        format: ting.widga.layer/1
        widgets:
          - id: main
            relativeTo: screen:top
            anchor: top
            content: [clock, weather] # main
          - id: spare
            relativeTo: screen:bottom
            anchor: bottom
            content: [clock]
          - id: detail
            relativeTo: widget:main:weather:bottom
            anchor: top
            content:
              - mail # inbox
              - calendar
          - id: sub
            relativeTo: widget:detail:bottom
            anchor: top
            content: [quota]
        """
    }

    @Test func switchesApplyToBranchesAndKeepSharedSources() throws {
        let layout = try WidgetLayout.parse(layer)
        #expect(layout.outline.map { $0.widget.id } == ["main", "detail", "sub", "spare"])
        #expect(layout.outline.map { $0.depth } == [0, 1, 2, 0])
        let onlySpare = WidgetLayout.Selection(layout.widgets, disabled: ["main"])
        #expect(onlySpare.widgets == ["spare"])
        #expect(onlySpare.blocks == ["clock"])
        let active = WidgetLayout.Selection(layout.widgets, disabled: ["detail"])
        #expect(active.widgets == ["main", "spare"])
        #expect(active.blocks == ["clock", "weather"])
        #expect(WidgetLayout.Selection(layout.widgets, disabled: ["main", "spare"]).blocks.isEmpty)
    }

    @Test func editContentPreservesOtherRowsAndValidatesAnchors() throws {
        let changed = try WidgetLayoutEditor.settingContent(in: layer, widgetID: "main", content: ["weather", "mail"])
        #expect(changed == layer.replacingOccurrences(of: "[clock, weather]", with: "[weather, mail]"))
        let multiline = try WidgetLayoutEditor.settingContent(in: changed, widgetID: "detail", content: ["quota", "mail"])
        #expect(multiline.contains("      - quota\n      - mail # inbox"))
        let commented = layer.replacingOccurrences(of: "- mail # inbox", with: "- mail # inbox\n      # gap")
        let reordered = try WidgetLayoutEditor.settingContent(in: commented, widgetID: "detail",
                                                              content: ["calendar", "mail", "quota"])
        #expect(reordered.contains("- calendar\n      # gap\n      - mail # inbox\n      - quota"))
        for ids in [[], ["clock"], ["weather", "weather"], ["weather", "bad, id"]] {
            #expect(throws: YAMLError.self) {
                try WidgetLayoutEditor.settingContent(in: layer, widgetID: "main", content: ids)
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(layer.utf8).write(to: url)
        try WidgetLayoutEditor.save(changed, replacing: layer, at: url)
        #expect(throws: YAMLError.self) {
            try WidgetLayoutEditor.save(multiline, replacing: layer, at: url)
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == changed)
    }
}
