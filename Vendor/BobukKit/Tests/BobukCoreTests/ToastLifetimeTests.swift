import BobukCore
import Foundation
import Testing

struct ToastLifetimeTests {
    @Test func kindsHaveDefaultDurations() {
        #expect(ToastKind.confirmation.defaultDuration == 3)
        #expect(ToastKind.warning.defaultDuration == 6)
        #expect(ToastKind.error.defaultDuration == 6)
        #expect(ToastKind.confirmation.isEvictable)
        #expect(!ToastKind.warning.isEvictable)
        #expect(!ToastKind.error.isEvictable)
    }

    @Test func explicitDurationWinsAndInvalidOnesFallBack() throws {
        var stack = ToastStack()
        guard case .added(let a, _) = stack.push("a", duration: 1.5, at: 0),
              case .added(let b, _) = stack.push("b", kind: .error, duration: 0, at: 0),
              case .added(let c, _) = stack.push("c", kind: .warning, duration: .nan, at: 0),
              case .added(let d, _) = stack.push("d", kind: .warning, at: 0)
        else { Issue.record("not added"); return }
        #expect(a.duration == 1.5)
        #expect(b.duration == 6)
        #expect(c.duration == 6)
        #expect(d.duration == 6)
    }

    @Test func toastWaitsIndefinitelyUntilNewInput() {
        var stack = ToastStack()
        stack.push("Copied", at: 100)
        // Input from before the toast does not count, however long ago.
        #expect(stack.noteInput(at: 99.9).isEmpty)
        #expect(stack.noteInput(at: 100).isEmpty)
        #expect(stack.expire(at: 10_000).isEmpty)
        #expect(stack.isWaitingForInput)
        #expect(stack.nextDeadline == nil)
        #expect(stack.nextCheck(after: 10_000, pollInterval: 0.2) == 0.2)

        #expect(stack.noteInput(at: 10_000.5) == [1])
        #expect(stack.nextDeadline == 10_003.5)
        #expect(stack.expire(at: 10_003.4).isEmpty)
        #expect(stack.expire(at: 10_003.5).map(\.message) == ["Copied"])
        #expect(stack.isEmpty)
        #expect(stack.nextCheck(after: 10_003.5, pollInterval: 0.2) == nil)
    }

    @Test func deadlineStartsOnce() {
        var stack = ToastStack()
        stack.push("Saved", at: 0)
        stack.noteInput(at: 5)
        #expect(stack.entries[0].deadline == 8)
        // Later input never pushes the deadline back.
        #expect(stack.noteInput(at: 7).isEmpty)
        #expect(stack.entries[0].deadline == 8)
        #expect(stack.nextCheck(after: 6, pollInterval: 0.2) == 2)
    }

    @Test func entriesExpireIndependently() {
        var stack = ToastStack()
        stack.push("first", at: 0)                    // 3 s
        stack.push("second", kind: .error, at: 1)     // 6 s
        stack.noteInput(at: 2)                        // both start: 5 and 8
        stack.push("third", at: 3)                    // waits: shown after that input
        #expect(stack.entries.map(\.isWaitingForInput) == [false, false, true])
        // While one waits, the next check is the poll unless a deadline is sooner.
        #expect(stack.nextCheck(after: 3, pollInterval: 0.2) == 0.2)
        #expect(stack.nextCheck(after: 4.9, pollInterval: 0.2).map { abs($0 - 0.1) < 1e-9 } == true)
        stack.noteInput(at: 4)                        // third starts: 7
        #expect(stack.expire(at: 5).map(\.message) == ["first"])
        #expect(stack.expire(at: 7).map(\.message) == ["third"])
        #expect(stack.entries.map(\.message) == ["second"])
        #expect(stack.expire(at: 8).map(\.message) == ["second"])
    }

    @Test func newestStandsAtTheBottom() {
        var stack = ToastStack()
        stack.push("one", at: 0)
        stack.push("two", at: 1)
        stack.push("three", at: 2)
        #expect(stack.entries.map(\.message) == ["one", "two", "three"])
        #expect(stack.entries.map(\.id) == [1, 2, 3])
    }

