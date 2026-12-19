import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetLayoutTests {
    private let combined = """
    format: ting.widga.layer/1
    notch:
      tieBreakDirection: left
      gap: 8
    widgets:
      - id: status
        relativeTo: screen:top
        anchor: top
        level: statusBar
        offset: [0, 3]
        gap: 6
        content: [weather, clock, job]
      - id: card
        relativeTo: visibleFrame:bottom:right
        anchor: bottom:right
        content: [card]
        offset: [-20, -20]
        level: floating
    """

    @Test func launchaIsOptInAndRespectsDisabledParents() throws {
        let yaml = """
        format: ting.widga.layer/1
        widgets:
          - id: parent
            relativeTo: screen:top
            anchor: top
            content: [clock]
          - id: child
            relativeTo: widget:parent:bottom
            anchor: top
            launcha: true
            content: [clock]
        """
        let layout = try WidgetLayout.parse(yaml)
        #expect(layout.launchaIDs(disabled: []) == ["child"])
        #expect(layout.launchaIDs(disabled: ["parent"]).isEmpty)
        #expect(layout.launchaIDs(disabled: ["child"]).isEmpty)
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(yaml.replacingOccurrences(of: "true", with: "maybe"))
        }
    }

    @Test func nestingLimitIsIndependentOfFileOrder() throws {
        let header = "format: ting.widga.layer/1\nwidgets:\n"
        let rows = (0..<129).map { i in
            let target = i == 0 ? "screen:top" : "widget:w\(i - 1):top"
            return "  - id: w\(i)\n    relativeTo: \(target)\n    anchor: top\n    content: [clock]\n"
        }
        for order in [Array(rows.dropLast()), Array(rows.dropLast().reversed())] {
            #expect(try WidgetLayout.parse(header + order.joined()).outline.last?.depth == 127)
        }
        for order in [rows, Array(rows.reversed())] {
            #expect(throws: YAMLError.self) { try WidgetLayout.parse(header + order.joined()) }
        }
    }

    @Test func parsesWidgetsAndNotch() throws {
        let layout = try WidgetLayout.parse(combined, blockIDs: ["weather", "clock", "job", "card"])
        #expect(layout.widgets.count == 2)
        #expect(layout.ownersByBlock == ["weather": ["status"], "clock": ["status"], "job": ["status"], "card": ["card"]])
        let bar = try #require(layout.widgets.first)
        #expect(bar.id == "status")
        #expect(bar.position == .init(area: .screen, level: .statusBar, anchor: .topCenter, dx: 0, dy: 3))
        #expect(bar.content == ["weather", "clock", "job"])
        #expect(bar.gap == 6)
        #expect(layout.notch == .init(tieBreakDirection: .left, gap: 8))
        #expect(layout.widgets.last?.position == .init(area: .visibleFrame, level: .floating, anchor: .bottomRight, dx: -20, dy: -20))
    }

    @Test func rejectsInvalidLayer() {
        for (key, replacement) in [("id: card", "id: status"), ("clock, job", "clock, clock"),
                                    ("[card]", "[]"), ("[-20, -20]", "[1]"), ("gap: 6", "gap: -1"),
                                    ("gap: 8", "gap: -1"), ("tieBreakDirection: left", "tieBreakDirection: below"),
                                    ("tieBreakDirection: left", "bumpCenterTo: left"),
                                    ("gap: 6", "notch:\n      gap: 6"), ("anchor: top", "x: 3")] {
            #expect(throws: YAMLError.self) {
                try WidgetLayout.parse(combined.replacingOccurrences(of: key, with: replacement))
            }
        }
        #expect(throws: YAMLError.self) {
            try WidgetLayout.parse(combined, blockIDs: ["weather", "clock", "card"])
        }
    }
}
