# Plan: quick Calendar capture

## Goal

Create a one-off event from a Ting leader binding without navigating Calendar first. Ting prepares the event; in the prototype, Apple Calendar owns the final import. Keep invites, recurrence, all-day events, and edits in Calendar. No AI, network, synthetic input, or Calendar permissions for the prototype.

## Prototype: open a reviewed `.ics` draft

1. **Enter details.** Show four fields in one form: blank title, start prefilled to now (`YYYY-MM-DD HH:MM`, 24-hour), a searchable time zone defaulting to the Mac's current zone, and duration prefilled to 30 minutes. Return opens the review. Don't remember event details between runs. Leave the key sequence up to the user.
2. **Validate and review.** Trim and require the title, parse the date strictly, and require a positive whole-minute duration (max 24 hours). Interpret the entered start in the selected zone without changing its digits when the zone changes. Reject skipped or ambiguous local times at daylight-saving transitions rather than guessing. Display the resolved start, end, and time zone with the title. Make it clear that Continue opens Calendar and does not save the event. Esc stops without creating a file or opening Calendar.
3. **Hand off to Calendar.** After Continue, write a single-event `.ics` in a unique, private temporary directory and hand the absolute path to the existing `open` step with `app: Calendar`. Use a unique UID, UTC timestamps, iCalendar TEXT escaping, CRLF line endings, and UTF-8-safe line folding. Keep the file long enough for Calendar to read it; expire old prototype drafts on later runs, not immediately after opening. Report handoff failures as errors. Never report “event saved”: Ting cannot observe whether the user finished the import.

## Prototype implementation

- [`calendar-capture.yaml`](gallery/calendar-capture.yaml) uses `params` → `python` → `json` → `preview: text` → `python` → `open`. The writer receives the reviewed draft via a step ID and `stdin`; it doesn't parse the visible review text. The existing parameter form uses `default_from: local-now` for the start, `type: time-zone` for the zone, and a literal default for duration. Listed in the [gallery](gallery/) for Ting 0.7.32 or later.
- Requires Python 3.9+ on Ting's `PATH` for `zoneinfo`. On macOS, `/usr/bin/python3` requires the Xcode Command Line Tools. Drafts are private temporary files; runs that reach the writer try to clear drafts older than one day.
- `ting-micro check docs/micro-apps/gallery/calendar-capture.yaml` checks the YAML. `swift test --filter CalendarCaptureTests` exercises the draft, validation, cancellation, and handoff without opening Calendar.

## Manual acceptance gate

1. Copy the prototype into `$TING_CONFIG.micro/` for a **temporary** `TING_CONFIG`. Bind `{"key": "c", "label": "Calendar capture", "micro": "calendar-capture"}` at an unused sequence in that config. Use a disposable, local calendar for the import.
2. Check that title is blank, start and zone are local, and duration is 30 minutes. Enter `Ting demo — café, plans`, change start to a future date at `23:45`, and search for `Tokyo` in the zone field. Check that the review shows `23:45` to `00:15` in `Asia/Tokyo`. Esc should leave Calendar unopened.
3. Repeat and continue. Confirm that Calendar opens the draft, lets you choose the disposable calendar, and that cancelling import leaves no event. Repeat and import once. Check title, date, and duration, then remove the test calendar. Ting must never claim it saved the event.
4. Compare with Calendar's own quick-add. Don't promote the prototype if import is unreliable or the overall flow is slower. Live Calendar import remains unverified.

## Follow-up decision

If users prefer this flow to opening Calendar directly but import is still too slow, design a native `calendar` write step backed by EventKit. Keep review and explicit confirmation before saving. Request write-only access when permission is needed; don't tie event creation to My Schedule's full-access prompt or expose arbitrary calendar reads. Start with the system default calendar and give actionable errors for denied access or no writable default. Treat the save as a distinct, permissioned side effect and test it with a fake service before trying a real save.

If date entry turns out to be the main friction, test typed date controls or narrow local shortcuts such as `tomorrow 12:00` separately. Don't add general natural-language parsing until there is evidence it improves capture.
