import AppKit
import BobukCore
import SwiftUI

/// Pure Markdown block parser for chat messages: separates fenced code blocks, headings,
/// blockquotes, list items, and paragraphs while preserving raw Markdown for copying.
enum ChatMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case code(language: String?, code: String)
    case quote(String)
    case bullet(String)
    case ordered(number: String, text: String)
    case rule
    case table(headers: [String], rows: [[String]])

    static func parse(_ raw: String) -> [ChatMarkdownBlock] {
        let lines = raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var blocks: [ChatMarkdownBlock] = []
        var index = 0
        var paragraph: [String] = []

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph.removeAll()
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    if lines[index].trimmingCharacters(in: .whitespaces) == "```" {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.code(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }

            if index + 1 < lines.count,
               let headers = parseTableRow(trimmed),
               isTableSeparator(lines[index + 1].trimmingCharacters(in: .whitespaces), expectedColumns: headers.count) {
                flushParagraph()
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let rowTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowTrimmed.isEmpty, let cells = parseTableRow(rowTrimmed) else { break }
                    var normalized = cells
                    if normalized.count < headers.count {
                        normalized.append(contentsOf: repeatElement("", count: headers.count - normalized.count))
                    } else if normalized.count > headers.count {
                        normalized = Array(normalized.prefix(headers.count))
                    }
                    rows.append(normalized)
                    index += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                index += 1
                continue
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                var quoteLines: [String] = []
                while index < lines.count {
                    let qt = lines[index].trimmingCharacters(in: .whitespaces)
                    if qt.hasPrefix("> ") {
                        quoteLines.append(String(qt.dropFirst(2)))
                        index += 1
                    } else if qt == ">" {
                        quoteLines.append("")
                        index += 1
                    } else {
                        break
                    }
                }
                blocks.append(.quote(quoteLines.joined(separator: "\n")))
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                blocks.append(.bullet(String(trimmed.dropFirst(2))))
                index += 1
                continue
            }

            if let ordered = parseOrdered(trimmed) {
                flushParagraph()
                blocks.append(ordered)
                index += 1
                continue
            }

            paragraph.append(line)
            index += 1
        }

        flushParagraph()
        return blocks
    }

    private static func parseHeading(_ line: String) -> ChatMarkdownBlock? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...4).contains(hashes), line.count > hashes else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let title = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return .heading(level: hashes, text: title)
    }

    private static func parseOrdered(_ line: String) -> ChatMarkdownBlock? {
        guard let dot = line.firstIndex(of: ".") else { return nil }
        let prefix = line[..<dot]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dot)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let text = line[line.index(after: afterDot)...].trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return .ordered(number: String(prefix), text: text)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" }
            || stripped.allSatisfy { $0 == "*" }
            || stripped.allSatisfy { $0 == "_" }
    }

    private static func parseTableRow(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        var body = line
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        let cells = body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard cells.count >= 2 else { return nil }
        return cells
    }

    private static func isTableSeparator(_ line: String, expectedColumns: Int) -> Bool {
        guard let cells = parseTableRow(line), cells.count == expectedColumns else { return false }
        return cells.allSatisfy { cell in
            let cleaned = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return cleaned.count >= 3 && cleaned.allSatisfy { $0 == "-" }
        }
    }
}

/// Copies plain raw text (never RTF/HTML) to the macOS pasteboard.
@MainActor enum PlainPasteboard {
    static func copy(_ raw: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(raw, forType: .string)
    }
}

