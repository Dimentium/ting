import AppKit
import BobukCore
import SwiftUI
import BobukUI
import BobukUpdates

// Offline, invisible windows: no activation, live websites, key presses or user settings.
@MainActor func render(width: CGFloat, dark: Bool, output: URL) throws {
    let palette = PickerPalette(surface: dark ? NSColor(calibratedWhite: 0.12, alpha: 1) : NSColor(calibratedWhite: 0.96, alpha: 1),
        text: dark ? .white : .black, secondary: dark ? .lightGray : .darkGray,
        accent: dark ? NSColor.systemOrange : NSColor.systemBlue, border: .gray,
        badgeInk: dark ? .black : .white)
    let aliases = ["HA", "NOTES", "A-VERY-LONG-ALIAS"]
    let badgeWidth = PickerMetrics.badgeWidth(for: aliases)
    let content = VStack(alignment: .leading, spacing: 0) {
        PickerSearchField(text: .constant("notes"), placeholder: "Alias or address",
                          accessibilityLabel: "Search demo items", palette: palette).padding(16)
        Divider()
        VStack(spacing: 0) {
            ForEach(Array(aliases.enumerated()), id: \.element) { index, alias in
                PickerRow(selected: index == 1, palette: palette) {
                    HStack(spacing: PickerMetrics.columnSpacing) {
                        PickerBadge(alias, width: badgeWidth, palette: palette)
                        Text(AttributedString.highlighting(["Home Control", "Project Notes", "Long labels stay inside the row"][index],
                                                            query: "notes", color: Color(nsColor: palette.accent)))
                            .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                }
            }
            PickerRow(selected: false, palette: palette) {
                HStack(spacing: PickerMetrics.columnSpacing) {
                    PickerBadge("↺", width: badgeWidth, palette: palette, emphasized: false)
                    Text("https://example.com/demo").font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }.padding(.horizontal, 6).padding(.vertical, 4)
        Divider()
        ShortcutFooter([.init("↩", "open in this profile"), .init("⌘↩", "new window"),
                        .init("↑↓", "choose"), .init("⌘C", "copy URL"), .init("esc", "close")],
                       palette: palette, onSettings: {})
            .padding(16)
    }
    .foregroundStyle(Color(nsColor: palette.text))
    .padding(.top, PickerMetrics.accentHeight)
    .frame(width: width)
    .pickerPanel(palette: palette)
    let hosting = NSHostingView(rootView: content)
    let size = hosting.fittingSize
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = hosting
    hosting.setFrameSize(size)
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

/// A window in the shared shell: accent, strip with close (left) and app buttons (right), body.
@MainActor func renderWindow(dark: Bool, output: URL) throws {
    let palette = PickerPalette.bobukAmber
    let back = StripButton(glyph: .back, label: "Back · ⌘←")
    let start = StripButton(glyph: .start, label: "Start page")
    let forward = StripButton(glyph: .forward, label: "Forward · ⌘→")
    forward.isEnabled = false
    let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), style: palette.chromeStyle,
                              trailing: [back, start, forward], showsTitle: true)
    window.title = "Demo Settings"
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.setContent(VStack(alignment: .leading, spacing: 12) {
        MonoLabel("General").foregroundStyle(Color(nsColor: palette.secondary))
        Text("Window controls live in the strip. Content never draws its own close button.")
            .foregroundStyle(Color(nsColor: palette.text))
        HStack(spacing: 4) {
            ForEach(Glyph.allCases, id: \.self) { glyph in
                GlyphImage(glyph, size: 14).foregroundStyle(Color(nsColor: palette.text)).frame(width: 24, height: 24)
            }
        }
        HStack {
            Button("Cancel") {}.buttonStyle(QuietButtonStyle(palette: palette))
            Button("Save") {}.buttonStyle(QuietButtonStyle(palette: palette, prominent: true))
            GlyphButton(.close, label: "Dismiss", palette: palette) {}
        }
        Spacer()
    }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Color(nsColor: palette.surface)))
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

/// A themed settings window built with `ChromeWindow(theme:)`, `ThemeSettingsSection` and `.themedSurface`.
@MainActor func renderThemedSettings(preset: ThemePreset, dark: Bool, output: URL) throws {
    let suite = UserDefaults(suiteName: "bobukkit-gallery-\(UUID().uuidString)")!
    let store = ThemeStore(defaults: suite, defaultAppearance: dark ? .dark : .light,
                           defaultPreset: preset, appliesToApplication: false)
    let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), theme: store,
                              resizable: false, showsTitle: true)
    window.title = "Settings — \(preset.title)"
    window.setContent(
        VStack(alignment: .leading, spacing: 14) {
            ThemeSettingsSection(theme: store)
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedSurface(store)
    )
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

/// A minimalist ACP chat window built with `ChromeWindow(theme:)` and `AgentChatView`.
@MainActor func renderChat(preset: ThemePreset, dark: Bool, scale: Double = 1, sendKey: ChatSendKey = .commandReturn,
                            output: URL) throws {
    let suite = UserDefaults(suiteName: "bobukkit-gallery-chat-\(UUID().uuidString)")!
    let store = ThemeStore(defaults: suite, defaultAppearance: dark ? .dark : .light,
                           defaultPreset: preset, appliesToApplication: false)
    let session = AgentChatSession(makeClient: { throw ACPError.disconnected })
    let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420), theme: store,
                              trailing: [StripButton(glyph: .plus, label: "New chat"),
                                         StripButton(glyph: .settings, label: "Settings · ⌘,")],
                              showsTitle: true)
    window.title = "Agent Chat"
    window.setContent(
        AgentChatView(
            session: session,
            agent: "Local agent",
            intro: "Text-only session without file access.",
            starters: ["Draft a rule for PDF invoices", "Summarize recent changes"],
            sandboxed: .constant(true),
            tokens: store.tokens
        )
        .chatTextScale(scale)
        .chatSendKey(sendKey)
        .themedSurface(store)
    )
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

/// Assistant replies built with `ChatAssistantReply`: a finished Markdown reply and a streaming one.
@MainActor func renderReply(preset: ThemePreset, dark: Bool, scale: Double = 1, output: URL) throws {
    let tokens = ThemeTokens(colors: preset.colors(dark: dark))
    let sample = """
    ## Plan for the invoice rule

    The rule matches **PDF invoices** from known senders and files them by month.

    - Match the sender with **one** regular expression
    - Keep the original name in `notes`
    1. Read the date from the first page
    2. Move the file to `Invoices/2026-12`

    ```swift
    let folder = "Invoices/\\(year)-\\(month)"
    ```
    """
    let content = VStack(alignment: .leading, spacing: 18) {
        ChatAssistantReply(markdown: sample, tokens: tokens, onRegenerate: {})
        ChatAssistantReply(markdown: "Reading the **first page** of each invoice…", status: "GENERATING · DEMO MODEL",
                           tokens: tokens)
    }
    .chatTextScale(scale)
    .padding(20)
    .frame(width: 460, alignment: .topLeading)
    .background(tokens.panelColor)
    let hosting = NSHostingView(rootView: content)
    let size = hosting.fittingSize
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = hosting
    hosting.setFrameSize(size)
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

@MainActor func renderAgentSettings(preset: ThemePreset, dark: Bool, output: URL) throws {
    let suite = UserDefaults(suiteName: "bobukkit-gallery-agent-settings-\(UUID().uuidString)")!
    let store = ThemeStore(defaults: suite, defaultAppearance: dark ? .dark : .light,
                           defaultPreset: preset, appliesToApplication: false)
    let prefs = AgentChatPreferences(defaults: suite, defaultAgent: .antigravity)
    prefs.model = "gemini-4-neon"
    prefs.effort = "medium"
    let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 270), theme: store,
                              resizable: false, showsTitle: true)
    window.title = "AI Agent"
    window.setContent(
        VStack(alignment: .leading, spacing: 14) {
            ThemedSection("AI Agent", tokens: store.tokens) {
                AgentSettingsSection(preferences: prefs, tokens: store.tokens, autoProbe: false)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedSurface(store)
    )
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

/// A stack of three toasts (confirmation, warning, error), newest at the bottom.
@MainActor func renderToasts(preset: ThemePreset, dark: Bool, output: URL) throws {
    let suite = UserDefaults(suiteName: "bobukkit-gallery-toasts-\(UUID().uuidString)")!
    let store = ThemeStore(defaults: suite, defaultAppearance: dark ? .dark : .light,
                           defaultPreset: preset, appliesToApplication: false)
    var stack = ToastStack()
    stack.push("Copied to the clipboard", at: 0)
    stack.push("Copied, not pasted: the window closed", kind: .warning, at: 1)
    stack.push("Could not open the event. Check My Schedule.", kind: .error, at: 2)
    let mark = AnyView(Circle().fill(Color(nsColor: store.pickerPalette.accent)).frame(width: 10, height: 10))
    let content = VStack(spacing: ToastMetrics.spacing - 2 * ToastMetrics.margin) {
        ForEach(stack.entries) { entry in
            ToastCapsule(message: entry.message, kind: entry.kind,
                         indicator: entry.kind == .error ? .failure : nil, palette: store.pickerPalette, mark: mark)
        }
    }
        .background(Color(nsColor: dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.86, alpha: 1)))
    let hosting = NSHostingView(rootView: content)
    let size = hosting.fittingSize
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = store.chromeAppearance
    window.contentView = hosting
    hosting.setFrameSize(size)
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path)
}

/// The toast capsule with a status indicator: a running task and the same task completed. The two
/// renders must have the same size: the indicator square does not change with its kind.
@MainActor func renderToast(indicator: ToastIndicator, message: String, dark: Bool, output: URL) throws -> CGSize {
    let palette = PickerPalette.bobukAmber
    let mark = AnyView(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: palette.accent)).frame(width: 12, height: 12))
    let hosting = NSHostingView(rootView: ToastCapsule(message: message, indicator: indicator, palette: palette, mark: mark))
    let size = hosting.fittingSize
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = hosting
    hosting.setFrameSize(size)
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
    window.close()
    print(output.path, "\(Int(size.width))×\(Int(size.height))")
    return size
}

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/bobukkit-gallery", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
try MainActor.assumeIsolated {
    _ = NSApplication.shared
    for dark in [false, true] {
        for width in [CGFloat(340), 560] {
            try render(width: width, dark: dark, output: output.appendingPathComponent("picker-\(dark ? "dark" : "light")-\(Int(width)).png"))
        }
        try renderWindow(dark: dark, output: output.appendingPathComponent("window-\(dark ? "dark" : "light").png"))
    }
    let running = try renderToast(indicator: .progress, message: "Backup Photos", dark: false,
                                  output: output.appendingPathComponent("toast-running.png"))
    let completed = try renderToast(indicator: .success, message: "Backup Photos", dark: false,
                                    output: output.appendingPathComponent("toast-completed.png"))
    precondition(running == completed, "toast capsule size changed with its indicator")
    for id in ["amber", "catppuccin", "kanagawa", "flexoki"] {
        if let preset = ThemePreset.named(id) {
            try renderThemedSettings(preset: preset, dark: true, output: output.appendingPathComponent("theme-\(id)-dark.png"))
            try renderThemedSettings(preset: preset, dark: false, output: output.appendingPathComponent("theme-\(id)-light.png"))
        }
    }
    if let sage = ThemePreset.named("sage") {
        try renderChat(preset: sage, dark: false, output: output.appendingPathComponent("chat-light.png"))
        try renderChat(preset: sage, dark: true, output: output.appendingPathComponent("chat-dark.png"))
        try renderChat(preset: sage, dark: false, scale: 1.5, sendKey: .return,
                       output: output.appendingPathComponent("chat-light-150.png"))
        try renderAgentSettings(preset: sage, dark: false, output: output.appendingPathComponent("agent-settings-light.png"))
        try renderReply(preset: sage, dark: false, output: output.appendingPathComponent("reply-light.png"))
        try renderReply(preset: sage, dark: true, output: output.appendingPathComponent("reply-dark.png"))
        try renderReply(preset: sage, dark: false, scale: 1.5, output: output.appendingPathComponent("reply-light-150.png"))
    }
    if let amber = ThemePreset.named("amber") {
        try renderToasts(preset: amber, dark: false, output: output.appendingPathComponent("toasts-light.png"))
        try renderToasts(preset: amber, dark: true, output: output.appendingPathComponent("toasts-dark.png"))
    }
}
