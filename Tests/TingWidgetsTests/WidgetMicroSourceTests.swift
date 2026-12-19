import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetMicroSourceTests {
    private func program(_ step: String, libraries: MicroAppLibraries = .init()) throws -> MicroApp {
        let yaml = """
        format: ting.microapp/2
        id: sample
        description: Test program
        input: none
        steps:
          - \(step)
        """
        return try MicroAppChecker.check(yaml, fileName: "sample.yaml", libraries: libraries).get()
    }

    private let source = WidgetDefinition.Source(micro: "sample", interval: 3, decode: .json)

    @Test func finiteSourceUsesOptionalDefaultsAndRejectsRequiredParameters() async throws {
        let yaml = """
        format: ting.microapp/2
        id: sample
        description: Test program
        input: none
        params:
          - name: city
            type: text
            required: true
        steps:
          - text: "${params.city}"
        """
        let required = try MicroAppChecker.check(yaml, fileName: "sample.yaml").get()
        #expect(throws: WidgetError.self) { try source.validate(required) }
        let optional = yaml.replacingOccurrences(of: "required: true", with: "required: false\n    default: Prague")
        let app = try MicroAppChecker.check(optional, fileName: "sample.yaml").get()
        let live = try WidgetMicroSource(source: source, app: app)
        let bytes = try await live.fetch()
        #expect(String(decoding: bytes, as: UTF8.self) == "Prague")
    }

    @Test func onlyBuildFailuresPauseSwiftSources() async throws {
        for (code, expected) in [("let x =", WidgetRuntimeState.swiftBuildFailed), ("import Darwin; exit(1)", .stepFailed)] {
            let app = try program("swift: '\(code)'")
            let live = try WidgetMicroSource(source: source, app: app)
            do {
                _ = try await live.fetch()
                Issue.record("Expected failure for \(code)")
            } catch let error as WidgetError {
                #expect(error.category == expected)
            }
        }
    }

    @Test func compilerTimeoutPausesTheWholePipeline() async throws {
        var app = try program("text: first\n  - swift: print(42)")
        app.steps[1].timeLimit = 0 // Exhaust the compiler budget before consulting the cache.
        let live = try WidgetMicroSource(source: source, app: app)
        do {
            _ = try await live.fetch()
            Issue.record("Expected a compiler timeout")
        } catch let error as WidgetError {
            #expect(error.category == .swiftBuildFailed)
        }
    }

    @Test func nativePipeline() async throws {
        let app = try program("text: '{\"current\":{\"city\":\"Prague\"}}'\n  - json: current")
        let live = try WidgetMicroSource(source: source, app: app)
        let bytes = try await live.fetch()
        #expect(try JSONDecoder().decode([String: String].self, from: bytes) == ["city": "Prague"])
    }

    @Test func finiteProgramsReturnOneResultThroughTheRegularPipeline() async throws {
        for step in ["command: 'printf 42'", "python: print(42)", "swift: print(42)"] {
            let app = try program(step)
            let live = try WidgetMicroSource(source: source, app: app)
            let data = try await live.fetch()
            #expect(String(decoding: data, as: UTF8.self) == "42")
        }
        let once = WidgetDefinition.Source(micro: "sample", interval: nil, decode: .text)
        let pipeline = try program("text: '{\"status\":\"ok\"}'\n  - command: /bin/cat\n  - json: status")
        let data = try await WidgetMicroSource(source: once, app: pipeline).fetch()
        #expect(String(decoding: data, as: UTF8.self) == "ok")
    }

    @Test func finiteProgramsRespectTimeoutsAndRejectExtraTools() async throws {
        var app = try program("command: exec /bin/sleep 15")
        app.timeLimit = 1
        let live = try WidgetMicroSource(source: source, app: app)
        do {
            _ = try await live.fetch()
            Issue.record("Expected timeout")
        } catch let error as WidgetError {
            #expect(error.category == .timeout)
        }
        app.tools = ["other"]
        #expect(throws: WidgetError.self) { try source.validate(app) }
    }

    @Test func rejectsUnrequestedEffectsBeforeRunning() throws {
        let control = try program("widga:\n      widget: widga\n      action: hide")
        #expect(throws: WidgetError.self) { try source.validate(control) }
        for step in ["open: https://example.com", "notify: hello",
                     "text: ${keychain.test}", "text: ${HOME}"] {
            let app = try program(step)
            #expect(throws: WidgetError.self) { try WidgetMicroSource(source: source, app: app) }
        }
        let get = try program("url: https://example.com")
        _ = try WidgetMicroSource(source: source, app: get)
        let post = try program("url: https://example.com\n    method: POST")
        #expect(throws: WidgetError.self) { try WidgetMicroSource(source: source, app: post) }
        var wrong = get
        wrong.id = "different"
        #expect(throws: WidgetError.self) { try WidgetMicroSource(source: source, app: wrong) }
    }

    @Test func rejectsEffectsInsideLibrary() throws {
        let library = MicroAppLibrarySource(name: "helper", file: "libs/helper.yaml", text: """
        format: ting.microlib/1
        description: Nested test
        input: none
        steps:
          - open: https://example.com
        """)
        let app = try program("call: helper", libraries: MicroAppLibraries([library]))
        #expect(throws: WidgetError.self) { try WidgetMicroSource(source: source, app: app) }
    }
}