struct ChatMarkdownView: View, Equatable {
    let rawMarkdown: String
    let ink: Color
    let muted: Color
    let accent: Color
    let elevated: Color
    let line: Color
    /// Multiplies every font size; see `ChatTextScale`.
    var scale: CGFloat = 1
    @State private var copiedCodeIndex: Int?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawMarkdown == rhs.rawMarkdown
            && lhs.ink == rhs.ink
            && lhs.muted == rhs.muted
            && lhs.accent == rhs.accent
            && lhs.elevated == rhs.elevated
            && lhs.line == rhs.line
            && lhs.scale == rhs.scale
    }

    private func scaled(_ size: CGFloat) -> CGFloat { size * scale }

    private var blocks: [ChatMarkdownBlock] {
        ChatMarkdownBlock.parse(rawMarkdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                blockView(block, index: idx)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func blockView(_ block: ChatMarkdownBlock, index: Int) -> some View {
        switch block {
        case let .heading(level, text):
            inlineText(text)
                .font(.system(size: scaled(level == 1 ? 16 : (level == 2 ? 14.5 : 13.5)), weight: .semibold))
                .foregroundStyle(ink)
                .padding(.top, level <= 2 ? 4 : 2)

        case let .paragraph(text):
            inlineText(text)
                .font(.system(size: scaled(13.5)))
                .lineSpacing(4)
                .foregroundStyle(ink)

        case let .quote(text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(accent.opacity(0.6))
                    .frame(width: 2)
                inlineText(text)
                    .font(.system(size: scaled(13)))
                    .lineSpacing(3.5)
                    .foregroundStyle(muted)
            }
            .padding(.vertical, 2)

        case let .bullet(text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                    .font(.system(size: scaled(13.5), weight: .semibold))
                    .foregroundStyle(muted)
                inlineText(text)
                    .font(.system(size: scaled(13.5)))
                    .lineSpacing(3.5)
                    .foregroundStyle(ink)
            }
            .padding(.leading, 4)

        case let .ordered(number, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).")
                    .font(.system(size: scaled(12.5), weight: .medium, design: .monospaced))
                    .foregroundStyle(muted)
                inlineText(text)
                    .font(.system(size: scaled(13.5)))
                    .lineSpacing(3.5)
                    .foregroundStyle(ink)
            }
            .padding(.leading, 4)

        case let .code(language, code):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    if let language {
                        Text(language.uppercased())
                            .font(.system(size: scaled(10), weight: .medium, design: .monospaced))
                            .foregroundStyle(muted)
                    }
                    Spacer()
                    Button {
                        PlainPasteboard.copy(code)
                        copiedCodeIndex = index
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.2))
                            if copiedCodeIndex == index { copiedCodeIndex = nil }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedCodeIndex == index ? "checkmark" : "doc.on.doc")
                                .font(.system(size: scaled(10)))
                            Text(copiedCodeIndex == index ? "Copied" : "Copy")
                                .font(.system(size: scaled(10.5), weight: .medium))
                        }
                        .foregroundStyle(copiedCodeIndex == index ? accent : muted)
                    }
                    .buttonStyle(.plain)
                    .help("Copy raw code")
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(size: scaled(12), design: .monospaced))
                        .lineSpacing(3.5)
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 9)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(line, lineWidth: 1)
            }

        case .rule:
            Rectangle()
                .fill(line)
                .frame(height: 1)
                .padding(.vertical, 4)

        case let .table(headers, rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                            inlineText(header)
                                .font(.system(size: scaled(12), weight: .semibold))
                                .foregroundStyle(ink)
                                .padding(.vertical, 7)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                inlineText(cell)
                                    .font(.system(size: scaled(12.5)))
                                    .foregroundStyle(ink)
                                    .padding(.vertical, 6)
                            }
                        }
                        if rowIdx < rows.count - 1 {
                            Rectangle()
                                .fill(line.opacity(0.6))
                                .frame(height: 1)
                                .gridCellUnsizedAxes(.horizontal)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            }
            .background(elevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(line, lineWidth: 1)
            }
        }
    }

    private func inlineText(_ text: String) -> Text {
        Text(Self.inlineMarkdown(text))
    }

    /// Inline Markdown of one block (bold, italic, code, links); the raw text when it does not parse.
    static func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// How the user asked a chat reply for its Markdown source.
enum ChatReplyCopyTrigger: CaseIterable {
    case doubleClick
    /// The hover button and the context-menu item.
    case copyMarkdown
}

/// One assistant reply of a chat transcript, shared by every chat UI (ACP `AgentChatView` and app
/// chats over other providers) so replies look and copy the same everywhere:
/// - Markdown through `ChatMarkdownView` (headings, lists, tables, quotes, inline bold/italic/code,
///   fenced code with its own Copy), at `.chatTextScale(_:)`, with text selection;
/// - **double-click**, hover **Copy Markdown** and right-click **Copy Markdown** copy the exact
///   `markdown` source as plain text (`.string` only, never RTF/HTML);
/// - `status` (for example `"GENERATING · MODEL"`) shows the streaming line instead of the actions;
/// - `onRegenerate` adds **Regenerate** to the hover row and the context menu (pass it only for the
///   last reply, when the chat can regenerate);
/// - `activity` is shown above the text (ACP tool and thought disclosure).
/// An empty `markdown` shows "…" until the first text arrives.
public struct ChatAssistantReply<Activity: View>: View {
    private let markdown: String
    private let status: String?
    private let onRegenerate: (() -> Void)?
    private let pasteboard: NSPasteboard
    private let colors: ChatColors
    private let activity: Activity
    @Environment(\.chatTextScale) private var textScale
    @State private var hovered = false
    @State private var copiedSerial: Int?
    @State private var copySerial = 0

