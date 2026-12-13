import Foundation
import Testing
@testable import TingCore

@Suite("My Schedule hotkey")
struct ScheduleHotkeyTests {
    @Test func decodesEncodesAndDefaultsToNone() throws {
        let empty = try ConfigCodec.decode(Data("{}".utf8))
        #expect(empty.schedule.hotkey == nil)
        #expect(!String(decoding: try JSONEncoder().encode(empty.schedule), as: UTF8.self).contains("hotkey"))

        let custom = try ConfigCodec.decode(Data(#"{"schedule": {"hotkey": "ctrl+option+s"}}"#.utf8))
        #expect(custom.schedule.hotkey == Hotkey(string: "ctrl+option+s"))
        #expect(try ConfigCodec.decode(ConfigCodec.encode(custom)) == custom)
    }

    @Test func conflictsWithAnotherLauncherAndReservesItsKey() throws {
        var config = Config()
        config.leader = Hotkey(string: "f13")
        config.schedule.hotkey = Hotkey(string: "f13")
        #expect(ConfigValidator.validate(config).contains { $0.kind == .scheduleHotkeyConflict })

        let key = try #require(Hotkey(string: "ctrl+option+s"))
        config.schedule.hotkey = key
        #expect(HotkeyAssignments(config).launchers[.schedule] == key)
        #expect(AppShortcutRules.reservedProblem(for: key, in: config) == .schedule)
        #expect(WindowShortcutRules.problem(for: key, command: .leftHalf, in: config) == .schedule)
    }
}
