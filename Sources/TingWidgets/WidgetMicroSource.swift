import Foundation
import TingCore
import TingRuntime
import TingWidga

/// Validated immutable source for a Widga subscription.
struct WidgetMicroSource: Sendable {
    let source: WidgetDefinition.Source
    let app: MicroApp
    init(source: WidgetDefinition.Source, app: MicroApp) throws {
        try source.validate(app)
        self.source = source
        self.app = app
    }

    nonisolated func fetch() async throws -> Data {
        guard !source.isStream else { throw WidgetError("stream requires the resident") }
        try Task.checkCancellation()
        var runner = MicroAppRunner()
        runner.distinguishBuildTimeout = true
        runner.inheritSession = true
        // Supplying both avoids a login shell even on the first update.
        runner.path = { WidgetStreamProcess.path }
        runner.environment = ["HOME": NSHomeDirectory()]
        runner.keychain = { _ in throw WidgetError("Keychain unavailable in Widga") }
        runner.outputLimit = 1_048_576
        switch await runner.run(app, stdin: "") {
        case .success(let output):
            guard !output.stdoutCut else { throw WidgetError("micro-app result exceeds 1 MiB", category: .tooLarge) }
            return Data(output.stdout.utf8)
        case .cancelled: throw CancellationError()
        case .timeout: throw WidgetError("micro-app timed out", category: .timeout)
        case .toolNotFound(let name):
            // Explicit tools are rejected during validation. Only implicit
            // Python and developer tool dependencies can reach this point.
            throw WidgetError("missing tool \(name)", category: name == "python3" ? .missingPython : .missingCommandLineTools)
        case .stepFailed(let failure) where failure.category == .swiftBuild:
            throw WidgetError(failure.note, category: .swiftBuildFailed)
        case .failure(let code, _): throw WidgetError("micro-app exited with \(code)")
        case .stepFailed(let failure): throw WidgetError("\(failure.stepNote): \(failure.note)", category: .stepFailed)
        }
    }
}
