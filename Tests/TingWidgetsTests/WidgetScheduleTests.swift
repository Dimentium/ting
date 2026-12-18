import Foundation
import Testing
import TingWidga
@testable import ting_widgets

@Suite struct WidgetScheduleTests {
    private func source(_ name: String, _ interval: Double?) -> WidgetDefinition.Source {
        .init(micro: name, interval: interval, decode: .auto)
    }

    @Test func retryJoinsAnActiveRequestAndLeavesOtherDeadlinesAlone() {
        let start = ContinuousClock.now
        var plan = WidgetDeadlines(sources: [source("a", nil), source("a", 60), source("b", 20)], now: start)
        let first = plan.ready(at: start)
        #expect(first.start == ["a", "b"])
        _ = plan.finish("a", at: start, success: false)
        _ = plan.finish("b", at: start, success: true)
        let now = start + .seconds(1)
        plan.retry(0, now: now)
        let retry = plan.ready(at: now)
        #expect(retry.start == ["a"])
        plan.retry(0, now: now)
        let duplicate = plan.ready(at: now)
        #expect(duplicate.start.isEmpty)
        let recipients = plan.finish("a", at: now, success: true)
        #expect(recipients == [0])
        let waiting = plan.ready(at: now)
        #expect(waiting.wake == start + .seconds(20))
    }

    @Test func sharedProgramAndIndependentIntervals() {
        let start = ContinuousClock.now
        var plan = WidgetDeadlines(sources: [source("a", 1), source("a", 2), source("a", nil)], now: start)
        let first = plan.ready(at: start)
        #expect(first.start == ["a"])
        #expect(first.wake == nil)
        let initial = plan.finish("a", at: start, success: true)
        #expect(initial == [0, 1, 2])
        let waiting = plan.ready(at: start)
        #expect(waiting.wake == start + .seconds(1))
        let second = plan.ready(at: start + .seconds(1))
        #expect(second.start == ["a"])
        let fastOnly = plan.finish("a", at: start + .seconds(1), success: true)
        #expect(fastOnly == [0])
        let third = plan.ready(at: start + .seconds(2))
        #expect(third.start == ["a"])
        let both = plan.finish("a", at: start + .seconds(2), success: true)
        #expect(both == [0, 1])
    }

    @Test func slowSourceDoesNotOverlapOrBlockAnother() {
        let now = ContinuousClock.now
        var plan = WidgetDeadlines(sources: [source("a", 1), source("b", 1), source("c", 1)], now: now, limit: 2)
        let initial = plan.ready(at: now)
        #expect(initial.start == ["a", "b"])
        let full = plan.ready(at: now + .seconds(5))
        #expect(full.start.isEmpty && full.wake == nil)
        _ = plan.finish("b", at: now + .seconds(5), success: true)
        let waiting = plan.ready(at: now + .seconds(5))
        #expect(waiting.start == ["c"])
        _ = plan.finish("c", at: now + .seconds(5), success: true)
        let next = plan.ready(at: now + .seconds(6))
        #expect(next.start == ["b"])
    }

    @Test func busyMicroAppsDoNotDelayBuiltins() {
        let now = ContinuousClock.now
        let clock = WidgetDefinition.Source(micro: "", system: "clock", interval: 1, decode: .auto)
        let badges = WidgetDefinition.Source(micro: "", system: "badges", interval: 5, decode: .auto)
        var plan = WidgetDeadlines(sources: [source("a", nil), source("b", nil), clock, badges, clock],
                                   now: now, limit: 1)
        let initial = plan.ready(at: now)
        #expect(initial.start == ["a", "system:badges", "system:clock"])
        #expect(plan.finish("system:clock", at: now, success: true) == [2, 4])
        #expect(plan.ready(at: now).wake == now + .seconds(1))
        #expect(plan.ready(at: now + .seconds(1)).start == ["system:clock"])
        _ = plan.finish("a", at: now + .seconds(1), success: true)
        #expect(plan.ready(at: now + .seconds(1)).start == ["b"])
    }

