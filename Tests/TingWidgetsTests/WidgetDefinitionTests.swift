import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetDefinitionTests {
    private let basic = """
    format: ting.widga.block/1
    id: example
    description: Test widget
    source:
      micro: sample
    view:
      text: "{value}"
    """

    @Test func panelDimensionsRespectRendererLimit() throws {
        for field in ["width", "height", "minWidth", "maxWidth", "minHeight", "maxHeight"] {
            let yaml = basic + "\nsize:\n  \(field): "
            _ = try WidgetDefinition.parse(yaml + "8192")
            #expect(throws: YAMLError.self) { try WidgetDefinition.parse(yaml + "8193") }
        }
    }

    private func example(_ id: String) throws -> WidgetDefinition {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/widgets/examples/\(id).yaml")
        return try WidgetDefinition.parse(String(contentsOf: url, encoding: .utf8), microIDs: ["weather-sample"])
    }

    @Test func agentGuideClockWorksInAnEmptyProfile() throws {
        let guide = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/widgets/WIDGETS.md")
        let examples = try String(contentsOf: guide, encoding: .utf8)
            .components(separatedBy: "```yaml\n").dropFirst().prefix(2)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("new profile " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, example) in zip(["clock.yaml", "layout.yaml"], examples) {
            let yaml = try #require(example.components(separatedBy: "```").first)
            try Data(yaml.utf8).write(to: folder.appendingPathComponent(name))
        }
        let catalog = WidgetCatalog.load(folder: folder, microIDs: [])
        #expect(catalog.issues.isEmpty)
        #expect(catalog.entries.count == 1)
        let entry = try #require(catalog.entries.first)
        #expect(entry.isPlaced)
        let session = try WidgetSession(folder: folder, micro: folder.appendingPathComponent("missing"), maxTimeout: 30)
        let clock = try #require(session.entries.first)
        #expect(clock.source.isClock && clock.live == nil)
        let snapshot = try WidgetSnapshot(widget: clock.widget, data: Data(#"{"time":"14:23:05"}"#.utf8))
        #expect(snapshot.text == "14:23:05")
    }

    @Test func failureReportsContainOnlyKnownCategories() throws {
        let widget = try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: sample
        description: Test
        source:
          micro: sample
          decode: json
        view:
          text: "{private-field}"
        """)
        for (input, expected) in [("secret", WidgetRuntimeState.invalidJSON), ("{}", .bindingFailed)] {
            do {
                _ = try WidgetSnapshot(widget: widget, data: Data(input.utf8))
                Issue.record("Expected a binding or decoding failure")
            } catch let error as WidgetError {
                #expect(error.category == expected)
                let wire = try JSONEncoder().encode(error.category)
                #expect(String(decoding: wire, as: UTF8.self) == "\"\(expected.rawValue)\"")
            }
        }
    }

    @Test func barExampleSharesLoadAndAppliesIndependentThresholds() throws {
        let bar = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/widgets/examples/bar")
        let session = try WidgetSession(folder: bar.appendingPathComponent("widgets"),
                                        micro: bar.appendingPathComponent("micro"), maxTimeout: 300)
        #expect(session.entries.count == 4)
        let streams = session.entries.filter { $0.source.isStream }
        #expect(streams.map(\.id) == ["cpu", "ram"])
        #expect(Set(streams.map(\.approvalHash)).count == 1)
        let snapshots = try streams.map {
            try WidgetSnapshot(widget: $0.widget, data: Data(#"{"cpu":85,"ram":90}"#.utf8))
        }
        #expect(snapshots.map(\.text) == ["CPU 85%", "RAM 90%"])
        #expect(snapshots.map(\.style.foreground) == ["#FFABC0", "#FFDA88"])
    }

    @Test func documentedExamples() throws {
        let card = try example("weather-card")
        let small = try example("weather-compact")
        #expect(card.source == small.source)
        #expect(card.source.interval == 900)
        #expect(card.source.decode == .json)
        #expect(card.width.points == 240 && card.height.points == nil)
        #expect(small.width.points == nil && small.height.points == 22)
        guard case .group(.vertical, let children) = card.view.content else {
            Issue.record("Expected a vertical card")
            return
        }
        #expect(children.count == 4)
        #expect(children[1].style.fontWeight == .bold)
        let temperature = try WidgetTemplate("{temperature}°")
        #expect(children[1].content == .text(temperature))
    }

    @Test func multilineText() throws {
        let yaml = basic.replacingOccurrences(of: "\"{value}\"", with: "|-\n    First\n    Second")
        let widget = try WidgetDefinition.parse(yaml)
        let lines = try WidgetTemplate("First\nSecond")
        #expect(widget.view.content == .text(lines))
        #expect(widget.source.decode == .auto)
        #expect(widget.source.interval == nil)
    }

    @Test func sourceAndIDDiagnostics() {
        #expect(throws: YAMLError(line: 5, message: "widget.source.micro: unknown micro-app sample")) {
            try WidgetDefinition.parse(basic, microIDs: [])
        }
        #expect(throws: YAMLError(line: 2, message: "widget.id: duplicate id example")) {
            try WidgetDefinition.parse(basic, existingIDs: ["example"])
        }
    }

    @Test func nativeClockNeedsNoMicroAppAndDefaultsToOneSecond() throws {
        let yaml = basic
            .replacingOccurrences(of: "micro: sample", with: "system: clock")
            .replacingOccurrences(of: "{value}", with: "{time}")
        let widget = try WidgetDefinition.parse(yaml, microIDs: [])
        #expect(widget.source.isClock)
        #expect(widget.source.schedulerID == "system:clock")
        #expect(widget.source.interval == 1)
        #expect(throws: YAMLError.self) {
            try WidgetDefinition.parse(yaml.replacingOccurrences(of: "system: clock", with: "system: weather"))
        }
        #expect(throws: YAMLError.self) {
            try WidgetDefinition.parse(yaml.replacingOccurrences(of: "system: clock", with: "system: clock\n  micro: sample"))
        }
    }

    @Test func nestedDiagnostic() {
        let yaml = basic.replacingOccurrences(of: "text: \"{value}\"", with: """
        layout: vertical
          children:
            - text: Hello
              colour: blue
        """)
        #expect(throws: YAMLError(line: 10, message: "widget.view.children[0].colour: unknown key")) {
            try WidgetDefinition.parse(yaml)
        }
    }

    @Test func invalidFields() {
        for extra in [
            "size:\n  width: 0", "size:\n  height: nan", "size:\n  minWidth: 50\n  maxWidth: 20",
            "size:\n  height: 40\n  minHeight: 50",
            "  children: [one]", "  icon: rain", "  opacity: 1.1", "  background: red",
            "  text: duplicate", "steps: [one]"
        ] {
            #expect(throws: YAMLError.self) { try WidgetDefinition.parse(basic + "\n" + extra) }
        }
        for interval in ["0s", "5", "-1m", "1day"] {
            let yaml = basic.replacingOccurrences(of: "micro: sample", with: "micro: sample\n  interval: \(interval)")
            #expect(throws: YAMLError.self) { try WidgetDefinition.parse(yaml) }
        }
        #expect(throws: YAMLError.self) {
            try WidgetDefinition.parse(basic.replacingOccurrences(of: "ting.widga.block/1", with: "ting.widget/1"))
        }
        #expect(throws: YAMLError.self) {
            try WidgetDefinition.parse(basic.replacingOccurrences(of: "widga.block/1", with: "microapp/2"))
        }
    }
}
