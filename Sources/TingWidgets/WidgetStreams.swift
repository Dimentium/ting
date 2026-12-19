import Foundation
import TingCore
import TingRuntime
import TingWidga

/// One worker per approved program, independent of placement and decoding.
@MainActor final class WidgetStreams {
    typealias Event = WidgetStreamProcess.Event
    typealias Receive = (String, Event) -> Void

    @MainActor private final class Worker {
        let hash: String
        var consumers: [String: WidgetDefinition.Source] = [:]
        let receive: Receive
        var latest: Event?
        var task: Task<Void, Never>?

        init(hash: String, receive: @escaping Receive) {
            self.hash = hash
            self.receive = receive
        }

        func send(_ event: Event) {
            latest = event
            for id in consumers.keys { receive(id, event) }
        }

        func start(_ app: MicroApp) {
            task = Task { [weak self] in
                var delay = 1
                while !Task.isCancelled {
                    let started = ContinuousClock.now
                    var executable: URL?
                    if case .swift(let code) = app.steps.first?.action {
                        do {
                            executable = try await SwiftProgram.compile(code, timeout: app.timeLimit, appID: app.id,
                                                                        inheritSession: true)
                        } catch {
                            guard !Task.isCancelled else { return }
                            let category: WidgetRuntimeState
                            if case SwiftProgram.Failure.missingTools = error { category = .missingCommandLineTools }
                            else { category = .swiftBuildFailed }
                            self?.task = nil
                            self?.send(.failure(WidgetError("Swift build failed", category: category)))
                            return
                        }
                    } else if case .python = app.steps.first?.action {
                        do { executable = try await WidgetStreamProcess.python() }
                        catch {
                            guard !Task.isCancelled else { return }
                            self?.task = nil
                            self?.send(.failure(error))
                            return
                        }
                    }
                    guard !Task.isCancelled else { return }
                    let child = WidgetStreamProcess(app, executable: executable)
                    var launchFailed = false
                    for await event in child.events {
                        if case .failure(let issue as WidgetError) = event {
                            launchFailed = issue.category == .launchFailed
                        }
                        guard !Task.isCancelled else { break }
                        self?.send(event)
                    }
                    if Task.isCancelled {
                        await child.stop()
                        return
                    }
                    if started.duration(to: .now) >= .seconds(60) { delay = 1 }
                    if !launchFailed {
                        self?.send(.failure(WidgetError("stream ended, retrying in \(delay)s", category: .streamEnded)))
                    }
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    delay = min(delay * 2, 30)
                }
            }
        }
    }

    // A removed source may still be cancelling swiftc when the resident receives EOF.
    private var stopping = Set<Task<Void, Never>>()
    private var workers: [String: Worker] = [:]
    private let receive: Receive

    init(receive: @escaping Receive) { self.receive = receive }

    // A worker without a task has reported a missing dependency or compiler failure. Forget it only
    // on explicit Reload. A changed approval hash already replaces the worker.
    func clearBuildFailures() {
        workers = workers.filter { $0.value.task != nil }
    }

    func reconcile(_ entries: [WidgetSession.Entry]) {
        let groups = Dictionary(grouping: entries.filter {
            $0.source.isStream && $0.live != nil
        }, by: { $0.source.micro })
        for (id, worker) in workers where groups[id]?.first?.approvalHash != worker.hash {
            if let task = worker.task {
                task.cancel()
                stopping.insert(task)
                Task { [weak self] in
                    await task.value
                    self?.stopping.remove(task)
                }
            }
            workers[id] = nil
        }
        for (id, entries) in groups {
            guard let first = entries.first, let app = first.live?.app else { continue }
            let worker = workers[id] ?? Worker(hash: first.approvalHash, receive: receive)
            let previous = worker.consumers
            worker.consumers = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.source) })
            // Existing blocks rebind their own data when only the view changes.
            if let latest = worker.latest {
                for entry in entries where previous[entry.id] != entry.source {
                    receive(entry.id, latest)
                }
            }
            if workers[id] == nil { worker.start(app) }
            workers[id] = worker
        }
    }

    @discardableResult
    func shutdown() -> [Task<Void, Never>] {
        let pending = workers.values.compactMap(\.task)
        pending.forEach { $0.cancel() }
        workers.removeAll()
        return pending + stopping
    }
}
