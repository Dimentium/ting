import Foundation
import Testing
@testable import TingCore

@Suite struct ConfigCodecTests {
    private func decode(_ json: String) throws -> Config { try ConfigCodec.decode(Data(json.utf8)) }

    @Test func extendedKeysAndAnyMenuKey() throws {
        let c = try decode(#"{"extendedKeys": true, "leader": "cmd+stop", "items": [{"key": "Again", "items": [{"key": "[", "url": "https://example.com"}, {"key": "tab", "url": "https://example.com"}]}]}"#)
        #expect(c.extendedKeys)
        #expect(c.leader?.display == "⌘Stop")
        #expect(c.items.first?.key == "again")
        #expect(c.items.first?.children?.map(\.key) == ["[", "tab"])
        let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c))
        #expect(again == c)
    }

    @Test func defaults() throws {
        let c = try decode("{}")
        #expect(c == Config())
        #expect(c.version == 1)
        #expect(c.leader == nil)
        #expect(c.showDelay == 0)
        #expect(c.unknownKey == .shake)
        #expect(c.appearance == .dark)
        #expect(c.theme == ThemePaletteConfig(preset: .amber))
        #expect(!c.launchAtLogin)
        #expect(c.showMenuBarIcon)
        #expect(c.showPanelHeader)
        #expect(c.playSound)
        #expect(!c.extendedKeys)
        #expect(c.sound == "Purr")
        #expect(c.soundVolume == 0.5)
        #expect(!c.wakeSoundOutput)
        #expect(!c.appHotkeysToggle)
        #expect(try decode(#"{"appHotkeysToggle":true}"#).appHotkeysToggle)
        #expect(Config().sound == "Purr")
        #expect(Config().soundVolume == 0.5)
        #expect(c.items.isEmpty)
        #expect(c.launcha == LaunchaSettings())
        #expect(c.launcha.hotkey == nil)
        #expect(c.launcha.doubleTap)
        #expect(c.launcha.doubleTapWindow == 0.3)
        #expect(c.launcha.calculator)
        #expect(c.launcha.converter)
        #expect(c.microApps == MicroAppsSettings())
        #expect(c.microApps.maxTimeout == 300)
        #expect(c.microApps.resultWidth == 580)
        #expect(c.microApps.resultTextSize == 13)
        #expect(c.widga == WidgaSettings())
        #expect(!c.widga.enabled)
        #expect(c.schedule == ScheduleSettings())
        #expect(c.schedule.calendars == nil)
        #expect(c.schedule.selectaPosition == .bottom)
        #expect(c.schedule.openTarget == .mySchedule)
        #expect(c.schedule.openShortcut == Hotkey(string: "cmd+return"))
        #expect(c.schedule.joinShortcut == Hotkey(string: "return"))
    }

    @Test func selectaWidgetActionsRoundTrip() throws {
        let config = try decode(#"{"items":[{"key":"w","items":[{"key":"a","widget":"widga"},{"key":"c","widget":"clock"}]}]}"#)
        #expect(config.items.first?.children?.map(\.action) == [.widget("widga"), .widget("clock")])
        #expect(ConfigValidator.bindingIssues(in: config).isEmpty)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
        #expect(throws: ConfigError.self) { try decode(#"{"items":[{"key":"w","widget":"clock","open":"windows"}]}"#) }
        for id in ["*", "center", "screen", ""] {
            var invalid = config
            invalid.items = [.widget("w", "", id)]
            #expect(ConfigValidator.bindingIssues(in: invalid).map(\.kind) == [.invalidWidget])
        }
    }

    @Test func widgaAndWindowSettingsRoundTripTogether() throws {
        let config = try decode("""
        {
          "widga": {"enabled": true, "disabled": ["weather"]},
          "windowSwitch": {"hotkey": "ctrl+option+1"},
          "windowManagement": {"layouts": [{"name": "Work", "windows": []}]}
        }
        """)
        #expect(config.widga.enabled)
        #expect(config.windowSwitch.hotkey != nil)
        #expect(config.windowManagement.layouts.first?.name == "Work")
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }

    @Test func widgaSettingsAreOptionalAndNormalizeDisabledIDs() throws {
        #expect(try decode(#"{"widga":{}}"#).widga == WidgaSettings())
        var config = try decode(#"{"quicklinks":[{"name":"Docs","link":"~/Documents"}],"widga":{"enabled":true,"disabled":["weather","clock","weather"],"suppressedFailures":["weather","weather"]}}"#)
        #expect(config.quicklinks.first?.name == "Docs")
        #expect(config.widga.enabled)
        #expect(config.widga.disabled == ["clock", "weather"])
        #expect(config.widga.isEnabled("job"))
        #expect(!config.widga.isEnabled("clock"))
        #expect(config.widga.suppressedFailures == ["weather"])
        #expect(config.widga.isFailureSuppressed("weather"))
        config.widga.setFailureSuppressed(false, for: "weather")
        config.widga.setFailureSuppressed(true, for: "clock")
        #expect(config.widga.suppressedFailures == ["clock"])
        config.widga.setEnabled(true, for: "clock")
        config.widga.setEnabled(false, for: "job")
        #expect(config.widga.disabled == ["job", "weather"])
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
        #expect(throws: ConfigError.self) { try decode(#"{"widga":{"enabled":"yes"}}"#) }
    }
    /// ⇧ with a key is a key of its own; "T" stays "t" (#73).
    @Test func shiftKeysAreDistinctBindings() throws {
        let config = try decode(#"""
        {"items": [{"key": "t", "app": "net.kovidgoyal.kitty"}, {"key": "Shift+T", "app": "ru.keepcoder.Telegram"},
                   {"key": "b", "items": [{"key": "s", "app": "com.apple.Safari"}]}, {"key": "shift+b", "app": "com.apple.Safari"}]}
        """#)
        #expect(config.items.map(\.key) == ["t", "shift+t", "b", "shift+b"])
        #expect(ConfigValidator.bindingIssues(in: config).isEmpty)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
        let same = try decode(#"{"items": [{"key": "t", "url": "https://a"}, {"key": "T", "url": "https://b"}]}"#)
        #expect(ConfigValidator.bindingIssues(in: same).map(\.kind) == [.duplicateKey])
    }

    /// Bindings and window shortcuts from a newer Ting load, do not run, and are saved unchanged (#68).
    @Test func newerTingActionsAreKept() throws {
        let config = try decode(#"""
        {"items": [
          {"key": "a", "label": "Wide", "window": "cycle-everything"},
          {"key": "b", "open": "future-panel"},
          {"key": "c", "label": "Later", "teleport": "home"},
          {"key": "d", "window": "left-half"}
        ],
        "windowManagement": {"shortcuts": [
          {"command": "left-half", "hotkey": "ctrl+option+left"},
          {"command": "cycle-everything", "hotkey": "ctrl+option+c"}
        ]}}
        """#)
        #expect(config.items.map(\.action) == [.unsupported(field: "window", value: "cycle-everything"),
                                               .unsupported(field: "open", value: "future-panel"),
                                               .unsupported(field: "teleport", value: "home"),
                                               .window(.leftHalf)])
        #expect(config.windowManagement.shortcuts.map(\.command) == [.leftHalf])
        #expect(config.windowManagement.unsupportedShortcuts.map(\.command) == ["cycle-everything"])
        let issues = ConfigValidator.bindingIssues(in: config).filter { $0.kind == .needsNewerTing }
        #expect(issues.count == 4)
        #expect(issues.first?.sequence == ["a"])
        let text = String(decoding: ConfigCodec.encode(config), as: UTF8.self)
        for written in [#""window" : "cycle-everything""#, #""open" : "future-panel""#, #""teleport" : "home""#,
                        #""command" : "cycle-everything""#] {
            #expect(text.contains(written), "\(written)")
        }
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
        // Still an error: no action at all, or two.
        #expect(throws: ConfigError.self) { try decode(#"{"items": [{"key": "a"}]}"#) }
        #expect(throws: ConfigError.self) { try decode(#"{"items": [{"key": "a", "app": "com.x", "url": "https://x"}]}"#) }
        #expect(throws: ConfigError.self) { try decode(#"{"items": [{"key": "a", "foo": "x", "bar": "y"}]}"#) }
    }

    /// An app without a bundle identifier is bound by its path (#77).
    @Test func appBindingByPath() throws {
        #expect(Item.appPath("com.apple.Safari") == nil)
        #expect(Item.appPath("") == nil)
        #expect(Item.appPath("/Applications/Some App.app") == "/Applications/Some App.app")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(Item.appPath("~/Applications/Some App.app") == home + "/Applications/Some App.app")
        var config = Config()
        config.items = [.app("a", "Applet", "~/Applications/Some App.app")]
        let decoded = try ConfigCodec.decode(ConfigCodec.encode(config))
        #expect(decoded.items == config.items)
        #expect(ConfigValidator.validate(decoded).allSatisfy { $0.sequence.isEmpty }, "No issue with the binding")
    }

    @Test func panelTextScaleIsClampedAndWrittenOnlyWhenChanged() throws {
        #expect(try decode(#"{"leader":"f13"}"#).textScale == 1)
        #expect(try decode(#"{"textScale":1.5}"#).textScale == 1.5)
        #expect(try decode(#"{"textScale":5}"#).textScale == 2)
        #expect(try decode(#"{"textScale":0.1}"#).textScale == 0.8)
        let root = try #require(try JSONSerialization.jsonObject(with: ConfigCodec.encode(Config())) as? [String: Any])
        #expect(root["textScale"] == nil)
        var large = Config()
        large.textScale = 1.3
        #expect(try ConfigCodec.decode(ConfigCodec.encode(large)).textScale == 1.3)
    }

    @Test func pauseLeaderAlias() throws {
        let c = try decode(#"{"leader":"pause"}"#)
        #expect(c.leader == .combo(keyCode: 113, modifiers: []))
        #expect(!ConfigValidator.validate(c).map(\.kind).contains(.missingLeader))
        #expect(!ConfigValidator.validate(c).map(\.kind).contains(.invalidLeader))
    }
    @Test func launchaCompatibility() throws {
        // A 0.2.x file without "launcha" gets the defaults and keeps everything else.
        let old = try decode(#"{"version":1,"leader":"f13","showDelay":0.5,"showPanelHeader":false,"items":[{"key":"s","label":"Safari","app":"com.apple.Safari"}]}"#)
        #expect(old.launcha == LaunchaSettings())
        #expect(old.microApps == MicroAppsSettings())
        #expect(old.leader == Hotkey(string: "f13"))
        #expect(!old.showPanelHeader)
        #expect(old.items == [.app("s", "Safari", "com.apple.Safari")])
        #expect(try decode(#"{"launcha":{}}"#).launcha == LaunchaSettings())
        #expect(try decode(#"{"launcha":{"hotkey":null}}"#).launcha.hotkey == nil)
        let custom = try decode(#"{"launcha":{"hotkey":"cmd+space","doubleTap":false,"doubleTapWindow":0.45,"future":1}}"#)
        #expect(custom.launcha.hotkey == .combo(keyCode: 49, modifiers: .command))
        #expect(!custom.launcha.doubleTap)
        #expect(custom.launcha.doubleTapWindow == 0.45)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(custom)) == custom)
        #expect(try decode(#"{"launcha":{"doubleTapWindow":0}}"#).launcha.doubleTapWindow == 0.1)
        #expect(try decode(#"{"launcha":{"doubleTapWindow":5}}"#).launcha.doubleTapWindow == 1.0)
        // The calculator is on in a 0.6 file without the key, and can be turned off.
        #expect(try decode(#"{"launcha":{"doubleTap":true}}"#).launcha.calculator)
        let off = try decode(#"{"launcha":{"calculator":false}}"#)
        #expect(!off.launcha.calculator)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(off)) == off)
        // So is the converter, in a 0.7.0 file.
        #expect(try decode(#"{"launcha":{"calculator":true}}"#).launcha.converter)
        let noConverter = try decode(#"{"launcha":{"converter":false}}"#)
        #expect(!noConverter.launcha.converter && noConverter.launcha.calculator)
        #expect(!Config().launcha.systemSettings)
        #expect(try decode(#"{"launcha":{"systemSettings":true}}"#).launcha.systemSettings)
        #expect(!Config().launcha.shortcuts)
        #expect(try decode(#"{"launcha":{"shortcuts":true}}"#).launcha.shortcuts)
        // Ranking by app use is off and has no running-app preference in older files.
        let older = try decode(#"{"launcha":{"calculator":true}}"#).launcha
        #expect(!older.appSwitching && older.runningApps == .any)
        let ranked = try decode(#"{"launcha":{"appSwitching":true,"runningApps":"lower"}}"#).launcha
        #expect(ranked.appSwitching && ranked.runningApps == .lower)
        #expect(try decode(#"{"launcha":{"runningApps":"sideways"}}"#).launcha.runningApps == .any)
        var settings = LaunchaSettings()
        settings.appSwitching = true
        settings.runningApps = .higher
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(LaunchaSettings.self, from: data) == settings)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(noConverter)) == noConverter)
        // A modifier on its own parses, so the validator can report it.
        #expect(try decode(#"{"launcha":{"hotkey":"right-option"}}"#).launcha.hotkey == .modifierTap(.rightOption))
        let text = String(decoding: ConfigCodec.encode(Config()), as: UTF8.self)
        #expect(text.contains(#""hotkey" : null"#))
    }
    @Test func panelHeaderCompatibility() throws {
        #expect(try decode(#"{"leader":"home"}"#).showPanelHeader)
        #expect(try decode(#"{"showPanelHeader":true}"#).showPanelHeader)
        let hidden = try decode(#"{"showPanelHeader":false}"#)
        #expect(!hidden.showPanelHeader)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(hidden)) == hidden)
    }
    @Test func themeCompatibility() throws {
        // Older files without "theme" default to Amber, and "system" appearance is accepted.
        let old = try decode(#"{"version":1,"appearance":"light"}"#)
        #expect(old.appearance == .light)
        #expect(old.theme == ThemePaletteConfig(preset: .amber))

        var custom = Config()
        custom.appearance = .system
        custom.theme.applyPreset(ThemePreset.named("kanagawa")!)
        custom.theme.setAccent("#ff5500", dark: true)
        let roundTripped = try ConfigCodec.decode(ConfigCodec.encode(custom))
        #expect(roundTripped.appearance == .system)
        #expect(roundTripped.theme == custom.theme)
    }
    @Test func soundCompatibility() throws {
        // A file without "sound" and "soundVolume" plays the default sound at half volume.
        let old = try decode(#"{"version":1,"playSound":false,"showPanelHeader":false}"#)
        #expect(old.sound == "Purr")
        #expect(old.soundVolume == 0.5)
        #expect(!old.playSound)
        #expect(!old.wakeSoundOutput)
        let custom = try decode(#"{"sound":"Glass","soundVolume":0.8,"wakeSoundOutput":true}"#)
        #expect(custom.sound == "Glass")
        #expect(custom.soundVolume == 0.8)
        #expect(custom.wakeSoundOutput)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(custom)) == custom)
        // An unknown name is kept as written; the app falls back to the default sound when playing.
        #expect(try decode(#"{"sound":"Nope"}"#).sound == "Nope")
    }
    @Test(arguments: [-1.0, 0.0, 0.25, 1.0, 7.0]) func soundVolumeClamping(_ volume: Double) throws {
        #expect(try decode("{\"soundVolume\":\(volume)}").soundVolume == min(1, max(0, volume)))
    }
    @Test func exampleAndItemProperties() throws {
        let c = try decode(#"{"items":[{"key":"A","label":"Apps","items":[{"key":"s","app":"com.apple.Safari"},{"key":"g","label":"GitHub","url":"https://github.com","future":42}]}],"future":true}"#)
        let children: [Item] = [.app("s", "", "com.apple.Safari"), .url("g", "GitHub", "https://github.com")]
        #expect(c.items == [.group("a", "Apps", children)])
        #expect(c.items[0].isGroup)
        #expect(c.items[0].children == children)
        #expect(!children[0].isGroup)
        #expect(children[0].children == nil)
        #expect(!children[1].isGroup)
        #expect(children[1].children == nil)
    }
    @Test(arguments: [
        "not JSON", "[]", #"{"items":[{"key":"a"}]}"#,
        #"{"items":[{"key":"a","app":"x","url":"https://x"}]}"#,
        #"{"items":[{"key":"a","items":[],"app":"x"}]}"#,
        #"{"items":[{"key":"a","items":[],"url":"https://x"}]}"#,
        #"{"items":[{"key":"escape","app":"x"}]}"#,
        #"{"leader":"unknown"}"#, #"{"showDelay":"fast"}"#, #"{"showPanelHeader":"yes"}"#,
        #"{"sound":1}"#, #"{"soundVolume":"loud"}"#,
        #"{"launcha":"yes"}"#, #"{"launcha":{"hotkey":"nope"}}"#, #"{"launcha":{"doubleTap":"yes"}}"#,
        #"{"microApps":"yes"}"#, #"{"microApps":{"maxTimeout":"long"}}"#,
        #"{"microApps":{"resultWidth":"wide"}}"#, #"{"microApps":{"resultTextSize":"big"}}"#,
        #"{"microApps":{"runningPanelDelay":"soon"}}"#])
    func invalidFormat(_ json: String) {
        #expect(throws: (any Error).self) {
            do { _ = try decode(json) }
            catch ConfigError.invalidFormat { throw ConfigError.invalidFormat("expected") }
            catch { Issue.record("Expected invalidFormat, got \(error)") ; throw error }
        }
    }
    @Test func unsupportedVersion() {
        #expect(throws: ConfigError.unsupportedVersion(Config.currentVersion + 1)) {
            try decode("{\"version\":\(Config.currentVersion + 1)}")
        }
    }
    @Test(arguments: [-5.0, 0.0, 0.5, 2.0, 9.0]) func delayClamping(_ delay: Double) throws {
        #expect(try decode("{\"showDelay\":\(delay)}").showDelay == min(2, max(0, delay)))
    }
    @Test func microAppsSettingsRoundTripAndClamping() throws {
        #expect(try decode(#"{"microApps":{}}"#).microApps == MicroAppsSettings())
        let custom = try decode(#"{"microApps":{"maxTimeout":1800,"resultWidth":840,"resultTextSize":16,"runningPanelDelay":250,"future":true}}"#)
        #expect(custom.microApps.maxTimeout == 1800)
        #expect(custom.microApps.resultWidth == 840)
        #expect(custom.microApps.resultTextSize == 16)
        #expect(custom.microApps.runningPanelDelay == 250)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(custom)) == custom)

        let low = try decode(#"{"microApps":{"maxTimeout":5,"resultWidth":100,"resultTextSize":4,"runningPanelDelay":-1}}"#).microApps
        #expect(low.maxTimeout == MicroAppsSettings.maxTimeoutRange.lowerBound)
        #expect(low.resultWidth == MicroAppsSettings.resultWidthRange.lowerBound)
        #expect(low.resultTextSize == MicroAppsSettings.resultTextSizeRange.lowerBound)
        #expect(low.runningPanelDelay == MicroAppsSettings.runningPanelDelayRange.lowerBound)

        let high = try decode(#"{"microApps":{"maxTimeout":999999,"resultWidth":9999,"resultTextSize":99,"runningPanelDelay":99999}}"#).microApps
        #expect(high.maxTimeout == MicroAppsSettings.maxTimeoutRange.upperBound)
        #expect(high.resultWidth == MicroAppsSettings.resultWidthRange.upperBound)
        #expect(high.resultTextSize == MicroAppsSettings.resultTextSizeRange.upperBound)
        #expect(high.runningPanelDelay == MicroAppsSettings.runningPanelDelayRange.upperBound)
    }
    @Test func scheduleCompatibilityAndSelection() throws {
        #expect(try decode(#"{"schedule":{}}"#).schedule == ScheduleSettings())
        #expect(try decode(#"{"schedule":{"calendars":null}}"#).schedule.calendars == nil)
        #expect(try decode(#"{"schedule":{"calendars":null}}"#).schedule.meetingHosts.isEmpty)
        let selected = try decode(#"""
        {"schedule": {
          "calendars": ["work", "home", "work"],
          "meetingHosts": [
            {"host": "https://VC.Company.com:8443/c/123", "platform": "jitsi"},
            {"host": "vcs.corp.ru.", "platform": "trueConf"},
            {"host": "*.corp.example", "platform": "jitsi"},
            {"host": "https://*.Sub.Example:8443/meet", "platform": "jitsi"},
            {"host": "vc.company.com", "platform": "trueConf"},
            {"host": "*..corp.example", "platform": "jitsi"},
            {"host": "*.", "platform": "jitsi"},
            {"host": ".corp.example", "platform": "jitsi"},
            {"host": "tc*.corp.example", "platform": "trueConf"},
            {"host": "not a host", "platform": "trueConf"},
            {"host": "meet.company.com", "platform": "unknownPlatform"},
            "wrong-shape"
          ],
          "showInSelecta": true, "hideEventTitles": true,
          "selectaPosition": "top", "openTarget": "calendar",
          "openShortcut": "ctrl+o", "joinShortcut": "ctrl+shift+j"
        }}
        """#)
        #expect(selected.schedule.calendars == ["home", "work"])
        #expect(selected.schedule.meetingHosts == [
            try #require(ScheduleMeetingHost(host: "*.corp.example", platform: .jitsi)),
            try #require(ScheduleMeetingHost(host: "*.sub.example", platform: .jitsi)),
            try #require(ScheduleMeetingHost(host: "vc.company.com", platform: .trueConf)),
            try #require(ScheduleMeetingHost(host: "vcs.corp.ru", platform: .trueConf)),
        ])
        for nonArray in [
            #""vc.company.com""#,
            #"{"host":"vc.company.com","platform":"trueConf"}"#,
            "123",
            "true",
            "null",
        ] {
            let lenient = try decode(#"{"schedule":{"calendars":["work"],"meetingHosts":\#(nonArray)}}"#)
            #expect(lenient.schedule.calendars == ["work"])
            #expect(lenient.schedule.meetingHosts.isEmpty)
        }
        #expect(selected.schedule.showInSelecta)
        #expect(selected.schedule.hideEventTitles)
        #expect(selected.schedule.selectaPosition == .top)
        #expect(selected.schedule.openTarget == .calendar)
        #expect(selected.schedule.openShortcut == Hotkey(string: "ctrl+o"))
        #expect(selected.schedule.joinShortcut == Hotkey(string: "ctrl+shift+j"))
        #expect(try decode(#"{"schedule":{"selectaPosition":"sideways"}}"#).schedule.selectaPosition == .bottom)
        #expect(try decode(#"{"schedule":{"openTarget":"finder"}}"#).schedule.openTarget == .mySchedule)
        #expect(try decode(#"{"schedule":{"openTarget":"ting"}}"#).schedule.openTarget == .mySchedule)
        let defaultText = String(decoding: ConfigCodec.encode(Config()), as: UTF8.self)
        #expect(!defaultText.contains("openTarget"))
        #expect(!defaultText.contains("meetingHosts"))
        #expect(String(decoding: ConfigCodec.encode(selected), as: UTF8.self).contains(#""openTarget" : "calendar""#))
        let reserved = try decode(#"{"schedule":{"openShortcut":"cmd+up","joinShortcut":"escape"}}"#).schedule
        #expect(reserved.openShortcut == Hotkey(string: "cmd+return"))
        #expect(reserved.joinShortcut == Hotkey(string: "return"))
        let duplicate = try decode(#"{"schedule":{"openShortcut":"ctrl+x","joinShortcut":"ctrl+x"}}"#).schedule
        #expect(duplicate.openShortcut == Hotkey(string: "ctrl+x"))
        // A binding key falls back to the default: Selecta reads it as a binding.
        let bindingKeys = try decode(#"{"schedule":{"openShortcut":"option+o","joinShortcut":"j"}}"#).schedule
        #expect(bindingKeys.openShortcut == Hotkey(string: "cmd+return"))
        #expect(bindingKeys.joinShortcut == Hotkey(string: "return"))
        #expect(duplicate.joinShortcut == Hotkey(string: "return"))
        #expect(try ConfigCodec.decode(ConfigCodec.encode(selected)) == selected)
        let panel = try JSONDecoder().decode(Item.self, from: Data(#"{"key":"s","label":"Schedule","open":"schedule"}"#.utf8))
        #expect(panel == .open("s", "Schedule", .schedule))
    }
    @Test func selectaCurrentPercentUsesNumericChoicesAndDefaultsToHalf() throws {
        #expect(try decode(#"{"schedule":{}}"#).schedule.selectaCurrentPercent == .half)
        for invalid in ["null", "0", "60", #""75""#] {
            let config = try decode("""
                {"schedule":{"selectaCurrentPercent":\(invalid)}}
                """)
            #expect(config.schedule.selectaCurrentPercent == .half)
        }
        for percent in SelectaCurrentEventPercent.allCases {
            let config = try decode("""
                {"schedule":{"selectaCurrentPercent":\(percent.rawValue)}}
                """)
            #expect(config.schedule.selectaCurrentPercent == percent)
            let data = ConfigCodec.encode(config)
            let encoded = String(decoding: data, as: UTF8.self)
            if percent == .half {
                #expect(!encoded.contains("selectaCurrentPercent"))
            } else {
                #expect(encoded.contains("\"selectaCurrentPercent\" : \(percent.rawValue)"))
            }
            #expect(try ConfigCodec.decode(data) == config)
        }
    }

    @Test func scheduleShortcutRulesReserveMenuKeysAndPreventDuplicates() throws {
        let settings = ScheduleSettings()
        for text in ["ctrl+o", "cmd+shift+o", "shift+return", "option+return"] {
            let custom = try #require(Hotkey(string: text))
            #expect(ScheduleShortcutRules.problem(for: custom, action: .openEvent, settings: settings) == nil, "\(text)")
        }
        // Keys Selecta reads as binding keys would hide a binding while an event is selected.
        for text in ["j", "shift+j", "option+o", "space", "1", "f5"] {
            let hotkey = try #require(Hotkey(string: text))
            let problem = ScheduleShortcutRules.problem(for: hotkey, action: .joinMeeting, settings: settings)
            #expect(problem?.contains("⌘ or ⌃") == true, "\(text)")
        }
        let duplicate = try #require(Hotkey(string: "return"))
        #expect(ScheduleShortcutRules.problem(for: duplicate, action: .openEvent, settings: settings) != nil)
        for text in ["escape", "cmd+up", "cmd+down", "cmd+q", "cmd+w", "cmd+,"] {
            let hotkey = try #require(Hotkey(string: text))
            #expect(ScheduleShortcutRules.problem(for: hotkey, action: .openEvent, settings: settings) != nil)
        }
        var config = Config()
        let leader = try #require(Hotkey(string: "f13"))
        config.leader = leader
        #expect(ScheduleShortcutRules.problem(for: leader, action: .openEvent, in: config) != nil)
    }

    @Test func encodingAndRoundTrips() throws {
        var full = Config()
        full.version = Config.currentVersion
        full.leader = .combo(keyCode: 3, modifiers: [.command, .option, .shift])
        full.showDelay = 1.75
        full.unknownKey = .close
        full.appearance = .light
        full.launchAtLogin = true
        full.showMenuBarIcon = false
        full.showPanelHeader = false
        full.playSound = false
        full.sound = "Glass"
        full.soundVolume = 0.8
        full.wakeSoundOutput = true
        full.appHotkeysToggle = true
        full.launcha.hotkey = .combo(keyCode: 49, modifiers: [.option])
        full.launcha.doubleTap = false
        full.launcha.doubleTapWindow = 0.5
        full.schedule.calendars = ["work", "home"]
        full.schedule.meetingHosts = [
            try #require(ScheduleMeetingHost(host: "vc.company.com", platform: .trueConf)),
            try #require(ScheduleMeetingHost(host: "*.meet.company.com", platform: .jitsi)),
        ]
        full.schedule.selectaPosition = .top
        full.schedule.openTarget = .calendar
        full.items = [.group("w", "Web", [.url("g", "GitHub", "https://github.com")]), .app("t", "Terminal", "com.apple.Terminal")]
        for c in [Config(), Config.sample, full] {
            let data = ConfigCodec.encode(c)
            #expect(try ConfigCodec.decode(data) == c)
            #expect(ConfigCodec.encode(c) == data)
            let text = String(decoding: data, as: UTF8.self)
            let rootKeys = [
                "appearance", "items", "launchAtLogin", "launcha", "leader", "playSound", "schedule", "showDelay",
                "showMenuBarIcon", "showPanelHeader", "sound", "soundVolume", "unknownKey", "version", "wakeSoundOutput",
            ]
            let positions = rootKeys.compactMap { text.range(of: "\"\($0)\"")?.lowerBound }
            #expect(positions == positions.sorted())
            #expect(text.hasSuffix("\n"))
            #expect(!text.contains("\\/"))
            #expect(text.contains("\n "))
        }
        let data = ConfigCodec.encode(full)
        #expect(String(decoding: data, as: UTF8.self).contains("https://github.com"))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try #require(root["items"] as? [[String: Any]])
        #expect(Set(items[0].keys) == Set(["key", "label", "items"]))
        #expect(Set(items[1].keys) == Set(["key", "label", "app"]))
    }
    @Test func itemDecodingThrowsDataCorrupted() {
        for json in [#"{"key":"a"}"#, #"{"key":"ф","app":"x"}"#, #"{"key":"a","app":"x","url":"x"}"#] {
            do {
                _ = try JSONDecoder().decode(Item.self, from: Data(json.utf8))
                Issue.record("Expected dataCorrupted")
            } catch DecodingError.dataCorrupted { } catch { Issue.record("Unexpected error: \(error)") }
        }
    }
    @Test func sample() {
        #expect(Config.sample.leader == nil)
        #expect(ConfigValidator.validate(Config.sample).map(\.kind) == [.missingLeader])
        #expect(Config.sample.items.contains { $0.key == "a" && $0.isGroup })
        #expect(Config.sample.items.contains { $0.key == "w" && $0.isGroup })
    }
}

@Suite struct ConfigValidatorTests {
    @Test func leaderIssues() {
        var c = Config()
        #expect(ConfigValidator.validate(c).map(\.kind) == [.missingLeader])
        #expect(ConfigValidator.validate(c).map(\.sequence) == [[]])
        c.leader = .modifierTap(.rightOption)
        #expect(ConfigValidator.validate(c).map(\.kind) == [.invalidLeader])
        #expect(ConfigValidator.validate(c).map(\.sequence) == [[]])
        c.leader = .combo(keyCode: 115, modifiers: [])
        #expect(ConfigValidator.validate(c).isEmpty)
    }
    @Test func launchaHotkeyIssues() {
        var c = Config()
        c.leader = .combo(keyCode: 105, modifiers: [])
        c.launcha.hotkey = .modifierTap(.leftCommand)
        #expect(ConfigValidator.validate(c).map(\.kind) == [.invalidLaunchaHotkey])
        c.launcha.hotkey = .combo(keyCode: 0, modifiers: [.function])
        #expect(ConfigValidator.validate(c).map(\.kind) == [.invalidLaunchaHotkey])
        c.launcha.hotkey = .combo(keyCode: 105, modifiers: [])
        #expect(ConfigValidator.validate(c).map(\.kind) == [.launchaHotkeyConflict])
        #expect(ConfigValidator.validate(c).map(\.sequence) == [[]])
        c.launcha.hotkey = Hotkey(string: "f13")
        #expect(ConfigValidator.validate(c).map(\.kind) == [.launchaHotkeyConflict])
        c.launcha.hotkey = .combo(keyCode: 105, modifiers: [.shift])
        #expect(ConfigValidator.validate(c).isEmpty)
        c.launcha.hotkey = nil
        #expect(ConfigValidator.validate(c).isEmpty)
        // No leader yet: a valid launcha hotkey cannot conflict.
        c.leader = nil
        c.launcha.hotkey = .combo(keyCode: 105, modifiers: [])
        #expect(ConfigValidator.validate(c).map(\.kind) == [.missingLeader])
    }
    @Test func depthFirstAndDuplicates() {
        var c = Config()
        c.leader = .combo(keyCode: 105, modifiers: [])
        c.items = [.group("a", "Apps", [.app("x", "Empty", ""), .url("y", "Bad", "relative/path"), .app("x", "Duplicate", "ok"), .app("x", "Third", "ok")]), .url("z", "Bad", "relative")]
        let issues = ConfigValidator.validate(c)
        #expect(issues.map(\.kind) == [.emptyTarget, .invalidURL, .duplicateKey, .duplicateKey, .invalidURL])
        #expect(issues.map(\.sequence) == [["a", "x"], ["a", "y"], ["a", "x"], ["a", "x"], ["z"]])
    }
    @Test func emptyURLAndValidSchemes() {
        var c = Config()
        c.leader = .combo(keyCode: 0, modifiers: [])
        c.items = [.url("a", "Empty", ""), .url("b", "Mail", "mailto:hello@example.com"), .url("c", "Web", "https://example.com")]
        #expect(ConfigValidator.validate(c).contains { $0.kind == .emptyTarget && $0.sequence == ["a"] })
        #expect(ConfigValidator.validate(c).allSatisfy { $0.sequence == ["a"] })
    }
}
