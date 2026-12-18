import AppKit
import TingWidga

extension WidgetStyle {
    /// An explicit block dimension (including fit) takes precedence over the style.
    func dimensions(for root: WidgetDefinition?) -> (width: Double?, height: Double?) {
        (root?.width.isExplicit == true ? root?.width.points : width,
         root?.height.isExplicit == true ? root?.height.points : height)
    }
}

/// Per window, keep only the last font check. The window owns the previous snapshot and size.
struct WidgetMeasurement {
    private var checkedFont: NSFont?
    private var uniformASCII = false

    mutating func knownSize(widget: WidgetDefinition, snapshot: WidgetSnapshot,
                            previous: WidgetSnapshot?, size: CGSize) -> CGSize? {
        let style = snapshot.style
        let (width, height) = style.dimensions(for: widget)
        guard widget.width.minimum == nil, widget.width.maximum == nil,
              widget.height.minimum == nil, widget.height.maximum == nil else { return nil }
        if let width, let height { return CGSize(width: width, height: height) }

        guard let previous, !previous.style.hidden, size != .zero,
              previous.children == snapshot.children else { return nil }
        let old = previous.style
        guard old.font == style.font, old.fontSize == style.fontSize, old.fontWeight == style.fontWeight,
              old.width == style.width, old.height == style.height,
              old.horizontalPadding == style.horizontalPadding,
              old.verticalPadding == style.verticalPadding else { return nil }
        if previous.text == snapshot.text { return size }

        // A constrained width can change line breaks even at the same character count.
        guard width == nil, let before = previous.text, let after = snapshot.text,
              before.utf8.count == after.utf8.count,
              before.utf8.allSatisfy({ (32...126).contains($0) }),
              after.utf8.allSatisfy({ (32...126).contains($0) }),
              (style.fontWeight ?? .regular) == .regular, let name = style.font,
              let font = NSFont(name: name, size: style.fontSize ?? 13) else { return nil }
        if checkedFont != font {
            checkedFont = font
            uniformASCII = Self.hasUniformAdvances(font)
        }
        return uniformASCII ? size : nil
    }

    // Some patched monospace fonts lack the fixed-pitch flag. Check actual glyphs
    // and reject missing ones so fallback fonts cannot change the measured width.
    private static func hasUniformAdvances(_ font: NSFont) -> Bool {
        let chars = Array(UInt16(32)...126)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count) else { return false }
        var advances = [CGSize](repeating: .zero, count: chars.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, chars.count)
        return advances.allSatisfy { $0.width == advances[0].width }
    }
}
