// Settings › Emojja & Poppa: the hotkey and the look of a confetti burst.
import SwiftUI
import TingCore

/// Letting go of a slider or picking a shape or palette saves the change and fires a preview.
/// The emoji sets and palettes are edited in a sheet. Emoji take Emojja's skin tone, picked above.
struct PoppaSettingsSections: View {
    @Environment(AppModel.self) private var model
    /// The values while a slider moves; nil shows the saved ones.
    @State private var dragged: PoppaSettings?
    @State private var editing: Editing?

    private enum Editing: String, Identifiable {
        case emojiSets, palettes
        var id: String { rawValue }
    }

    private var draft: PoppaSettings { dragged ?? model.config.poppa }

    var body: some View {
        Section {
            LabeledContent("Hotkey") { PoppaHotkeyField() }
            Picker("Show on", selection: Binding(get: { draft.screens }, set: { screens in change { $0.screens = screens } })) {
                ForEach(PoppaSettings.Screens.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            HStack {
                Text("The current screen is the one with the pointer. Poppa is also in Ting's menu, launcha (type confetti) and bindings.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Preview") { model.previewPoppa(draft) }
            }
        } header: { SettingsSectionTitle("Poppa") }
        .id("poppa")

        Section {
            row("Pieces per cannon", \.piecesValue, range: PoppaSettings.piecesRange, step: 10, text: "\(draft.pieces)")
            row("Spread", \.spread, range: PoppaSettings.spreadRange, step: 2, text: "\(Int(draft.spread))°")
            row("Gravity", \.gravity, range: PoppaSettings.gravityRange, step: 10, text: "\(Int(draft.gravity)) pt/s²")
            row("Size", \.size, range: PoppaSettings.sizeRange, step: 0.1, text: String(format: "%.1f×", draft.size))
            HStack(alignment: .top) {
                Text("Spread is each cannon's cone: narrow shoots a jet, wide a fan. Less gravity lets the pieces float longer. It ends once every piece has fallen off the screen.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Reset") { change(Self.resetBurst) }
                    .disabled(draft.burstIsDefault)
            }
        } header: { SettingsSectionTitle("Poppa burst") }

        Section {
            HStack {
                shapePicker
                Button("Edit Sets…") { editing = .emojiSets }
            }
            .sheet(item: $editing) { which in
                switch which {
                case .emojiSets: emojiSheet
                case .palettes: paletteSheet
                }
            }
            if draft.shape == .emoji {
                Text(draft.takesSkinTone
                     ? "People and hands, such as 🎅 or 👍, take the skin tone picked in Emojja above."
                     : "Nothing in this set takes a skin tone: only people and hands do, such as 🎅 or 👍, not faces like 🥳.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    palettePicker
                    Button("Edit Palettes…") { editing = .palettes }
                }
                PoppaSwatches(colors: draft.selectedPalette?.colors ?? [])
            }
        } header: { SettingsSectionTitle("Poppa pieces") }
    }

    // MARK: Pickers

    /// Drawn shapes by raw value, emoji sets as "set:<name>".
    private var shapePicker: some View {
        Picker("Shape", selection: Binding(get: {
            draft.shape == .emoji ? "set:" + (draft.selectedEmojiSet?.name ?? "") : draft.shape.rawValue
        }, set: pickShape)) {
            ForEach(PoppaSettings.Shape.drawn, id: \.self) { Text($0.title).tag($0.rawValue) }
            if !draft.emojiSets.isEmpty {
                Divider()
                ForEach(draft.emojiSets, id: \.name) { set in
                    Text("\(set.name)  \(shown(set.emoji))").tag("set:" + set.name)
                }
            }
        }
    }

    /// A set's emoji in Emojja's skin tone.
    private func shown(_ emoji: String) -> String {
        model.config.emojja.skinTone.apply(to: emoji)
    }

    private var palettePicker: some View {
        Picker("Palette", selection: Binding(get: { draft.selectedPalette?.name ?? "" }, set: { name in
            change { $0.palette = name }
        })) {
            ForEach(draft.palettes, id: \.name) { Text($0.name).tag($0.name) }
        }
    }

    private func pickShape(_ id: String) {
        change { s in
            if id.hasPrefix("set:") {
                s.shape = .emoji
                s.emojiSet = String(id.dropFirst(4))
            } else {
                s.shape = PoppaSettings.Shape(rawValue: id) ?? .mixed
            }
        }
    }

    // MARK: Sheets

    private var emojiSheet: some View {
        PoppaSetsSheet(
            title: "Emoji sets", contentTitle: "Emoji", prompt: "🎉🥳🎈",
            defaults: PoppaSettings.defaultEmojiSets.map { PoppaSetRow(original: $0.name, name: $0.name, content: $0.emoji) },
            done: { rows in
                let rows = Self.cleaned(rows) { !PoppaSettings.emoji(in: $0).isEmpty }
                change { s in
                    s.emojiSet = Self.carried(s.emojiSet, rows)
                    s.emojiSets = rows.map { .init(name: $0.name, emoji: $0.content) }
                }
            },
            rows: draft.emojiSets.map { PoppaSetRow(original: $0.name, name: $0.name, content: $0.emoji) })
    }

    private var paletteSheet: some View {
        PoppaSetsSheet(
            title: "Palettes", contentTitle: "Colors", prompt: "#FF0000, #00FF00, #0000FF",
            defaults: PoppaSettings.defaultPalettes.map {
                PoppaSetRow(original: $0.name, name: $0.name, content: $0.colors.joined(separator: ", "))
            },
            preview: { AnyView(PoppaSwatches(colors: PoppaSettings.colors(in: $0))) },
            done: { rows in
                let rows = Self.cleaned(rows) { !PoppaSettings.colors(in: $0).isEmpty }
                change { s in
                    s.palette = Self.carried(s.palette, rows)
                    s.palettes = rows.map { .init(name: $0.name, colors: PoppaSettings.colors(in: $0.content)) }
                }
            },
            rows: draft.palettes.map { PoppaSetRow(original: $0.name, name: $0.name, content: $0.colors.joined(separator: ", ")) })
    }

    /// Drops rows with nothing usable; trims names, and numbers empty or repeated ones apart.
    private static func cleaned(_ rows: [PoppaSetRow], keep: (String) -> Bool) -> [PoppaSetRow] {
        var taken: Set<String> = []
        return rows.filter { keep($0.content) }.map { row in
            var row = row
            let base = row.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : row.name.trimmingCharacters(in: .whitespaces)
            var name = base
            var n = 2
            while taken.contains(name) { name = "\(base) \(n)"; n += 1 }
            taken.insert(name)
            row.name = name
            return row
        }
    }

    /// The selection after an edit: its row's new name if it was renamed, else the first row.
    private static func carried(_ selected: String, _ rows: [PoppaSetRow]) -> String {
        rows.first { $0.original == selected }?.name ?? rows.first?.name ?? selected
    }

    // MARK: Saving

    private static func resetBurst(_ s: inout PoppaSettings) {
        let d = PoppaSettings()
        (s.pieces, s.spread, s.gravity, s.size) = (d.pieces, d.spread, d.gravity, d.size)
    }

    private func row(_ title: String, _ value: WritableKeyPath<PoppaSettings, Double>, range: ClosedRange<Double>,
                     step: Double, text: String) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { draft[keyPath: value] }, set: { new in
                    var next = draft
                    next[keyPath: value] = new
                    dragged = next
                }), in: range, step: step) { editing in
                    if !editing { commit(draft) }
                }
                .accessibilityLabel(title)
                Text(text).monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            }
        }
    }

    private func change(_ apply: (inout PoppaSettings) -> Void) {
        var next = draft
        apply(&next)
        guard next != draft else { return }
        commit(next)
    }

    private func commit(_ settings: PoppaSettings) {
        dragged = nil
        model.update { config in
            let hotkey = config.poppa.hotkey
            config.poppa = settings
            config.poppa.hotkey = hotkey
        }
        model.previewPoppa(settings)
    }
}

private extension PoppaSettings {
    /// `pieces` for a slider.
    var piecesValue: Double {
        get { Double(pieces) }
        set { pieces = Int(newValue) }
    }

    var burstIsDefault: Bool {
        let d = PoppaSettings()
        return pieces == d.pieces && spread == d.spread && gravity == d.gravity && size == d.size
    }
}

struct PoppaSwatches: View {
    let colors: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(colors.compactMap(PoppaSettings.rgb).enumerated()), id: \.offset) { _, c in
                Circle().fill(Color(red: c.red, green: c.green, blue: c.blue))
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 0.5))
                    .frame(width: 12, height: 12)
            }
        }
        .accessibilityHidden(true)
    }
}
