import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetBadgeTests {
    private let yaml = """
    format: ting.widga.block/1
    id: mail
    description: Local badge
    source:
      system: badges
      bundleID: com.apple.mail
    view:
      text: "{label}"
      rules:
        - when:
            hasBadge: false
          style: hidden
    """

    @Test func validatesProviderAndParameters() throws {
        let widget = try WidgetDefinition.parse(yaml, microIDs: [])
        #expect(widget.source.isBadges)
        #expect(widget.source.schedulerID == "system:badges")
        #expect(widget.source.interval == 5)
        for invalid in ["", "  bundleID: ../bad", "  bundleID: a..b",
                        "  bundleID: com.apple.mail\n  decode: text", "  mode: stream"] {
            #expect(throws: YAMLError.self) {
                try WidgetDefinition.parse(yaml.replacingOccurrences(of: "  bundleID: com.apple.mail", with: invalid))
            }
        }
        #expect(throws: YAMLError.self) {
            try WidgetDefinition.parse(yaml.replacingOccurrences(of: "system: badges", with: "system: clock"))
        }
    }

    @Test func fiveApplicationsShareOneBatch() throws {
        let sources = try (1...5).map { number in
            try WidgetDefinition.parse(yaml.replacingOccurrences(of: "com.apple.mail", with: "org.test.app\(number)")).source
        }
        let now = ContinuousClock.now
        var deadlines = WidgetDeadlines(sources: sources, now: now)
        let plan = deadlines.ready(at: now)
        #expect(plan.start == ["system:badges"])
        let due = deadlines.finish("system:badges", at: now, success: true)
        #expect(due == [0, 1, 2, 3, 4])
        let next = deadlines.ready(at: now)
        #expect(next.wake == now + .seconds(5))
    }
}
