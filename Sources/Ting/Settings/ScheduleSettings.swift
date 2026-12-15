import SwiftUI
import TingCore

struct ScheduleSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var meetingHost = ""
    @State private var meetingPlatform: ScheduleMeetingPlatform = .trueConf
    @State private var hostError: String?

    private var sortedPlatforms: [ScheduleMeetingPlatform] {
        ScheduleMeetingPlatform.allCases.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Calendar access") {
                    Text(accessText).foregroundStyle(accessColor)
                }
                switch model.schedule.model.access {
                case .notDetermined:
                    Button("Allow Calendar Access") { model.schedule.requestAccess() }
                case .denied, .restricted, .writeOnly:
                    Button("Open Calendar Privacy…") { model.schedule.openPrivacySettings() }
                case .fullAccess:
                    Button("Refresh Calendars") { model.schedule.refresh() }
                }
                Text("Ting reads event times, titles, locations and availability. Notes are inspected only to detect known meeting links. Ting never changes events or stores their contents.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = model.schedule.model.error {
                    Text(error).font(.caption).foregroundStyle(Color.tingAmber)
                }
            } header: { SettingsSectionTitle("Access") }
            .id("schedule-access")

            Section {
                LabeledContent("Hotkey") { MyScheduleHotkeyField() }
            } header: { SettingsSectionTitle("My Schedule") }
            .id("schedule-hotkey")

            Section {
                Toggle("Show Now and Next in Selecta", isOn: model.binding(\.schedule.showInSelecta))
                Toggle("Hide event titles in Selecta", isOn: model.binding(\.schedule.hideEventTitles))
                    .disabled(!model.config.schedule.showInSelecta)
                Picker("Calendar position", selection: model.binding(\.schedule.selectaPosition)) {
                    Text("Top").tag(SelectaSchedulePosition.top)
                    Text("Bottom").tag(SelectaSchedulePosition.bottom)
                }
                .pickerStyle(.segmented)
                .disabled(!model.config.schedule.showInSelecta)
                Picker("Keep current event visible for", selection: model.binding(\.schedule.selectaCurrentPercent)) {
                    ForEach(SelectaCurrentEventPercent.allCases, id: \.self) { percent in
                        let label = (Double(percent.rawValue) / 100).formatted(.percent)
                        Text(percent == .full ? "\(label) (until it ends)" : label).tag(percent)
                    }
                }
                .disabled(!model.config.schedule.showInSelecta)
                Picker("Open event in", selection: model.binding(\.schedule.openTarget)) {
                    ForEach(ScheduleOpenTarget.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!model.config.schedule.showInSelecta)
                LabeledContent("Open selected event") {
                    ScheduleHotkeyField(action: .openEvent)
                }
                .disabled(!model.config.schedule.showInSelecta)
                LabeledContent("Join selected meeting") {
                    ScheduleHotkeyField(action: .joinMeeting)
                }
                .disabled(!model.config.schedule.showInSelecta)
                Text("Events appear 15 minutes before they start. After that, the selected percentage sets how long they stay visible. " +
                     "Use ↑↓ to select a row. ⌘↑ and ⌘↓ jump to the first row in the top and bottom sections.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { SettingsSectionTitle("Selecta") }
            .id("schedule-selecta")

            if model.schedule.model.access.canRead {
                Section {
                    HStack {
                        Text(selectionSummary).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("All") { model.selectAllScheduleCalendars() }.controlSize(.small)
                        Button("None") { model.selectNoScheduleCalendars() }.controlSize(.small)
                    }
                    if model.schedule.model.calendars.isEmpty {
                        Text("No calendars are available in macOS Calendar.").foregroundStyle(.secondary)
                    } else {
                        ForEach(model.schedule.model.calendars) { calendar in
                            Toggle(isOn: Binding(
                                get: { model.schedule.model.calendarIsSelected(calendar.id) },
                                set: { model.setScheduleCalendar(calendar.id, included: $0) })) {
                                HStack(spacing: 8) {
                                    Circle().fill(scheduleColor(calendar.colorHex)).frame(width: 8, height: 8)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(calendar.title)
                                        if !calendar.source.isEmpty {
                                            Text(calendar.source).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .accessibilityLabel(calendar.source.isEmpty ? calendar.title : "\(calendar.title), \(calendar.source)")
                        }
                    }
                    Text("With All selected, new calendars appear automatically. An explicit selection stays fixed.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { SettingsSectionTitle("Calendars") }
                .id("schedule-calendars")
            }

            Section {
                ForEach(model.config.schedule.meetingHosts) { entry in
                    HStack {
                        Text(entry.host).font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Text(entry.platform.title).font(.caption).foregroundStyle(.secondary)
                        Button("Remove") { model.removeScheduleMeetingHost(entry.host) }
                            .accessibilityLabel("Remove \(entry.platform.title) server \(entry.host)")
                    }
                }
                HStack {
                    TextField("", text: $meetingHost, prompt: Text("Domain, such as vc.company.com or *.vc.company.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .accessibilityLabel("Self-hosted meeting server")
                        .onSubmit(addMeetingHost)
                    Picker("Platform", selection: $meetingPlatform) {
                        ForEach(sortedPlatforms) { platform in
                            Text(platform.title).tag(platform)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Meeting platform")
                    Button("Add", action: addMeetingHost)
                        .disabled(meetingHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .onChange(of: meetingHost) { hostError = nil }
                if let hostError {
                    Text(hostError).font(.caption).foregroundStyle(Color.tingAmber)
                }
                Text("Built-in meeting links work automatically. Add exact self-hosted domains (vc.company.com) or *.domain wildcards (*.vc.company.com) to match subdomains; custom hosts require a meeting path. TrueConf /c/ links open in the TrueConf app when installed, otherwise in the browser.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { SettingsSectionTitle("Meeting servers") }
            .id("schedule-servers")

            if model.schedule.model.access.canRead {
                Section {
                    Button("Open My Schedule") { model.openSchedule() }
                } header: { SettingsSectionTitle("Preview") }
            }
        }
        .tingSettingsForm()
        .task { await model.schedule.model.refresh() }
    }

    private func addMeetingHost() {
        guard model.addScheduleMeetingHost(meetingHost, platform: meetingPlatform) else {
            hostError = "Enter a host name, *.domain wildcard, or URL, such as vc.company.com."
            return
        }
        meetingHost = ""
        hostError = nil
    }

    private var accessText: String {
        switch model.schedule.model.access {
        case .notDetermined: "Not requested"
        case .restricted: "Restricted"
        case .denied: "Denied"
        case .writeOnly: "Write only"
        case .fullAccess: "Full access"
        }
    }

    private var accessColor: Color {
        model.schedule.model.access.canRead ? .secondary : .tingAmber
    }

    private var selectionSummary: String {
        guard let selected = model.config.schedule.calendars else { return "All calendars" }
        return selected.isEmpty ? "No calendars" : "\(selected.count) selected"
    }

    private func scheduleColor(_ hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard clean.count == 6, let value = Int(clean, radix: 16) else { return .secondary }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