    @Test func reconcilePreservesOneShotsDeadlinesAndInFlightWork() {
        let now = ContinuousClock.now
        let once = source("once", nil), slow = source("slow", 10), tick = source("tick", 2)
        var plan = WidgetDeadlines(sources: [once, slow, tick], now: now)
        _ = plan.ready(at: now)
        _ = plan.finish("once", at: now, success: true)
        _ = plan.finish("tick", at: now, success: true)
        let ids = ["c", "a", "new"]
        let cancelled = plan.reconcile(previous: ["a", "b", "c"], ids: ids,
            sources: [tick, once, slow], changed: [], now: now)
        #expect(cancelled.isEmpty)
        #expect(plan.ready(at: now).wake == now + .seconds(2))
        #expect(plan.finish("slow", at: now, success: true) == [2])
        _ = plan.reconcile(previous: ids, ids: ids, sources: [tick, once, slow], changed: ["once"], now: now)
        #expect(plan.ready(at: now).start == ["once"])
        #expect(plan.reconcile(previous: ids, ids: ["c"], sources: [tick], changed: [], now: now) == ["once"])
    }

    @Test func buildFailureWaitsForReloadWithoutRepeatingCompletedOneShots() {
        let start = ContinuousClock.now
        let sources = [source("a", 1), source("a", 60), source("a", nil)]
        var plan = WidgetDeadlines(sources: sources, now: start)
        _ = plan.ready(at: start)
        _ = plan.finish("a", at: start, success: true)
        let failure = start + .seconds(1)
        #expect(plan.ready(at: failure).start == ["a"])
        #expect(plan.finish("a", at: failure, success: false, pause: true) == [0, 1])
        let later = start + .seconds(60)
        #expect(plan.ready(at: later).start.isEmpty)
        plan.clearBuildFailures(at: later)
        #expect(plan.ready(at: later).start == ["a"])
        #expect(plan.finish("a", at: later, success: true) == [0, 1])
        #expect(plan.ready(at: later).wake == later + .seconds(1))
    }

    @Test func newSubscriptionRecoversPausedPeers() {
        let now = ContinuousClock.now
        let slow = source("a", 60)
        var plan = WidgetDeadlines(sources: [slow], now: now)
        _ = plan.ready(at: now)
        _ = plan.finish("a", at: now, success: false, pause: true)
        _ = plan.reconcile(previous: ["slow"], ids: ["slow", "new"], sources: [slow, source("a", nil)],
                           changed: [], now: now)
        #expect(plan.ready(at: now).start == ["a"])
        #expect(plan.finish("a", at: now, success: true) == [0, 1])
        plan.clearBuildFailures(at: now)
        #expect(plan.ready(at: now).wake == now + .seconds(60))
    }

    @Test func delayAndRecovery() {
        var time = ContinuousClock.now
        var plan = WidgetDeadlines(sources: [source("a", 3)], now: time)
        for (ok, delay) in [(true, 3), (false, 6), (false, 12), (false, 24), (false, 24), (true, 3)] {
            let due = plan.ready(at: time)
            #expect(due.start == ["a"])
            _ = plan.finish("a", at: time, success: ok)
            let next = plan.ready(at: time)
            time += .seconds(delay)
            #expect(next.wake == time)
        }
    }

    @MainActor @Test func oneShotFanoutAndCancellation() async throws {
        let (events, stream) = AsyncStream<Int>.makeStream()
        var received = [Int]()
        let schedule = WidgetSchedule(sources: [source("fast", nil), source("fast", nil), source("slow", 1)]) { id in
            if id == "slow" {
                stream.yield(-1)
                do { try await Task.sleep(for: .seconds(3)) }
                catch { stream.yield(-2); throw error }
            }
            return .single(Data(id.utf8))
        } receive: { index, result in
            received.append(index)
            stream.yield(index)
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            stream.finish()
        }
        defer { timeout.cancel(); schedule.stop() }
        schedule.start()
        var seen = Set<Int>()
        for await event in events {
            seen.insert(event)
            if seen == [-1, 0, 1] { schedule.stop() }
            if event == -2 { break }
        }
        #expect(seen == [-2, -1, 0, 1])
        #expect(received == [0, 1])
    }
}
