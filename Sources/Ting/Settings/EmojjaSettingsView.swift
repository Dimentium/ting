// Settings › Emojja & Poppa: the emoji and symbols picker's hotkey, the one skin tone of every emoji Ting shows,
// then Poppa's confetti.
import SwiftUI
import TingCore

struct EmojjaSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("Hotkey") { EmojjaHotkeyField() }
                Picker("Skin tone", selection: model.binding(\.emojja.skinTone)) {
                    ForEach(EmojjaSkinTone.allCases, id: \.self) { tone in
                        Text("\(tone.sample)  \(tone.title)").tag(tone)
                    }
                }
                Text("For emoji of people and hands, in emojja and in Poppa's emoji sets.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { SettingsSectionTitle("Emojja") }
            .id("emojja")
            PoppaSettingsSections()
        }
        .tingSettingsForm()
    }
}
