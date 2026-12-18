import AppKit
import Testing
import TingWidga
@testable import ting_widgets

@Suite struct WidgetMeasurementTests {
    private let size = CGSize(width: 80, height: 22)

    private func block(_ font: String, width: String = "") throws -> WidgetDefinition {
        try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: sample
        description: Measurement fixture
        source:
          micro: sample
          decode: text
        view:
          text: "{value}"
          font: "\(font)"
          height: 22
          \(width)
        """)
    }

    @Test func equalLengthOnlyForUnconstrainedPrintableMonospace() throws {
        var measurement = WidgetMeasurement()
        func reuse(_ before: String, _ after: String, font: String = "Menlo", width: String = "") throws -> CGSize? {
            let widget = try block(font, width: width)
            return try measurement.knownSize(widget: widget, snapshot: WidgetSnapshot(widget: widget, data: Data(after.utf8)),
                                             previous: WidgetSnapshot(widget: widget, data: Data(before.utf8)), size: size)
        }
        #expect(try reuse("12:34:59", "12:35:00") == size)
        #expect(try reuse("CPU 9%", "CPU 10%") == nil)
        #expect(try reuse("a\nb", "abc") == nil)
        #expect(try reuse("a\tb", "abc") == nil)
        #expect(try reuse("😀", "abcd") == nil)
        #expect(try reuse("iii", "WWW", font: "Helvetica") == nil)
        #expect(try reuse("iii", "WWW", font: "MissingFont123") == nil)
        #expect(try reuse("iii", "WWW", width: "width: 100") == CGSize(width: 100, height: 22))
    }
}