    public init(markdown: String, status: String? = nil, tokens: ThemeTokens, pasteboard: NSPasteboard = .general,
                onRegenerate: (() -> Void)? = nil, @ViewBuilder activity: () -> Activity) {
        self.init(markdown: markdown, status: status, colors: ChatColors(tokens: tokens), pasteboard: pasteboard,
                  onRegenerate: onRegenerate, activity: activity)
    }

    init(markdown: String, status: String?, colors: ChatColors, pasteboard: NSPasteboard = .general,
         onRegenerate: (() -> Void)?, @ViewBuilder activity: () -> Activity) {
        self.markdown = markdown
        self.status = status
        self.colors = colors
        self.pasteboard = pasteboard
        self.onRegenerate = onRegenerate
        self.activity = activity()
    }

    private func scaled(_ size: CGFloat) -> CGFloat { size * CGFloat(textScale) }

    /// Every copy action of the reply (double-click, hover and context-menu Copy Markdown):
    /// the exact Markdown source as plain text. Returns false when there is nothing to copy yet.
    @discardableResult
    func copy(_ trigger: ChatReplyCopyTrigger) -> Bool {
        guard !markdown.isEmpty else { return false }
        PlainPasteboard.copy(markdown, to: pasteboard)
        copySerial += 1
        let serial = copySerial
        copiedSerial = serial
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.3))
            if copiedSerial == serial { copiedSerial = nil }
        }
        return true
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            activity

            if markdown.isEmpty {
                Text("…")
                    .font(.system(size: scaled(13.5)))
                    .foregroundStyle(colors.muted)
            } else {
                ChatMarkdownView(
                    rawMarkdown: markdown,
                    ink: colors.ink,
                    muted: colors.muted,
                    accent: colors.accent,
                    elevated: colors.elevated,
                    line: colors.line,
                    scale: CGFloat(textScale)
                )
                .equatable()
            }

            if let status {
                StreamingStatusView(text: status, accent: colors.accent, ink: colors.ink, muted: colors.muted)
                    .padding(.top, 2)
            } else if copiedSerial != nil {
                ChatCopiedPill(colors: colors, scale: CGFloat(textScale))
            } else if hovered, !markdown.isEmpty {
                HStack(spacing: 6) {
                    ChatPillButton(title: "Copy Markdown", systemImage: "doc.on.doc", colors: colors,
                                   scale: CGFloat(textScale)) { copy(.copyMarkdown) }
                    if let onRegenerate {
                        ChatPillButton(title: "Regenerate", systemImage: "arrow.clockwise", colors: colors,
                                       scale: CGFloat(textScale), action: onRegenerate)
                    }
                }
            }
        }
        .padding(.leading, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { copy(.doubleClick) }
        .contextMenu {
            Button("Copy Markdown") { copy(.copyMarkdown) }
            if let onRegenerate {
                Button("Regenerate", action: onRegenerate)
            }
        }
        .help("Double-click to copy raw Markdown")
    }
}

extension ChatAssistantReply where Activity == EmptyView {
    public init(markdown: String, status: String? = nil, tokens: ThemeTokens, pasteboard: NSPasteboard = .general,
                onRegenerate: (() -> Void)? = nil) {
        self.init(markdown: markdown, status: status, tokens: tokens, pasteboard: pasteboard,
                  onRegenerate: onRegenerate) { EmptyView() }
    }
}

/// The small capsule action under a chat message (Copy Markdown, Regenerate).
struct ChatPillButton: View {
    let title: String
    let systemImage: String
    let colors: ChatColors
    let scale: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5 * scale))
                Text(title)
                    .font(.system(size: 10.5 * scale, weight: .medium))
            }
            .foregroundStyle(colors.muted)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(colors.elevated, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The confirmation that replaces a message's actions for a moment after a copy.
struct ChatCopiedPill: View {
    let colors: ChatColors
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 9.5 * scale, weight: .semibold))
            Text("Copied Markdown")
                .font(.system(size: 10.5 * scale, weight: .medium))
        }
        .foregroundStyle(colors.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(colors.accentSurface, in: Capsule())
    }
}
