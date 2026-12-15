@testable import TingRuntime
import Foundation
@testable import Ting
import TingCore
import XCTest

final class CalendarCaptureTests: XCTestCase {
    private func fixture() async throws -> (MicroApp, MicroAppRunner, URL) {
        guard await MicroAppRunner.hasCommandLineTools() else {
            throw XCTSkip("python3 needs the Command Line Tools")
        }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/micro-apps/gallery/calendar-capture.yaml")
        let yaml = try String(contentsOf: source, encoding: .utf8)
        let app = try MicroAppChecker.check(yaml, fileName: source.lastPathComponent).get()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: temp) }
        var runner = MicroAppRunner()
        runner.environment = ["TMPDIR": temp.path]
        runner.path = { "/usr/bin:/bin" }
        runner.interact = { _ in XCTFail("unexpected review"); return "" }
        runner.open = { _, _ in XCTFail("unexpected handoff") }
        return (app, runner, temp)
    }

    @MainActor
    func testCalendarCaptureShowsLocalDefaultsAndSearchableTimeZone() async throws {
        let (app, _, _) = try await fixture()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-16T02:34:56Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let form = MicroAppForm.start(app, remembered: MicroAppRememberedValues(), now: now, timeZone: zone)
        XCTAssertEqual(form.visibleIndexes, [0, 1, 2, 3])
        XCTAssertFalse(form.hasOptionalToggle)
        let defaults = ["title": "", "start": "2026-01-15 21:34", "timezone": "America/New_York", "duration": "30"]
        XCTAssertEqual(form.values, defaults)
        XCTAssertEqual(MicroAppRunRules.paramValues(app.params, values: [:], now: now, timeZone: zone), defaults)

        let model = MicroAppFormModel(app: app, form: form)
        XCTAssertEqual(model.focus, 0)
        XCTAssertNil(model.submit())
        model.setText("Demo", at: 0)
        model.setText("2026-01-15 23:45", at: 1)
        model.setText("Tokyo", at: 2)
        XCTAssertEqual(model.filtered(2).first, "Asia/Tokyo")
        model.setText("45", at: 3)
        let submitted = ["title": "Demo", "start": "2026-01-15 23:45", "timezone": "Asia/Tokyo", "duration": "45"]
        XCTAssertEqual(model.submit(), submitted)
    }

    func testCalendarCaptureReviewsAndOpensPrivateDraftAfterConfirmation() async throws {
        let (app, baseRunner, temp) = try await fixture()
        XCTAssertFalse(app.remember)
        let title = #"Demo, plan; \ "# + String(repeating: "📆", count: 40)
        var runner = baseRunner
        runner.interact = { request in
            XCTAssertEqual(request, .preview(text: """
                \(title)

                Time zone: Asia/Tokyo
                Start: 2026-01-15 23:45 (JST, UTC+0900)
                End:   2026-01-16 00:15 (JST, UTC+0900)
                Duration: 30 min

                Continue opens Apple Calendar. Import there to save the event.
                """, style: .text))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
            return ""
        }
        let opened = MicroAppStepsRunnerTests.Recorder()
        runner.open = { target, app in
            XCTAssertEqual(app, "Calendar")
            XCTAssertTrue(FileManager.default.fileExists(atPath: target))
            opened.add(target)
        }
        let result = await runner.run(app, values: ["title": "  \(title)  ", "start": "2026-01-15 23:45", "timezone": "Asia/Tokyo"])
        guard case .success = result else { return XCTFail("\(result)") }
        let targets = opened.all
        XCTAssertEqual(targets.count, 1)
        let target = URL(fileURLWithPath: try XCTUnwrap(targets.first))
        XCTAssertEqual(target.pathExtension, "ics")
        XCTAssertEqual(target.deletingLastPathComponent().deletingLastPathComponent().path, temp.path)
        for (file, mode) in [(target, 0o600), (target.deletingLastPathComponent(), 0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
        }
        let calendar = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(calendar.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        XCTAssertTrue(calendar.hasSuffix("END:VEVENT\r\nEND:VCALENDAR\r\n"))
        XCTAssertTrue(calendar.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        let event = calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(event.contains("\r\nDTSTART:20260115T144500Z\r\nDTEND:20260115T151500Z\r\n"))
        XCTAssertTrue(event.contains("\r\nSUMMARY:Demo\\, plan\\; \\\\ " + String(repeating: "📆", count: 40) + "\r\n"))
        XCTAssertNotNil(event.range(of: #"UID:[a-f0-9-]{36}@io\.bobuk\.ting\r\nDTSTAMP:[0-9]{8}T[0-9]{6}Z"#,
                                    options: .regularExpression))
    }

    func testCalendarCaptureRejectsInvalidInputAndClockChanges() async throws {
        let (app, runner, temp) = try await fixture()
        let cases = [
            (" ", "2026-01-15 12:00", "30", "nonempty"),
            ("One\nTwo", "2026-01-15 12:00", "30", "single-line"),
            ("Demo", "2026-1-15 12:00", "30", "YYYY-MM-DD HH:MM"),
            ("Demo", "2026-02-29 12:00", "30", "valid calendar date"),
            ("Demo", "2026-01-15 12:00", "0", "whole-minute duration"),
            ("Demo", "2026-01-15 12:00", "1441", "whole-minute duration"),
            ("Demo", "2026-03-08 02:30", "30", "skipped"),
            ("Demo", "2026-11-01 01:30", "30", "occurs twice"),
        ]
        for (title, start, duration, error) in cases {
            let result = await runner.run(app, values: ["title": title, "start": start, "duration": duration, "timezone": "America/New_York"])
            guard case .stepFailed(let failure) = result else {
                XCTFail("Expected rejection for \(title), \(start), \(duration): \(result)")
                continue
            }
            XCTAssertEqual(failure.index, 0)
            XCTAssertTrue(failure.output.stderr.contains(error), failure.output.stderr)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
    }

    func testCalendarCaptureReportsHandoffFailureAndExpiresOnlyOldDrafts() async throws {
        let (app, baseRunner, temp) = try await fixture()
        let prefix = "io.bobuk.ting.calendar-"
        let stale = temp.appendingPathComponent(prefix + "old00000")
        let recent = temp.appendingPathComponent(prefix + "new00000")
        let unrelated = temp.appendingPathComponent("other000")
        let symlink = temp.appendingPathComponent(prefix + "lnk00000")
        let fm = FileManager.default
        for dir in [stale, recent, unrelated] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data("draft".utf8).write(to: dir.appendingPathComponent("event.ics"))
        }
        for dir in [stale, unrelated] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: dir.path)
        }
        try fm.createSymbolicLink(at: symlink, withDestinationURL: unrelated)
        var runner = baseRunner
        runner.interact = { _ in "" }
        struct CalendarUnavailable: Error {}
        runner.open = { _, _ in throw CalendarUnavailable() }
        let result = await runner.run(app, values: ["title": "Demo", "start": "2026-01-15 12:00"])
        guard case .stepFailed(let failure) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(failure.kind, .open)
        XCTAssertTrue(failure.output.stderr.contains("CalendarUnavailable"))
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        for dir in [recent, unrelated, symlink] {
            XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("event.ics").path))
        }
    }

    func testCalendarCaptureCancellationDoesNotCreateDraftOrOpenCalendar() async throws {
        let (app, baseRunner, temp) = try await fixture()
        var runner = baseRunner
        runner.interact = { request in
            guard case .preview(let text, .text) = request else {
                XCTFail("expected review")
                throw CancellationError()
            }
            XCTAssertTrue(text.contains("Start: 2026-03-08 01:45 (EST, UTC-0500)"))
            XCTAssertTrue(text.contains("End:   2026-03-08 03:30 (EDT, UTC-0400)"))
            throw CancellationError()
        }
        let values = ["title": "Demo", "start": "2026-03-08 01:45", "duration": "45", "timezone": "America/New_York"]
        let result = await runner.run(app, values: values)
        guard case .cancelled = result else { return XCTFail("\(result)") }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
    }
}
