import Foundation
import Testing
import TingCore
import TingWidga

@Suite struct WidgetStyleTests {
    private let styles = """
    format: ting.widget.styles/1
    styles:
      default:
        height: 24
        padding: [2, 4]
        background: "#111111"
      cell:
        width: 18
        foreground: "#AAAAAA"
      active:
        border: "#33CCDD"
        foreground: "#FFFFFF"
    """
    private let yaml = """
    format: ting.widga.block/1
    id: workspace
    description: Workspaces
    source:
      micro: sample
    view:
      layout: horizontal
      gap: 5
      children:
        - text: "1"
          style: cell
          foreground: "#EEEEEE"
          rules:
            - when:
                active: [1, 3]
                focused: true
              style: active
            - when:
                active: 3
              foreground: "#FFAA00"
        - text: "{missing}"
          rules:
            - when:
                active: [1, 2, 3]
              style: hidden
    """

    @Test func precedenceMembershipAndHiddenBinding() throws {
        let widget = try WidgetDefinition.parse(yaml, styles: .parse(styles))
        for (active, color) in [(1, "#FFFFFF"), (2, "#EEEEEE"), (3, "#FFAA00")] {
            let input = Data("{\"active\":\(active),\"focused\":true}".utf8)
            let snapshot = try WidgetSnapshot(widget: widget, data: input)
            #expect(snapshot.style.height == 24)
            #expect(snapshot.style.verticalPadding == 2 && snapshot.style.horizontalPadding == 4)
            #expect(snapshot.children[0].style.background == nil)
            #expect(snapshot.children[0].style.foreground == color)
            #expect(snapshot.children[1].style.hidden)
        }
        let missing = try WidgetSnapshot(widget: widget, data: Data("{\"active\":1}".utf8))
        #expect(missing.children[0].style.border == nil)
        let string = try WidgetSnapshot(widget: widget, data: Data("{\"active\":\"1\",\"focused\":true,\"missing\":\"ok\"}".utf8))
        #expect(string.children[0].style.border == nil)
        #expect(!string.children[1].style.hidden)
        #expect(throws: WidgetError.self) { try WidgetSnapshot(widget: widget, data: Data("{}".utf8)) }
    }

    @Test func numericThresholdsPreserveTypesAndBoundaries() throws {
        let yaml = """
        format: ting.widga.block/1
        id: load
        description: CPU
        source:
          micro: sample
        view:
          text: CPU
          rules:
            - when:
                cpu:
                  lt: 50
              style: hidden
            - when:
                cpu:
                  gte: 50
              style: warning
        """
        let widget = try WidgetDefinition.parse(yaml)
        func style(_ value: String) throws -> WidgetStyle {
            try WidgetSnapshot(widget: widget, data: Data("{\"cpu\":\(value)}".utf8)).style
        }
        #expect(try style("49.9").hidden)
        #expect(try style("50").foreground == "#F9E2AF")
        for value in ["true", "null", "\"70\""] {
            let actual = try style(value)
            #expect(!actual.hidden && actual.foreground == nil)
        }
        for invalid in ["gte: \"50\"", "gte: true", "bogus: 50", "gte: 50\n          lt: 80"] {
            #expect(throws: YAMLError.self) {
                try WidgetDefinition.parse(yaml.replacingOccurrences(of: "gte: 50", with: invalid))
            }
        }
    }

    @Test func invalidStylesAndRules() throws {
        #expect(throws: YAMLError.self) {
            try WidgetStyles.parse(styles + String(repeating: " ", count: MicroAppChecker.maxFileSize))
        }
        for extra in ["bad:\n    fontSize: 8193", "bad:\n    radius: 8193", "hidden:\n    opacity: 0", "bad:\n    style: accent", "bad:\n    padding: [2]"] {
            #expect(throws: YAMLError.self) { try WidgetStyles.parse(styles + "\n  " + extra) }
        }
        for replacement in ["unknown", "bad name"] {
            #expect(throws: YAMLError.self) {
                try WidgetDefinition.parse(yaml.replacingOccurrences(of: "style: cell", with: "style: " + replacement),
                                           styles: .parse(styles))
            }
        }
        #expect(throws: YAMLError.self) {
            try WidgetDefinition.parse(yaml.replacingOccurrences(of: "[1, 3]", with: "[]"), styles: .parse(styles))
        }
    }

    @Test func catalogSurfacesStylesErrors() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("styles.yaml")
        try yaml.write(to: folder.appendingPathComponent("workspace.yaml"), atomically: true, encoding: .utf8)
        try "format: broken".write(to: file, atomically: true, encoding: .utf8)
        #expect(WidgetCatalog.load(folder: folder).stylesIssue != nil)
        try styles.write(to: file, atomically: true, encoding: .utf8)
        let catalog = WidgetCatalog.load(folder: folder)
        #expect(catalog.issues.isEmpty)
        #expect(catalog.validDefinitions.first?.view.style.height == 24)
    }
}
