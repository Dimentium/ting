import Foundation

/// Poppa settings: the hotkey and the look of a confetti burst. Missing or unknown values take the default,
/// numbers out of range the nearest bound. The emoji sets and palettes start as the defaults below and are
/// the user's to edit, rename or delete; the file holds them only once they differ. Emoji pieces take the
/// skin tone of Emojja (`emojja.skinTone`); an old `poppa.skinTone` key is ignored.
public struct PoppaSettings: Codable, Equatable, Sendable {
    public static let piecesRange: ClosedRange<Double> = 50...1000
    public static let gravityRange: ClosedRange<Double> = 100...2000
    public static let spreadRange: ClosedRange<Double> = 10...120
    public static let sizeRange: ClosedRange<Double> = 0.5...3

    public enum Shape: String, Codable, Sendable, CaseIterable {
        case mixed, paper, dots, streamers, stars, hearts
        /// The emoji set named by `emojiSet`.
        case emoji

        public static let drawn: [Shape] = [.mixed, .paper, .dots, .streamers, .stars, .hearts]

        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// Where a burst shows.
    public enum Screens: String, Codable, Sendable, CaseIterable {
        case all
        /// The screen under the pointer, where Ting's panels open too.
        case current

        public var title: String {
            switch self {
            case .all: "All screens"
            case .current: "Current screen"
            }
        }
    }

    /// A named list of emoji, `{"name": "Party", "emoji": "🎉🥳🎈"}`.
    public struct EmojiSet: Codable, Equatable, Sendable {
        public var name: String
        public var emoji: String

        public init(name: String, emoji: String) {
            self.name = name
            self.emoji = emoji
        }
    }

    /// A named color list, `{"name": "Brand", "colors": ["#0969DA", "#FFFFFF"]}`.
    public struct ColorSet: Codable, Equatable, Sendable {
        public var name: String
        public var colors: [String]

        public init(name: String, colors: [String]) {
            self.name = name
            self.colors = colors
        }
    }

    public static let defaultEmojiSets: [EmojiSet] = [
        EmojiSet(name: "Party", emoji: "🎉🥳🎈"),
        EmojiSet(name: "Halloween", emoji: "🎃👻🦇🕷️🍬🕸️"),
        EmojiSet(name: "Christmas", emoji: "🎄❄️⭐🎁🔔🎅"),
        EmojiSet(name: "Valentine's", emoji: "❤️💕💘🌹💌"),
        EmojiSet(name: "New Year", emoji: "🎆✨🥂🎉🎊"),
        EmojiSet(name: "Easter", emoji: "🥚🐣🌷🐰🐥"),
        EmojiSet(name: "St Patrick's", emoji: "☘️🍀🌈🪙🎩"),
        EmojiSet(name: "Lunar New Year", emoji: "🧧🏮🐉🧨🍊"),
        EmojiSet(name: "Diwali", emoji: "🪔✨🌸🎇🌼"),
    ]

