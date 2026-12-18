import Foundation
import Testing
import TingWidga
@testable import ting_widgets

@Suite struct WidgetNotchTests {
    private let screen = CGRect(x: 0, y: 0, width: 400, height: 100)
    private let notch = CGRect(x: 160, y: 75, width: 80, height: 25)
    private let yaml = """
    format: ting.widga.layer/1
    widgets:
      - id: status
        relativeTo: screen:top
        anchor: top
        content: [clock]
      - id: side
        relativeTo: widget:status:clock:right
        anchor: left
        content: [cpu]
      - id: tail
        relativeTo: widget:side:right
        anchor: left
        content: [ram]
    """
    private let sizes: [String: CGSize] = [
        "status:clock": .init(width: 40, height: 20),
        "side:cpu": .init(width: 30, height: 20),
        "tail:ram": .init(width: 20, height: 20)
    ]

    @Test func defaultAndCustomTieBreakApplyBeforeDependencies() throws {
        let layer = try WidgetLayout.parse(yaml)
        let normal = WidgetTreeLayout(layer, sizes: sizes, screen: screen, visible: screen)
        #expect(normal.frames["status"]?.minX == 180)
        let right = WidgetTreeLayout(layer, sizes: sizes, screen: screen, visible: screen, cutout: notch)
        #expect(right.frames["status"]?.minX == 248)
        #expect(right.frames["side"]?.minX == 288)
        let custom = try WidgetLayout.parse(yaml + "\nnotch:\n  gap: 5\n  tieBreakDirection: left")
        let left = WidgetTreeLayout(custom, sizes: sizes, screen: screen, visible: screen, cutout: notch)
        #expect(left.frames["status"]?.minX == 115)
        // The closer exit would overlap the clock.
        #expect(left.frames["side"]?.minX == 245)
        #expect(left.frames["tail"]?.minX == 275)
        #expect(left.hidden.isEmpty)
        // The ideal centered origin is 179.5. Pixel rounding must not pick the side.
        var odd = sizes
        odd["status:clock"]?.width = 41
        let centered = WidgetTreeLayout(custom, sizes: odd, screen: screen, visible: screen, cutout: notch)
        #expect(centered.frames["status"]?.maxX == 155)
        #expect(centered.frames["side"]?.minX == 245)
    }

    @Test func dragChoosesNearestSideAndClearsBelowCutout() throws {
        let layer = try WidgetLayout.parse(yaml)
        for (x, y, expected) in [(-1.0, 0.0, 112.0), (1, 0, 248), (0, 25, 180), (-100, 0, 80)] {
            let tree = WidgetTreeLayout(layer, sizes: sizes, screen: screen, visible: screen, cutout: notch,
                                        moved: ["status": .init(area: .screen, level: .floating, anchor: .topCenter, dx: x, dy: y)])
            #expect(tree.frames["status"]?.minX == CGFloat(expected))
            #expect(tree.frames["status"]?.maxY == CGFloat(100 - y))
        }
    }

    @Test func referenceToOneBlockAvoidsTheEntireParent() throws {
        let layout = try WidgetLayout.parse("""
        format: ting.widga.layer/1
        widgets:
          - id: status
            relativeTo: screen:top:left
            anchor: top:left
            offset: [72, 0]
            content: [clock, date]
          - id: side
            relativeTo: widget:status:clock:right
            anchor: left
            offset: [40, 0]
            content: [cpu]
        """)
        var row = sizes
        row["status:date"] = row["status:clock"]
        let tree = WidgetTreeLayout(layout, sizes: row, screen: screen, visible: screen, cutout: notch)
        #expect(tree.items["status:clock"]?.maxX == 112)
        #expect(tree.items["status:date"]?.maxX == 152)
        #expect(tree.frames["side"]?.minX == 248)
    }

    @Test func insufficientSpaceHidesOnlyAffectedSubtree() throws {
        let layout = try WidgetLayout.parse(yaml + "\nnotch:\n  tieBreakDirection: left")
        var wide = sizes
        wide["side:cpu"]?.width = 160
        let child = WidgetTreeLayout(layout, sizes: wide, screen: screen, visible: screen, cutout: notch)
        #expect(child.hidden == ["side", "tail"])
        #expect(child.frames["status"]?.maxX == 152)
        wide["status:clock"]?.width = 160
        let root = WidgetTreeLayout(layout, sizes: wide, screen: screen, visible: screen, cutout: notch)
        #expect(root.hidden == ["status", "side", "tail"])
        #expect(root.items.isEmpty)
        let revealed = WidgetTreeLayout(layout, sizes: wide, screen: screen, visible: screen,
                                        cutout: notch, revealHidden: true)
        #expect(revealed.hidden == root.hidden)
        #expect(revealed.frames["status"]?.maxY == notch.minY)
        #expect(revealed.items.count == 3)
    }
}
