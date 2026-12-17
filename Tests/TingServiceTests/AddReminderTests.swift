import Foundation
import TingCore
@testable import TingRuntime
import XCTest

final class AddReminderTests: XCTestCase {
    private func fixture() throws -> (MicroApp, MicroAppRunner, URL) {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/micro-apps/gallery/add-reminder.yaml")
        let yaml = try String(contentsOf: source, encoding: .utf8)
        let app = try MicroAppChecker.check(yaml, fileName: source.lastPathComponent).get()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("osascript")
        try """
            #!/bin/sh
            [ "$#" -eq 2 ] && [ "$1" = - ] || exit 99
            printf '%s' "$2" > "$REMINDER_TEST_DIR/title"
            /bin/cat > "$REMINDER_TEST_DIR/script"
            if [ "$REMINDER_TEST_DENY" = 1 ]; then
                printf '%s\\n' 'Automation denied' >&2
                exit 1
            fi
            """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        var runner = MicroAppRunner()
        runner.path = { dir.path }
        runner.environment = ["REMINDER_TEST_DIR": dir.path]
        return (app, runner, dir)
    }

    func testAddReminderPassesTitleAsDataOnlyAfterReview() async throws {
        let (app, base, dir) = try fixture()
        let form = MicroAppForm.start(app, remembered: MicroAppRememberedValues())
        XCTAssertEqual(form.values, ["title": ""])
        XCTAssertEqual(form.firstMissingRequired, 0)
        XCTAssertFalse(app.remember)

        let title = #"-e café "plan" $(whoami); \ ✨"#
        let recordedTitle = dir.appendingPathComponent("title")
        var runner = base
        runner.interact = { request in
            guard case .preview(let text, .text) = request else {
                XCTFail("Expected review")
                throw CancellationError()
            }
            XCTAssertTrue(text.hasPrefix(title + "\n"))
            XCTAssertTrue(text.contains("default list in Apple Reminders"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: recordedTitle.path))
            return ""
        }
        let result = await runner.run(app, values: ["title": title])
        guard case .success(let output) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(output.stdout, "Reminder added to the default list.")
        XCTAssertEqual(try String(contentsOf: recordedTitle, encoding: .utf8), title)
        let script = try String(contentsOf: dir.appendingPathComponent("script"), encoding: .utf8)
        XCTAssertTrue(script.contains("item 1 of argv"))
        XCTAssertTrue(script.contains("make new reminder at end of reminders of default list"))
        XCTAssertFalse(script.contains("set targetList to default list"))
        XCTAssertFalse(script.contains(title))
    }

    func testAddReminderCancellationNeverRunsScript() async throws {
        let (app, base, dir) = try fixture()
        var runner = base
        runner.interact = { _ in throw CancellationError() }
        let result = await runner.run(app, values: ["title": "Demo"])
        guard case .cancelled = result else { return XCTFail("\(result)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("script").path))
    }

    func testAddReminderReportsAutomationFailureWithoutSuccessMessage() async throws {
        let (app, base, _) = try fixture()
        var runner = base
        runner.environment?["REMINDER_TEST_DENY"] = "1"
        runner.interact = { _ in "" }
        let result = await runner.run(app, values: ["title": "Demo"])
        guard case .stepFailed(let failure) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(failure.kind, .command)
        XCTAssertTrue(failure.output.stderr.contains("Automation denied"))
        XCTAssertTrue(failure.output.stdout.isEmpty)
    }

    func testAddReminderTrimsOuterWhitespaceOnly() async throws {
        let (app, base, dir) = try fixture()
        var runner = base
        runner.interact = { _ in "" }
        let recorded = dir.appendingPathComponent("title")
        for (input, expected) in [("  \tDemo title \n", "Demo title"), (" a  b ", "a  b")] {
            let result = await runner.run(app, values: ["title": input])
            guard case .success = result else { return XCTFail("\(result)") }
            XCTAssertEqual(try String(contentsOf: recorded, encoding: .utf8), expected)
        }
    }
}