    public static let defaultPalettes: [ColorSet] = [
        ColorSet(name: "Rainbow", colors: ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#AF52DE", "#FF2D55", "#5AC8FA"]),
        ColorSet(name: "Black & white", colors: ["#000000", "#FFFFFF"]),
        ColorSet(name: "Gold", colors: ["#FFD700", "#DAA520", "#B8860B", "#F5DEB3", "#FFFFFF"]),
        ColorSet(name: "Pastel", colors: ["#FFB3BA", "#FFDFBA", "#FFFFBA", "#BAFFC9", "#BAE1FF", "#E0BBFF"]),
    ]

    /// Global hotkey that fires Poppa. nil (default) means none.
    public var hotkey: Hotkey? = nil
    public var screens: Screens
    /// Pieces from each of the two cannons.
    public var pieces: Int
    /// Points per second squared.
    public var gravity: Double
    /// The cannon's cone, in degrees.
    public var spread: Double
    /// Piece size, as a multiple of the default.
    public var size: Double
    public var shape: Shape
    public var emojiSets: [EmojiSet]
    /// The set the Emoji shape throws, by name.
    public var emojiSet: String
    /// Colors for the drawn shapes.
    public var palettes: [ColorSet]
    /// The palette in use, by name.
    public var palette: String

    public init(screens: Screens = .all, pieces: Int = 300, gravity: Double = 650, spread: Double = 46, size: Double = 1,
                shape: Shape = .mixed, emojiSets: [EmojiSet] = defaultEmojiSets, emojiSet: String = "Party",
                palettes: [ColorSet] = defaultPalettes, palette: String = "Rainbow") {
        self.screens = screens
        self.pieces = Int(Self.clamp(Double(pieces), Self.piecesRange))
        self.gravity = Self.clamp(gravity, Self.gravityRange)
        self.spread = Self.clamp(spread, Self.spreadRange)
        self.size = Self.clamp(size, Self.sizeRange)
        self.shape = shape
        // An empty list means the defaults: there is always something to pick.
        self.emojiSets = emojiSets.isEmpty ? Self.defaultEmojiSets : emojiSets
        self.emojiSet = emojiSet
        self.palettes = palettes.isEmpty ? Self.defaultPalettes : palettes
        self.palette = palette
    }

    /// The selected set, else the first; nil when there are none.
    public var selectedEmojiSet: EmojiSet? {
        emojiSets.first { $0.name == emojiSet } ?? emojiSets.first
    }

    /// The selected palette, else the first; nil when there are none.
    public var selectedPalette: ColorSet? {
        palettes.first { $0.name == palette } ?? palettes.first
    }

    /// The emoji to throw, one per piece, or empty for a drawn shape. An empty or missing set throws 🎉.
    public var pieceEmoji: [String] {
        guard shape == .emoji else { return [] }
        let own = Self.emoji(in: selectedEmojiSet?.emoji ?? "")
        return own.isEmpty ? ["🎉"] : own
    }

    /// True when some emoji in the set can take a skin tone (people, hands); faces and objects cannot.
    /// The tone itself is Emojja's (`EmojjaSettings.skinTone`): one tone for every emoji Ting shows.
    public var takesSkinTone: Bool {
        pieceEmoji.contains { $0.unicodeScalars.contains { $0.properties.isEmojiModifierBase } }
    }

    /// The colors to draw with, as 0…1 components; none that parse means Rainbow.
    public var rgb: [(red: Double, green: Double, blue: Double)] {
        let parsed = (selectedPalette?.colors ?? []).compactMap(Self.rgb)
        return parsed.isEmpty ? Self.defaultPalettes[0].colors.compactMap(Self.rgb) : parsed
    }

    /// One emoji per character, skipping spaces and commas.
    public static func emoji(in text: String) -> [String] {
        text.filter { !$0.isWhitespace && $0 != "," }.map(String.init)
    }

    /// `#RRGGBB` values from text separated by commas or spaces, uppercased; what is not a color is skipped.
    public static func colors(in text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { part in
            guard rgb(String(part)) != nil else { return nil }
            let hex = part.uppercased()
            return hex.hasPrefix("#") ? hex : "#" + hex
        }
    }

    /// `#RRGGBB` or `RRGGBB`.
    public static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        let clean = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard clean.count == 6, let value = Int(clean, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    private enum CodingKeys: String, CodingKey {
        case hotkey, screens, pieces, gravity, spread, size, shape, emojiSets, emojiSet, palettes, palette
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PoppaSettings()
        self.init(screens: (try? c.decodeIfPresent(Screens.self, forKey: .screens)) ?? d.screens,
                  pieces: (try? c.decodeIfPresent(Int.self, forKey: .pieces)) ?? d.pieces,
                  gravity: (try? c.decodeIfPresent(Double.self, forKey: .gravity)) ?? d.gravity,
                  spread: (try? c.decodeIfPresent(Double.self, forKey: .spread)) ?? d.spread,
                  size: (try? c.decodeIfPresent(Double.self, forKey: .size)) ?? d.size,
                  shape: (try? c.decodeIfPresent(Shape.self, forKey: .shape)) ?? d.shape,
                  emojiSets: (try? c.decodeIfPresent([EmojiSet].self, forKey: .emojiSets)) ?? d.emojiSets,
                  emojiSet: (try? c.decodeIfPresent(String.self, forKey: .emojiSet)) ?? d.emojiSet,
                  palettes: (try? c.decodeIfPresent([ColorSet].self, forKey: .palettes)) ?? d.palettes,
                  palette: (try? c.decodeIfPresent(String.self, forKey: .palette)) ?? d.palette)
        hotkey = try c.decodeIfPresent(Hotkey.self, forKey: .hotkey)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let hotkey {
            try c.encode(hotkey, forKey: .hotkey)
        } else {
            try c.encodeNil(forKey: .hotkey)
        }
        try c.encode(screens, forKey: .screens)
        try c.encode(pieces, forKey: .pieces)
        try c.encode(gravity, forKey: .gravity)
        try c.encode(spread, forKey: .spread)
        try c.encode(size, forKey: .size)
        try c.encode(shape, forKey: .shape)
        if emojiSets != Self.defaultEmojiSets { try c.encode(emojiSets, forKey: .emojiSets) }
        try c.encode(emojiSet, forKey: .emojiSet)
        if palettes != Self.defaultPalettes { try c.encode(palettes, forKey: .palettes) }
        try c.encode(palette, forKey: .palette)
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
