// The Emojja card in the Ting style: a small title, the search, a bar of groups, the grid of
// emoji and symbols, and the name and keywords of the selected one.
import AppKit
import SwiftUI
import TingCore
import BobukUI

struct EmojjaView: View {
    let state: EmojjaState
    let onChoose: (EmojjaGrid.Position?) -> Void
    let onDismiss: () -> Void
    var onOpenSettings: (() -> Void)? = nil

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            EmojjaCard(state: state, onChoose: onChoose, onDismiss: onDismiss, onOpenSettings: onOpenSettings)
                .padding(.top, 8)
        }
    }
}

/// Sizes of the card: the grid and the group bar fit inside its padding.
@MainActor
enum EmojjaLayout {
    static let cardWidth = EmojjaPanel.width - 40
    static let padding: CGFloat = 20
    /// The width inside the card's padding: the grid and the group bar must fit in it.
    static let contentWidth = cardWidth - 2 * padding
    static let spacing: CGFloat = 2
    static let cell = CGSize(width: ((contentWidth - spacing * CGFloat(EmojjaState.columns - 1)) / CGFloat(EmojjaState.columns)).rounded(.down),
                             height: 44)

    /// Group buttons share the row; at most 28 points each.
    static func groupWidth(count: Int) -> CGFloat {
        guard count > 0 else { return 28 }
        return min(28, ((contentWidth - spacing * CGFloat(count - 1)) / CGFloat(count)).rounded(.down))
    }
}

private struct EmojjaCard: View {
    @Bindable var state: EmojjaState
    let onChoose: (EmojjaGrid.Position?) -> Void
    let onDismiss: () -> Void
    let onOpenSettings: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.showHeader {
                Text("Emojja")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.tingMuted)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 10)
            }
            searchBox
            if state.query.isEmpty { groupBar.padding(.top, 10) }
            grid.padding(.top, 6)
            detail
            Rectangle().fill(Color.tingAmber.opacity(0.3)).frame(height: 1).padding(.top, 10)
            ShortcutFooter([.init("↩", "paste"), .init("⌥↩", "paste, stay"), .init("⌘↩", "copy"), .init("⌘←→", "groups"),
                            .init("⇧⌘⌫", "forget"), .init("esc", "close")],
                           palette: TingPickerStyle.palette,
                           settingsHelp: "Settings · ⌘,",
                           onSettings: onOpenSettings)
                .padding(.top, 10)
        }
        .foregroundStyle(Color.tingInk)
        .padding(.horizontal, EmojjaLayout.padding)
        .padding(.top, state.showHeader ? 14 : 18)
        .padding(.bottom, 16)
        .frame(width: EmojjaLayout.cardWidth)
        .pickerPanel(palette: TingPickerStyle.palette)
        .background {
            RoundedRectangle(cornerRadius: PickerMetrics.panelRadius, style: .continuous)
                .fill(Color.tingPanel)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Emojja")
    }

    private var searchBox: some View {
        LaunchaSearchField(text: $state.query, placeholder: "Search emoji and symbols",
                           focusToken: state.focusToken,
                           onMove: { state.move($0 < 0 ? .up : .down) },
                           onSubmit: { onChoose(nil) },
                           onCancel: onDismiss,
                           accessibilityLabel: "Search emoji and symbols",
                           accessibilityHelp: "Arrow keys choose an emoji. Command with an arrow key jumps to the previous or next group. Return pastes it. Option-Return pastes it and keeps Emojja open. Command-Return copies it. Escape closes Emojja.")
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.tingStroke.opacity(0.7), lineWidth: 0.75))
    }

    // MARK: Groups

    private var groupBar: some View {
        let width = EmojjaLayout.groupWidth(count: state.sections.count)
        return HStack(spacing: EmojjaLayout.spacing) {
            ForEach(state.sections, id: \.title) { section in
                let current = state.currentTitle == section.title
                Button { state.jump(to: section.title) } label: {
                    Group {
                        if section.title == EmojjaSection.recentTitle {
                            Image(systemName: "clock").font(.system(size: 13))
                        } else {
                            Text(section.items.first?.character(tone: state.tone) ?? "").font(.system(size: 15))
                        }
                    }
                    .frame(width: width, height: 26)
                    .foregroundStyle(current ? Color.tingInk : Color.tingMuted)
                    .opacity(current ? 1 : 0.75)
                    .background(current ? Color.tingSelection : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(section.title)
                .accessibilityLabel(section.title)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Grid

    @ViewBuilder private var grid: some View {
        if state.sections.isEmpty {
            Text("No emoji or symbol matches.")
                .font(.system(size: 12))
                .foregroundStyle(Color.tingMuted)
                .frame(maxWidth: .infinity, minHeight: 300, alignment: .center)
                .accessibilityAddTraits(.updatesFrequently)
        } else {
            let tokens = ThemeStore.ting.tokens
            EmojjaGridView(sections: state.sections, revision: state.revision, tone: state.tone,
                           selected: state.position, revealsTitle: state.revealsTitle, groupJumpRevision: state.groupJumpRevision,
                           colors: EmojjaGridColors(ink: tokens.inkNSColor, muted: tokens.mutedNSColor,
                                                    selection: tokens.selectionNSColor, accent: tokens.accentNSColor),
                           onChoose: { onChoose($0) })
                // Reaches the card's edges: the grid keeps its place, the scroller sits in the gutter.
                .frame(width: EmojjaLayout.contentWidth + 2 * EmojjaLayout.padding, height: 300)
                .padding(.horizontal, -EmojjaLayout.padding)
        }
    }

    // MARK: Selected item

    @ViewBuilder private var detail: some View {
        if let item = state.selected {
            let text = item.character(tone: state.tone)
            HStack(spacing: 14) {
                Text(text).font(.system(size: 36)).frame(width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(item.keywords.isEmpty ? item.group : "\(item.group) · \(item.keywords)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.tingMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Text(Self.codePoints(text))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.tingMuted)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
        }
    }

    /// "U+1F44B U+1F3FD".
    static func codePoints(_ text: String) -> String {
        text.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
    }
}