    @Test func fullStackEvictsTheOldestConfirmation() {
        var stack = ToastStack()
        stack.push("error", kind: .error, at: 0)
        stack.push("old", at: 1)
        stack.push("newer", at: 2)
        let admission = stack.push("incoming", kind: .warning, at: 3)
        guard case .added(let entry, let removed) = admission else { Issue.record("dropped"); return }
        #expect(entry.message == "incoming")
        #expect(removed.map(\.message) == ["old"])
        #expect(stack.entries.map(\.message) == ["error", "newer", "incoming"])
    }

    @Test func fullStackOfWarningsAndErrorsDropsTheIncoming() {
        var stack = ToastStack()
        stack.push("w", kind: .warning, duration: 2, at: 0)
        stack.push("e1", kind: .error, at: 1)
        stack.push("e2", kind: .error, at: 2)
        #expect(stack.push("confirmation", at: 3) == .dropped)
        #expect(stack.push("another error", kind: .error, at: 4) == .dropped)
        #expect(stack.entries.map(\.message) == ["w", "e1", "e2"])
        // After one expires there is room again.
        stack.noteInput(at: 5)
        #expect(stack.expire(at: 7).map(\.message) == ["w"])
        #expect(stack.entries.map(\.message) == ["e1", "e2"])
        guard case .added(_, let removed) = stack.push("fits", at: 12) else { Issue.record("not added"); return }
        #expect(removed.isEmpty)
        #expect(stack.entries.count == 3)
    }

    @Test func capacityIsAtLeastOneAndRemoveAllClears() {
        var stack = ToastStack(capacity: 0)
        #expect(stack.capacity == 1)
        stack.push("a", at: 0)
        guard case .added(_, let removed) = stack.push("b", at: 1) else { Issue.record("dropped"); return }
        #expect(removed.map(\.message) == ["a"])
        stack.removeAll()
        #expect(stack.isEmpty)
        #expect(!stack.isWaitingForInput)
    }

    @Test func persistentToastStaysUntilReplacedAndNeverWaits() {
        var stack = ToastStack()
        stack.push("done", at: 0)
        stack.push("Running Backup", duration: nil, at: 1)
        #expect(stack.entries.map(\.isPersistent) == [false, true])
        #expect(stack.entries.map(\.isWaitingForInput) == [true, false])
        stack.noteInput(at: 2)
        #expect(stack.entries[1].deadline == nil)
        #expect(stack.expire(at: 1_000_000).map(\.message) == ["done"])
        #expect(!stack.isWaitingForInput)
        #expect(stack.nextCheck(after: 1_000_000, pollInterval: 0.2) == nil)
        // The next toast replaces it, whatever its kind or duration.
        guard case .added(let entry, let removed) = stack.push("Backup finished", at: 1_000_001)
        else { Issue.record("dropped"); return }
        #expect(removed.map(\.message) == ["Running Backup"])
        #expect(stack.entries == [entry])
    }

    @Test func replacingAPersistentToastFreesItsPlace() {
        var stack = ToastStack()
        stack.push("e1", kind: .error, at: 0)
        stack.push("e2", kind: .error, at: 1)
        stack.push("Running", duration: nil, at: 2)
        guard case .added(_, let removed) = stack.push("e3", kind: .error, at: 3) else { Issue.record("dropped"); return }
        #expect(removed.map(\.message) == ["Running"])
        #expect(stack.entries.map(\.message) == ["e1", "e2", "e3"])
        // Full of errors: the incoming is dropped.
        #expect(stack.push("Running again", duration: nil, at: 4) == .dropped)
    }

    @Test func removeTakesOneToastById() {
        var stack = ToastStack()
        stack.push("a", at: 0)
        stack.push("b", at: 0)
        #expect(stack.remove(id: 1)?.message == "a")
        #expect(stack.remove(id: 1) == nil)
        #expect(stack.entries.map(\.message) == ["b"])
    }
}
