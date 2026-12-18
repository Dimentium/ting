import Foundation
import TingWidga

/// The scheduler permits one live batch. Match replies to the exact request
/// so a reload cannot deliver results for an obsolete set of subscriptions.
@MainActor final class WidgetBadgeClient {
    private let writer: DispatchQueue
    private var pending: (id: UUID, continuation: CheckedContinuation<[String: Data], Error>)?
    private var timeout: Task<Void, Never>?

    init(writer: DispatchQueue) { self.writer = writer }

    func read() async throws -> [String: Data] {
        let id = UUID()
        var line = try JSONEncoder().encode(WidgetBadgeRequest(id))
        line.append(10)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if let previous = pending { finish(previous.id, .failure(CancellationError())) }
                pending = (id, continuation)
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.finish(id, .failure(WidgetError("Dock request timed out", category: .dockUnavailable)))
                }
                writer.async { [line] in try? FileHandle.standardOutput.write(contentsOf: line) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError())) }
        }
    }

    func receive(_ response: WidgetBadgeResponse) {
        if let failure = response.failure {
            finish(response.badgeRequest, .failure(WidgetError(failure.failureDetail ?? "Dock error", category: failure)))
        } else {
            finish(response.badgeRequest, .success(response.values))
        }
    }

    private func finish(_ id: UUID, _ result: Result<[String: Data], Error>) {
        guard let request = pending, request.id == id else { return }
        pending = nil
        timeout?.cancel()
        timeout = nil
        request.continuation.resume(with: result)
    }
}
