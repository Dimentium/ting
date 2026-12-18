import Foundation
import Testing
import TingCore
import TingWidga

@Suite struct WidgetTemplateTests {
    private func sample(_ template: String, decode: String = "auto", tooltip: String? = nil) throws -> WidgetDefinition {
        try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: sample
        description: Template bindings
        source:
          micro: missing-on-purpose
          decode: \(decode)
        view:
          layout: vertical
          children:
            - text: "\(template)"
              tooltip: "\(tooltip ?? template)"
        """)
    }

    @Test func oneDocumentMultipleBindings() throws {
        let widget = try sample("{{{items.0.name}}} {ok} {empty} {number}")
        let json = #"{"items":[{"name":"{number}"}],"ok":false,"empty":null,"number":2.5}"#
        let child = try WidgetSnapshot(widget: widget, data: Data(json.utf8)).children[0]
        #expect(child.text == "{{number}} false  2.5")
        #expect(child.tooltip == child.text)
    }

    @Test func textRetainsLineBreaksAndBraces() throws {
        let text = "{\"value\":\"other\"}\n"
        let snapshot = try WidgetSnapshot(widget: sample("{value}", decode: "text"), data: Data(text.utf8))
        #expect(snapshot.children[0].text == text)
        let plain = try WidgetSnapshot(widget: sample("{value}"), data: Data("A\nB".utf8))
        #expect(plain.children[0].text == "A\nB")
    }

    @Test func malformedTemplateAndBadData() throws {
        for template in ["{a..b}", "{", "}", "{}"] {
            #expect(throws: YAMLError.self) { try sample(template) }
        }
        let widget = try sample("{city}", decode: "json", tooltip: "Weather")
        #expect(throws: WidgetError.self) { try WidgetSnapshot(widget: widget, data: Data("bad".utf8)) }
        do {
            _ = try WidgetSnapshot(widget: widget, data: Data("{}".utf8))
            Issue.record("Expected a missing field error")
        } catch {
            #expect(String(describing: error).contains("view.children[0].text"))
        }
    }
}
