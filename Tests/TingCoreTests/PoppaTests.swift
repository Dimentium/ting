import Foundation
import Testing
@testable import TingCore

struct PoppaTests {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    @Test func takesDefaultsAndBounds() throws {
        let config = try decode(#"{"poppa":{"pieces":5000,"gravity":"heavy","shape":"cubes","spread":1,"screens":"left"}}"#)
        #expect(config.poppa == PoppaSettings(pieces: 1000, spread: 10))
        #expect(PoppaSettings(gravity: 0).gravity == 100)
        #expect(PoppaSettings(size: 9).size == 3)
        #expect(try decode("{}").poppa == PoppaSettings())
    }

    @Test func startsWithTheHolidaysAndPalettes() {
        let s = PoppaSettings()
        #expect(s.emojiSets.map(\.name).contains("Halloween") && s.palettes.map(\.name).contains("Gold"))
        #expect(s.pieceEmoji.isEmpty && s.rgb.count == 8)
        #expect(PoppaSettings(shape: .emoji, emojiSet: "Christmas").pieceEmoji.contains("❄️"))
    }

    @Test func emojiAndColorsFallBack() {
        let sets = [PoppaSettings.EmojiSet(name: "Party", emoji: "🎉"),
                    PoppaSettings.EmojiSet(name: "Mix", emoji: "🐱, 👍🏽 🏳️‍🌈")]
        #expect(PoppaSettings(shape: .emoji, emojiSets: sets, emojiSet: "Mix").pieceEmoji == ["🐱", "👍🏽", "🏳️‍🌈"])
        #expect(PoppaSettings(shape: .emoji, emojiSets: sets, emojiSet: "Gone").pieceEmoji == ["🎉"])
        #expect(PoppaSettings(shape: .emoji, emojiSets: []).emojiSets == PoppaSettings.defaultEmojiSets)
        #expect(PoppaSettings(shape: .emoji, emojiSets: [.init(name: "Blank", emoji: " ")]).pieceEmoji == ["🎉"])
        let brand = [PoppaSettings.ColorSet(name: "Brand", colors: ["#ff0000", "nope"])]
        #expect(PoppaSettings(palettes: brand, palette: "Gone").rgb.count == 1)
        #expect(PoppaSettings(palettes: []).palettes == PoppaSettings.defaultPalettes)
        #expect(PoppaSettings.colors(in: "ff0000, #00ff00 nope") == ["#FF0000", "#00FF00"])
    }

    @Test func skinToneGoesOnEveryPartThatTakesOne() {
        #expect(EmojjaSkinTone.dark.apply(to: "👍") == "👍🏿")
        #expect(EmojjaSkinTone.light.apply(to: "👍🏿") == "👍🏻")
        #expect(EmojjaSkinTone.none.apply(to: "👍🏿") == "👍")
        #expect(EmojjaSkinTone.medium.apply(to: "🎉") == "🎉")
        #expect(EmojjaSkinTone.medium.apply(to: "☝️") == "☝🏽")
        #expect(EmojjaSkinTone.mediumDark.apply(to: "🧑‍🎄") == "🧑🏾‍🎄")
        #expect(!PoppaSettings(shape: .emoji, emojiSet: "Party").takesSkinTone)
        #expect(PoppaSettings(shape: .emoji, emojiSet: "Christmas").takesSkinTone)
    }

    @Test func savesEverythingAndOnlyOwnSets() throws {
        var config = Config()
        config.poppa = PoppaSettings(screens: .current, pieces: 100, shape: .stars, palette: "Gold")
        config.poppa.hotkey = Hotkey(string: "ctrl+option+p")
        config.items = [.open("p", "Confetti", .poppa)]
        var json = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        #expect(!json.contains("emojiSets") && !json.contains("palettes"))
        #expect(try decode(json) == config)
        config.poppa.palettes = [.init(name: "Brand", colors: ["#0969DA"])]
        json = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        #expect(try decode(json) == config)
    }

    @Test func emojjaToneIsTheOnlyTone() throws {
        let config = try decode(#"{"emojja":{"skinTone":"dark"},"poppa":{"skinTone":"light","shape":"emoji"}}"#)
        #expect(config.emojja.skinTone == .dark)
        #expect(config.poppa.shape == .emoji)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any]
        let poppa = try #require(saved?["poppa"] as? [String: Any])
        #expect(poppa["skinTone"] == nil)
        #expect(poppa["shape"] as? String == "emoji")
        #expect((saved?["emojja"] as? [String: Any])?["skinTone"] as? String == "dark")
        #expect(try decode(#"{"poppa":{"skinTone":"dark"}}"#).emojja.skinTone == .none)
    }

    @Test func hotkeyIsReservedAndYieldsToOtherLaunchers() throws {
        let key = try #require(Hotkey(string: "ctrl+option+p"))
        var config = Config()
        config.poppa.hotkey = key
        #expect(HotkeyAssignments(config).launchers[.poppa] == key)
        #expect(AppShortcutRules.reservedProblem(for: key, in: config) == .poppa)
        #expect(WindowShortcutRules.problem(for: key, command: .leftHalf, in: config) == .poppa)
        config.emojja.hotkey = key
        #expect(HotkeyAssignments(config).launchers[.poppa] == nil)
        #expect(HotkeyAssignments(config).issues.contains { $0.kind == .poppaHotkeyConflict })
    }
}
