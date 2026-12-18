import Testing
@testable import TingCore

@Suite struct SettingsCatalogTests {
    @Test func searchesParametersNotJustPageNames() {
        #expect(SettingsCatalog.search("days").map(\.id) == ["storage"])
        #expect(SettingsCatalog.search("volume").map(\.id) == ["sound"])
        #expect(Set(SettingsCatalog.search("agent prompt").map(\.page)) == [.microApps, .widga])
        #expect(SettingsCatalog.search("widga layout").map(\.id) == ["widga"])
        #expect(SettingsCatalog.search("clipboard limit").map(\.id) == ["storage"])
        #expect(SettingsCatalog.search("event duration percentage").map(\.id) == ["schedule-selecta"])
        #expect(SettingsCatalog.search("trueconf").map(\.id) == ["schedule-servers"])
        #expect(SettingsCatalog.search("meeting servers").map(\.id) == ["schedule-servers"])
        #expect(SettingsCatalog.search("respect stage manager").map(\.page) == [.windows])
        #expect(SettingsCatalog.search("UNKNOWN_SETTING").isEmpty)
        #expect(SettingsCatalog.search("LAUNCHA").first?.page == .activation)
        #expect(Set(SettingsCatalog.items.map(\.id)).count == SettingsCatalog.items.count)
        #expect(Set(SettingsCatalog.items.map(\.page)) == Set(SettingsPage.allCases))
    }
}
