import ApplicationServices
import Foundation
import Testing
import TingCore
import TingWidga
@testable import Ting

@Suite struct DockBadgeTests {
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

    @Test func numericAndSymbolicBadgesCanDisappearAndReturn() throws {
        let widget = try WidgetDefinition.parse(yaml)
        for (label, count) in [("1,234", 1234), ("", 0), ("!", 0), ("99+", 99), ("1\u{202F}200", 1200)] {
            let item = DockBadge(bundleID: "com.apple.mail", name: "Mail", label: label)
            #expect(item.count == count)
            let snapshot = try WidgetSnapshot(widget: widget, data: JSONEncoder().encode(item))
            #expect(snapshot.style.hidden == label.isEmpty)
            #expect(snapshot.text == (label.isEmpty ? nil : label))
        }
    }

    @Test func incompleteReadOnlyFailsAffectedApps() throws {
        var scan = DockBadges.Scan(apps: [
            "mail": .init(path: "/Mail", name: "Mail"),
            "chat": .init(path: "/Chat", name: "Chat"),
            "absent": .init(path: "/Absent", name: "Absent"),
            "other": .init(path: "/Other", name: "Other")
        ])
        var failure = AXError.cannotComplete
        var empty = AXError.noValue
        scan.record(path: "/Mail", title: nil, label: try #require(AXValueCreate(.axError, &failure)))
        scan.record(path: "/Chat", title: nil, label: "3")
        scan.record(path: "/Other", title: nil, label: try #require(AXValueCreate(.axError, &empty)))
        let badges = scan.results()
        #expect(badges["mail"] == nil)
        #expect(badges["chat"]?.count == 3)
        #expect(badges["absent"]?.hasBadge == false)
        #expect(badges["other"]?.hasBadge == false)
        scan.record(path: nil, title: nil, label: "1")
        #expect(scan.results()["absent"] == nil)
        #expect(scan.results()["chat"]?.count == 3)
    }

    @Test func prefersPathAndRejectsAmbiguousTitles() {
        let apps: [String: DockBadges.App] = [
            "a": .init(path: "/first", name: "Mail"),
            "b": .init(path: "/second", name: "Mail"),
            "c": .init(path: "/third", name: "Chat")
        ]
        #expect(DockBadges.match(path: "/second", title: "Chat", apps: apps) == "b")
        #expect(DockBadges.match(path: nil, title: "Mail", apps: apps) == nil)
        #expect(DockBadges.match(path: nil, title: "Chat", apps: apps) == "c")
        #expect(DockBadges.match(path: "/other", title: "Chat", apps: apps) == nil)
    }
}
