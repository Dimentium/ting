import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetTreeLayoutTests {
    private let yaml = """
    format: ting.widga.layer/1
    widgets:
      - id: details
        relativeTo: widget:left-bar:calendar:left:bottom
        anchor: top:left
        axis: vertical
        gap: 2
        content: [cpu, ram]
      - id: left-bar
        relativeTo: widget:middle:left
        anchor: center:right
        offset: [-5, 0]
        gap: 4
        content: [windows, calendar]
      - id: middle
        relativeTo: screen:top
        anchor: top
        offset: [0, 29] # keep
        level: statusBar
        content: [clock]
    """
    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 500)
    private func render(_ text: String, calendar: CGFloat = 40) throws -> WidgetTreeLayout {
        let layout = try WidgetLayout.parse(text)
        #expect(layout.widgets.map(\.root) == ["middle", "middle", "middle"])
        #expect(layout.widgets.last?.position.level == .statusBar)
        let sizes: [String: CGSize] = [
            "middle:clock": .init(width: 80, height: 22), "left-bar:windows": .init(width: 100, height: 22),
            "left-bar:calendar": .init(width: calendar, height: 22), "details:cpu": .init(width: 40, height: 15),
            "details:ram": .init(width: 40, height: 15)
        ]
        return WidgetTreeLayout(layout, sizes: sizes, screen: screen, visible: screen)
    }

    @Test func rejectsLegacyKeysAndFormats() {
        for invalid in [yaml.replacingOccurrences(of: "content:", with: "items:"),
                        yaml.replacingOccurrences(of: "widgets:", with: "placements:"),
                        yaml.replacingOccurrences(of: "ting.widga.layer/1", with: "ting.widget.layout/1")] {
            #expect(throws: YAMLError.self) { try WidgetLayout.parse(invalid) }
        }
    }

    @Test func forwardReferencesAndVisualOrder() throws {
        let result = try render(yaml)
        #expect(result.items["middle:clock"] == CGRect(x: 460, y: 449, width: 80, height: 22))
        #expect(result.items["left-bar:windows"]?.minX == 311)
        #expect(result.items["left-bar:calendar"]?.minX == 415)
        #expect(result.items["details:cpu"]?.minX == 415)
        #expect(result.items["details:ram"]?.minY == 417)
        let collapsed = try render(yaml, calendar: 0)
        #expect(collapsed.items["left-bar:windows"]?.maxX == 455)
        #expect(collapsed.items["left-bar:calendar"]?.height == 22)
        #expect(collapsed.items["details:cpu"]?.minX == 455)
        #expect(collapsed.items["details:cpu"]?.maxY == 449)
    }

    @Test func onlyRootIsClamped() throws {
        let result = try render(yaml.replacingOccurrences(of: "[0, 29]", with: "[-100500, 29]"))
        #expect(result.frames["middle"]?.minX == 0)
        #expect(result.frames["left-bar"]?.maxX == -5)
    }

    @Test func savingMovesOnlyRoot() throws {
        let updated = try WidgetLayoutEditor.settingPosition(in: yaml, target: .init("middle", .screen),
                                                            anchor: .bottomRight, dx: -10, dy: -20)
        #expect(updated.contains("relativeTo: screen:bottom:right"))
        #expect(updated.contains("offset: [-10, -20] # keep"))
        #expect(updated.components(separatedBy: "  - id: middle").first == yaml.components(separatedBy: "  - id: middle").first)
        #expect(try render(updated).frames["middle"]?.maxX == 990)
    }

    @Test func invalidReferencesAndCycles() {
        for target in ["widget:details:ram:left", "widget:left-bar:top", "placement:left:top", "item:unknown:left", "screen:left:right", "screen:topLefts"] {
            #expect(throws: YAMLError.self) {
                try WidgetLayout.parse(yaml.replacingOccurrences(of: "screen:top", with: target))
            }
        }
    }

    @Test func repeatedWidgetHasIndependentFramesAndQualifiedReferences() throws {
        let repeated = yaml + """

          - id: corner
            relativeTo: screen:bottom:right
            anchor: bottom:right
            content: [clock]
          - id: attached
            relativeTo: widget:corner:clock:top
            anchor: bottom
            content: [date]
        """
        let layout = try WidgetLayout.parse(repeated)
        let clock = CGSize(width: 80, height: 22)
        let result = WidgetTreeLayout(layout, sizes: [
            "middle:clock": clock, "corner:clock": clock, "attached:date": clock
        ], screen: screen, visible: screen)
        #expect(result.items["middle:clock"]?.midX == 500)
        #expect(result.items["corner:clock"]?.minX == 920)
        #expect(result.items["attached:date"]?.minY == 22)
        #expect(layout.widgets.last?.root == "corner")
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(repeated.replacingOccurrences(of: "widget:corner:clock:top", with: "item:clock:top"))
        }
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(repeated.replacingOccurrences(of: "[clock]", with: "[clock, clock]"))
        }
    }

    @Test(arguments: WidgaSettings.reservedNames.sorted())
    func reservedWidgaIDs(_ word: String) throws {
        let block = """
        format: ting.widga.block/1
        id: \(word)
        description: Test
        source:
          micro: sample
        view:
          text: Test
        """
        do {
            _ = try WidgetDefinition.parse(block)
            Issue.record("Accepted reserved ID")
        } catch let error as YAMLError {
            #expect(error.line == 2)
            #expect(error.message.contains(word) && error.message.contains("reserved"))
        }
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(yaml.replacingOccurrences(of: "id: details", with: "id: \(word)"))
        }
        #expect(throws: YAMLError.self) {
            try WidgetStyles.parse("format: ting.widget.styles/1\nstyles:\n  \(word):\n    opacity: 1")
        }
        guard word != "visibleFrame" else { return }
        let allowed = block.replacingOccurrences(of: "id: \(word)", with: "id: \(word)-clock")
        #expect(try WidgetDefinition.parse(allowed.replacingOccurrences(of: "micro: sample", with: "micro: \(word)")).source.micro == word)
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(yaml.replacingOccurrences(of: "[clock]", with: "[\(word)]"))
        }
    }

    @Test func visibilityDoesNotChangeSubscriptions() throws {
        let widgets = try WidgetLayout.parse(yaml + "\n  - id: copy\n    relativeTo: screen:bottom\n    anchor: bottom\n    content: [clock]").widgets
        let enabled = WidgetLayout.Selection(widgets, disabled: [])
        let hidden = WidgetLayout.Selection(widgets, disabled: [], hidden: ["left-bar"])
        #expect(hidden.visible == ["middle", "copy"])
        #expect(enabled.blocks == hidden.blocks)
        #expect(WidgetLayout.Selection(widgets, disabled: [], hidden: ["middle"]).visible == ["copy"])
        let all = WidgetLayout.Selection(widgets, disabled: [], hidden: ["widga", "left-bar"])
        #expect(all.visible.isEmpty && all.blocks == enabled.blocks)
        #expect(WidgetLayout.Selection(widgets, disabled: ["middle"], hidden: []).blocks == ["clock"])
    }

    @Test func widgetAddressResolvesByPointOrMember() throws {
        let text = yaml.replacingOccurrences(of: "widget:middle:left", with: "widget:middle:left:center")
        #expect(try render(text).items == render(yaml).items)
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(text.replacingOccurrences(of: "widget:left-bar:calendar", with: "widget:left-bar:clock"))
        }
    }
}
