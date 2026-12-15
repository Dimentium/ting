@testable import TingRuntime
import Foundation
@testable import Ting
import TingCore
import XCTest

/// The Calendar capture gallery micro-app run by the real runner and python3. The zone comes from
/// `TZ` in the runner's environment; `open` is a stub, so Calendar never opens and no calendar changes.
final class CalendarCaptureTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let gallery = repo.appendingPathComponent("docs/micro-apps/gallery")

    private func fixture(zone: String = "America/New_York") async throws -> (MicroApp, MicroAppRunner, URL) {
        guard await MicroAppRunner.hasCommandLineTools() else {
            throw XCTSkip("python3 needs the Command Line Tools")
        }
        let source = Self.gallery.appendingPathComponent("calendar-capture.yaml")
        let yaml = try String(contentsOf: source, encoding: .utf8)
        let app = try MicroAppChecker.check(yaml, fileName: source.lastPathComponent).get()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: temp) }
        var runner = MicroAppRunner()
        runner.environment = ["TMPDIR": temp.path, "TZ": zone]
        runner.path = { "/usr/bin:/bin" }
        runner.interact = { _ in XCTFail("unexpected review"); return "" }
        runner.open = { _, _ in XCTFail("unexpected handoff") }
        return (app, runner, temp)
    }

    /// Runs `values` with review accepted and `open` recorded; gives the review text and the .ics file.
    private func capture(_ values: [String: String], zone: String = "America/New_York")
        async throws -> (review: String, ics: URL, temp: URL) {
        let (app, baseRunner, temp) = try await fixture(zone: zone)
        var runner = baseRunner
        let reviews = MicroAppStepsRunnerTests.Recorder()
        runner.interact = { request in
            guard case .preview(let text, .text) = request else { throw CancellationError() }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty, "no draft before Continue")
            reviews.add(text)
            return ""
        }
        let opened = MicroAppStepsRunnerTests.Recorder()
        runner.open = { target, app in
            XCTAssertEqual(app, "Calendar")
            XCTAssertTrue(FileManager.default.fileExists(atPath: target))
            opened.add(target)
        }
        let result = await runner.run(app, values: values)
        guard case .success = result else {
            XCTFail("run failed: \(result)")
            throw CancellationError()
        }
        XCTAssertEqual(opened.all.count, 1)
        let review = try XCTUnwrap(reviews.all.first)
        return (review, URL(fileURLWithPath: try XCTUnwrap(opened.all.first)), temp)
    }

    /// The .ics text with folded lines joined.
    private func unfolded(_ ics: URL) throws -> String {
        try String(contentsOf: ics, encoding: .utf8).replacingOccurrences(of: "\r\n ", with: "")
    }

    private func value(_ name: String, in event: String) -> String? {
        event.components(separatedBy: "\r\n").first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
    }

    private static let icsTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    @MainActor
    func testFormShowsOnlyTitleAndReturnRunsAThirtyMinuteEventNow() async throws {
        let (app, _, _) = try await fixture()
        XCTAssertFalse(app.remember)
        let form = MicroAppForm.start(app, remembered: MicroAppRememberedValues())
        XCTAssertEqual(form.values, ["title": "", "start": "", "duration": "30"])
        XCTAssertTrue(form.hasOptionalToggle)
        XCTAssertEqual(form.visibleIndexes, [0])

        let model = MicroAppFormModel(app: app, form: form)
        XCTAssertNil(model.submit(), "an empty title stops ↩")
        model.setText("Standup", at: 0)
        let submitted = try XCTUnwrap(model.submit())
        XCTAssertEqual(submitted, ["title": "Standup", "start": "", "duration": "30"])
        model.toggleOptional()
        XCTAssertEqual(model.form.visibleIndexes, [0, 1, 2], "⌘O shows start and duration")

        let before = Date()
        let (review, ics, _) = try await capture(submitted, zone: "Europe/Kyiv")
        let after = Date()
        let event = try unfolded(ics)
        XCTAssertEqual(value("SUMMARY", in: event), "Standup")
        let start = try XCTUnwrap(value("DTSTART", in: event).flatMap(Self.icsTime.date(from:)))
        let end = try XCTUnwrap(value("DTEND", in: event).flatMap(Self.icsTime.date(from:)))
        let minute = { (date: Date) in Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60) }
        XCTAssertTrue((minute(before)...minute(after)).contains(start), "empty start is the current minute: \(start)")
        XCTAssertEqual(start, minute(start))
        XCTAssertEqual(end.timeIntervalSince(start), 30 * 60)
        XCTAssertTrue(review.contains("Duration: 30 min"), review)
        XCTAssertNotNil(review.range(of: #"Start: \d{4}-\d{2}-\d{2} \d{2}:\d{2} \(EES?T, UTC\+0[23]00\)"#,
                                     options: .regularExpression), review)
    }

    func testReviewAndDraftForAGivenStart() async throws {
        let title = #"Demo, plan; \ "# + String(repeating: "📆", count: 40)
        let (review, target, temp) = try await capture(
            ["title": "  \(title)  ", "start": "2026-01-15 23:45", "duration": "45"], zone: "Asia/Tokyo")
        XCTAssertEqual(review, """
            \(title)

            Start: 2026-01-15 23:45 (JST, UTC+0900)
            End:   2026-01-16 00:30 (JST, UTC+0900)
            Duration: 45 min

            Continue opens Apple Calendar. Import there to save the event.
            """)
        XCTAssertEqual(target.lastPathComponent, "event.ics")
        let folder = target.deletingLastPathComponent()
        XCTAssertTrue(folder.lastPathComponent.hasPrefix("io.bobuk.ting.calendar-"))
        XCTAssertEqual(folder.deletingLastPathComponent().resolvingSymlinksInPath().path, temp.resolvingSymlinksInPath().path)
        for (file, mode) in [(target, 0o600), (folder, 0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode, file.path)
        }
        let calendar = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(calendar.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        XCTAssertTrue(calendar.hasSuffix("END:VEVENT\r\nEND:VCALENDAR\r\n"))
        XCTAssertTrue(calendar.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 }, "lines are folded at 75 octets")
        XCTAssertTrue(calendar.contains("\r\n "), "the long title is folded")
        let event = try unfolded(target)
        XCTAssertEqual(value("DTSTART", in: event), "20260115T144500Z")
        XCTAssertEqual(value("DTEND", in: event), "20260115T153000Z")
        XCTAssertEqual(value("SUMMARY", in: event), "Demo\\, plan\\; \\\\ " + String(repeating: "📆", count: 40))
        XCTAssertNotNil(event.range(of: #"UID:[a-f0-9-]{36}@io\.bobuk\.ting\r\nDTSTAMP:[0-9]{8}T[0-9]{6}Z"#,
                                    options: .regularExpression))
    }

    func testCancelCreatesNoDraftAndOpensNothing() async throws {
        let (app, baseRunner, temp) = try await fixture()
        var runner = baseRunner
        runner.interact = { request in
            guard case .preview(let text, .text) = request else {
                XCTFail("expected review")
                throw CancellationError()
            }
            // Across the spring-forward change in New York: the end is in daylight time.
            XCTAssertTrue(text.contains("Start: 2026-03-08 01:45 (EST, UTC-0500)"), text)
            XCTAssertTrue(text.contains("End:   2026-03-08 03:30 (EDT, UTC-0400)"), text)
            throw CancellationError()
        }
        let result = await runner.run(app, values: ["title": "Demo", "start": "2026-03-08 01:45", "duration": "45"])
        guard case .cancelled = result else { return XCTFail("\(result)") }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
    }

    func testRejectsBadValuesAndClockChangesBeforeReview() async throws {
        let (app, runner, temp) = try await fixture()
        let cases = [
            (" ", "2026-01-15 12:00", "30", ["Title:", "nonempty"]),
            ("One\nTwo", "2026-01-15 12:00", "30", ["Title:", "single-line"]),
            ("Demo", "2026-1-15 12:00", "30", ["Start:", "YYYY-MM-DD HH:MM"]),
            ("Demo", "2026-02-29 12:00", "30", ["Start:", "valid calendar date"]),
            ("Demo", "2026-01-15 12:00", "0", ["Duration:", "whole-minute duration"]),
            ("Demo", "2026-01-15 12:00", "1441", ["Duration:", "whole-minute duration"]),
            ("Demo", "2026-03-08 02:30", "30", ["Start:", "skipped"]),
            ("Demo", "2026-11-01 01:30", "30", ["Start:", "occurs twice"]),
            // Both bad fields in one message.
            ("Demo", "tomorrow", "half an hour", ["Start:", "YYYY-MM-DD HH:MM", "Duration:", "whole-minute duration"]),
            ("Demo", "2026-03-08 02:30", "-5", ["Start:", "skipped", "Duration:"]),
        ]
        for (title, start, duration, expected) in cases {
            let result = await runner.run(app, values: ["title": title, "start": start, "duration": duration])
            guard case .stepFailed(let failure) = result else {
                XCTFail("Expected rejection for \(title), \(start), \(duration): \(result)")
                continue
            }
            XCTAssertEqual(failure.index, 0)
            for text in expected {
                XCTAssertTrue(failure.output.stderr.contains(text), "\(text) in \(failure.output.stderr)")
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
    }

    func testOpenFailureIsReportedAndOnlyOldDraftsExpire() async throws {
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
        let result = await runner.run(app, values: ["title": "Demo", "start": "2026-01-15 12:00", "duration": "30"])
        guard case .stepFailed(let failure) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(failure.kind, .open)
        XCTAssertTrue(failure.output.stderr.contains("CalendarUnavailable"))
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        for dir in [recent, unrelated, symlink] {
            XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("event.ics").path))
        }
    }

    func testCatalogEntryNeedsTing0733() throws {
        let data = try Data(contentsOf: Self.gallery.appendingPathComponent("catalog.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(root["listings"] as? [[String: Any]])
        let entry = try XCTUnwrap(entries.first { $0["id"] as? String == "calendar-capture" })
        XCTAssertEqual(entry["minimumTingVersion"] as? String, "0.7.33")
        let text = [entry["dataAccess"], entry["requirements"]].compactMap { $0 as? String }.joined(separator: " ")
        XCTAssertFalse(text.localizedCaseInsensitiveContains("picker"), text)
    }
}
