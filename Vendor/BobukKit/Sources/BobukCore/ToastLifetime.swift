// When toasts appear, wait and expire: the pure rules behind BobukUI's `ToastController`.
// A toast waits until the user is back (the first pointer movement, click or key press after it
// appeared), then lives for its duration. Up to three stand at once, each with its own deadline.
// A toast without a duration (running work) stays until hidden or until the next toast replaces it.
import Foundation

/// What a toast tells the user. Warnings and errors stay longer and survive a full stack.
public enum ToastKind: String, CaseIterable, Codable, Sendable {
    /// Something worked ("Copied"). 3 s after the user is back.
    case confirmation
    /// Something worked only in part ("Copied, not pasted"). 6 s.
    case warning
    /// Something failed ("Could not open the event"). 6 s.
    case error

    /// Seconds the toast stays after the user's first input.
    public var defaultDuration: TimeInterval { self == .confirmation ? 3 : 6 }

    /// A full stack evicts only confirmations; warnings and errors are never pushed out.
    public var isEvictable: Bool { self == .confirmation }
}

/// One toast of a `ToastStack`. Times are seconds on one monotonic clock
/// (`ProcessInfo.systemUptime` in the app, a fake clock in tests).
public struct ToastEntry: Identifiable, Equatable, Sendable {
    public let id: Int
    public let message: String
    public let kind: ToastKind
    /// Seconds after the deadline starts; nil stays until hidden or replaced by the next toast.
    public let duration: TimeInterval?
    /// When the toast appeared. Only input after this moment starts its deadline.
    public let shownAt: TimeInterval
    /// When the toast goes away; nil while it waits for the user's input.
    public fileprivate(set) var deadline: TimeInterval?

    /// True while a timed toast waits for the user's input to start its deadline.
    public var isWaitingForInput: Bool { duration != nil && deadline == nil }
    /// True for a toast without a duration: it stays until hidden or replaced.
    public var isPersistent: Bool { duration == nil }
}

/// The toasts on screen, oldest first: the newest is the last entry and stands at the bottom.
public struct ToastStack: Equatable, Sendable {
    public static let defaultCapacity = 3

    /// What `push` did with an incoming toast.
    public enum Admission: Equatable, Sendable {
        /// Added at the bottom. `removed` lists the toasts it pushed out: persistent ones it
        /// replaced and, on a full stack, the oldest confirmation.
        case added(ToastEntry, removed: [ToastEntry])
        /// The stack was full of warnings and errors: the incoming toast was not shown.
        case dropped
    }

    public let capacity: Int
    public private(set) var entries: [ToastEntry] = []
    private var nextID = 1

    public init(capacity: Int = ToastStack.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var isEmpty: Bool { entries.isEmpty }
    /// True while some toast still waits for the user's input.
    public var isWaitingForInput: Bool { entries.contains { $0.isWaitingForInput } }
    /// The earliest started deadline, nil when none has started.
    public var nextDeadline: TimeInterval? { entries.compactMap(\.deadline).min() }

    /// Adds a toast of the kind's default duration at `now`.
    @discardableResult
    public mutating func push(_ message: String, kind: ToastKind = .confirmation, at now: TimeInterval) -> Admission {
        push(message, kind: kind, duration: kind.defaultDuration, at: now)
    }

    /// Adds a toast at `now`. `duration: nil` keeps it until hidden or replaced; a zero, negative
    /// or non-finite duration takes the kind's default. Every new toast replaces the persistent
    /// ones. On a full stack the oldest confirmation leaves; a stack of warnings and errors drops
    /// the incoming toast (and keeps everything, persistent toasts too).
    @discardableResult
    public mutating func push(_ message: String, kind: ToastKind = .confirmation,
                              duration: TimeInterval?, at now: TimeInterval) -> Admission {
        let persistent = entries.filter(\.isPersistent)
        var kept = entries.filter { !$0.isPersistent }
        var removed = persistent
        if kept.count >= capacity {
            guard let index = kept.firstIndex(where: { $0.kind.isEvictable }) else { return .dropped }
            removed.append(kept.remove(at: index))
        }
        let seconds = duration.map { $0.isFinite && $0 > 0 ? $0 : kind.defaultDuration }
        let entry = ToastEntry(id: nextID, message: message, kind: kind, duration: seconds, shownAt: now)
        nextID += 1
        kept.append(entry)
        entries = kept
        return .added(entry, removed: removed)
    }

    /// Removes one toast (it was clicked); returns it, nil when it is gone already.
    @discardableResult
    public mutating func remove(id: ToastEntry.ID) -> ToastEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: index)
    }

    /// The user's last input was at `lastInput`. Starts the deadline of every waiting toast shown
    /// before it, once: a started deadline never moves. Returns the ids whose deadlines started.
    @discardableResult
    public mutating func noteInput(at lastInput: TimeInterval) -> [ToastEntry.ID] {
        var started: [ToastEntry.ID] = []
        for index in entries.indices where entries[index].isWaitingForInput && lastInput > entries[index].shownAt {
            guard let duration = entries[index].duration else { continue }
            entries[index].deadline = lastInput + duration
            started.append(entries[index].id)
        }
        return started
    }

    /// Removes and returns the toasts whose deadline is at or before `now`.
    @discardableResult
    public mutating func expire(at now: TimeInterval) -> [ToastEntry] {
        let gone = entries.filter { ($0.deadline ?? .infinity) <= now }
        entries.removeAll { ($0.deadline ?? .infinity) <= now }
        return gone
    }

    /// Seconds from `now` until the stack must be looked at again: the next deadline, or
    /// `pollInterval` while a toast waits for input (whichever is sooner); nil when nothing is due.
    public func nextCheck(after now: TimeInterval, pollInterval: TimeInterval) -> TimeInterval? {
        var wait: TimeInterval?
        if let deadline = nextDeadline { wait = max(0, deadline - now) }
        if isWaitingForInput { wait = min(wait ?? pollInterval, pollInterval) }
        return wait
    }

    public mutating func removeAll() { entries.removeAll() }
}
