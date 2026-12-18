import Foundation
import TingWidga

/// One deadline per block. Only one request per program can be in flight.
/// Subscribers that become due during a request also receive its result.
struct WidgetDeadlines {
    typealias Instant = ContinuousClock.Instant
    private struct Subscriber {
        let source: WidgetDefinition.Source
        var due: Instant?
        var paused = false
    }
    private var subscribers: [Subscriber]
    private var active = Set<String>()
    private var backoff: [String: Double] = [:]
    private let limit: Int

    init(sources: [WidgetDefinition.Source], now: Instant, limit: Int = 3) {
        subscribers = sources.map { Subscriber(source: $0, due: now) }
        self.limit = limit
    }

    /// Keep deadlines (including completed one-shots) by block ID across reorder and reload.
    mutating func reconcile(previous: [String], ids: [String], sources: [WidgetDefinition.Source],
                            changed: Set<String>, now: Instant) -> Set<String> {
        let old = Dictionary(uniqueKeysWithValues: zip(previous, subscribers))
        subscribers = zip(ids, sources).map { id, source in
            if let prior = old[id], prior.source == source, !changed.contains(source.schedulerID) {
                return prior
            }
            return Subscriber(source: source, due: now)
        }
        let retained = Set(sources.map(\.schedulerID)).subtracting(changed)
        let removed = active.subtracting(retained)
        active.formIntersection(retained)
        backoff = backoff.filter { retained.contains($0.key) }
        return removed
    }

    /// An in-flight request will pick this subscriber up on completion.
    mutating func retry(_ index: Int, now: Instant) {
        guard subscribers.indices.contains(index) else { return }
        subscribers[index].due = now
    }

    mutating func ready(at now: Instant) -> (start: [String], wake: Instant?) {
        var next: [String: Instant] = [:]
        for item in subscribers where !active.contains(item.source.schedulerID) {
            guard let due = item.due else { continue }
            let id = item.source.schedulerID
            next[id] = min(next[id] ?? due, due)
        }
        let sorted = next.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        var start = [String]()
        // Only micro-apps occupy process slots. Clock and Dock each have
        // one shared in-flight request even when all process slots are busy.
        var slots = limit - active.lazy.filter { !$0.hasPrefix("system:") }.count
        for (id, due) in sorted {
            let needsSlot = !id.hasPrefix("system:")
            if needsSlot && slots == 0 { continue }
            if due > now { return (start, due) }
            if needsSlot { slots -= 1 }
            active.insert(id)
            start.append(id)
        }
        return (start, nil)
    }

    mutating func clearBuildFailures(at now: Instant) {
        for i in subscribers.indices where subscribers[i].paused {
            subscribers[i].paused = false
            subscribers[i].due = now
        }
    }

    mutating func finish(_ id: String, at now: Instant, success: Bool, pause: Bool = false) -> [Int] {
        guard active.remove(id) != nil else { return [] }
        let multiplier = success ? 1 : min(8, (backoff[id] ?? 1) * 2)
        backoff[id] = multiplier
        var indices = [Int]()
        for i in subscribers.indices where subscribers[i].source.schedulerID == id {
            // A build failure affects every pending subscription to this program.
            // A fresh subscription can also recover paused peers without rerunning
            // completed one-shots, which have neither a deadline nor a pause.
            if !subscribers[i].paused {
                guard let due = subscribers[i].due, pause || due <= now else { continue }
            }
            indices.append(i)
            subscribers[i].paused = pause
            subscribers[i].due = pause ? nil : subscribers[i].source.interval.map {
                now.advanced(by: .seconds($0 * multiplier))
            }
        }
        return indices
    }
}

@MainActor final class WidgetSchedule {
    enum Output: Sendable {
        case single(Data)
        case badges([String: Data])
    }
    typealias Fetch = @Sendable (String) async throws -> Output
    private var fetch: Fetch
    private var receive: (Int, Result<Output, Error>) -> Void
    private var deadlines: WidgetDeadlines
    private var wakeup: Task<Void, Never>?
    private var tasks: [String: Task<Void, Never>] = [:]

    init(sources: [WidgetDefinition.Source], fetch: @escaping Fetch,
         receive: @escaping (Int, Result<Output, Error>) -> Void) {
        deadlines = WidgetDeadlines(sources: sources, now: .now)
        self.fetch = fetch
        self.receive = receive
    }

    func reconcile(previous: [String], ids: [String], sources: [WidgetDefinition.Source],
                   changed: Set<String>, fetch: @escaping Fetch,
                   receive: @escaping (Int, Result<Output, Error>) -> Void) {
        self.fetch = fetch
        self.receive = receive
        for id in deadlines.reconcile(previous: previous, ids: ids, sources: sources, changed: changed, now: .now) {
            guard let task = tasks[id] else { continue }
            task.cancel()
            Task { [weak self] in
                await task.value
                if self?.tasks[id] == task { self?.tasks[id] = nil }
            }
        }
        start()
    }

    func clearBuildFailures() {
        deadlines.clearBuildFailures(at: .now)
    }

    func retry(_ index: Int) {
        deadlines.retry(index, now: .now)
        start()
    }

    func start() {
        wakeup?.cancel()
        let plan = deadlines.ready(at: .now)
        for id in plan.start {
            // Cancellation of a child process can take a grace period. A
            // replacement must wait for the old process group to finish.
            let previous = tasks[id]
            tasks[id] = Task { [weak self, fetch] in
                await previous?.value
                guard !Task.isCancelled else { return }
                let result: Result<Output, Error>
                do { result = .success(try await fetch(id)) }
                catch { result = .failure(error) }
                guard let self, !Task.isCancelled else { return }
                self.tasks[id] = nil
                let indices: [Int]
                switch result {
                case .success:
                    indices = self.deadlines.finish(id, at: .now, success: true)
                case .failure(let error):
                    let state = (error as? WidgetError)?.category
                    let pause = state == .missingCommandLineTools || state == .swiftBuildFailed || state == .missingPython
                    indices = self.deadlines.finish(id, at: .now, success: false, pause: pause)
                }
                for i in indices { self.receive(i, result) }
                self.start()
            }
        }
        if let next = plan.wake {
            wakeup = Task { [weak self] in
                do { try await Task.sleep(until: next, clock: .continuous) }
                catch { return }
                self?.start()
            }
        }
    }

    @discardableResult
    func stop() -> [Task<Void, Never>] {
        wakeup?.cancel()
        let pending = Array(tasks.values)
        pending.forEach { $0.cancel() }
        tasks.removeAll()
        return pending
    }
}
