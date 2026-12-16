import Testing
@testable import PVSwiftUI

@Suite("SettingsSearchIndex")
struct SettingsSearchIndexTests {

    // MARK: Index integrity

    @Test("Entry ids are unique")
    func idsAreUnique() {
        let ids = SettingsSearchIndex.entries.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Every entry points at a known section title")
    func sectionsAreKnownTitles() {
        for entry in SettingsSearchIndex.entries {
            #expect(SettingsSectionTitle.all.contains(entry.section), "\(entry.id) uses unknown section \(entry.section)")
        }
    }

    @Test("Section title values stay stable because they are the persisted collapse keys")
    func sectionTitlesAreStable() {
        #expect(SettingsSectionTitle.controller == "Controller")
        #expect(SettingsSectionTitle.libraryManagement == "Library Management")
        #expect(SettingsSectionTitle.recording == "Recording & Streaming")
    }

    @Test("tvOS folds the iOS controller sub-sections and legal rows into the sections tvOS actually has")
    func tvOSSectionMapping() {
        let rumble = SettingsSearchIndex.entries.first { $0.id == "haptics.rumble" }
        let licenses = SettingsSearchIndex.entries.first { $0.id == "legal.licenses" }
        #expect(rumble?.tvOSSection == SettingsSectionTitle.controller)
        #expect(licenses?.tvOSSection == SettingsSectionTitle.tvOSAbout)
    }

    @Test("No displayed text says beta (App Review rejects it)")
    func noBetaWording() {
        for entry in SettingsSearchIndex.entries {
            let shown = [entry.title, entry.subtitle ?? ""].joined(separator: " ").lowercased()
            #expect(!shown.contains("beta"), "\(entry.id) shows beta wording")
        }
    }

    @Test("Rows removed from Settings have no entries left behind")
    func removedRowsAreGone() {
        let ids = Set(SettingsSearchIndex.entries.map(\.id))
        for removed in ["adv.sram", "adv.taptoremap", "adv.skinreposition", "adv.touchoverlay", "adv.icloudsync"] {
            #expect(!ids.contains(removed), "\(removed) points at a row that no longer exists")
        }
    }

    // MARK: Query handling

    @Test("Queries under the minimum length return nothing")
    func minimumLength() {
        #expect(SettingsSearchIndex.search("").isEmpty)
        #expect(SettingsSearchIndex.search("a").isEmpty)
        #expect(SettingsSearchIndex.search("  a ").isEmpty)
        #expect(!SettingsSearchIndex.search("fp").isEmpty)
    }

    @Test("Matching ignores case and diacritics")
    func caseAndDiacriticInsensitive() {
        let lower = SettingsSearchIndex.search("pokemon").map(\.id)
        let accented = SettingsSearchIndex.search("POKÉMON").map(\.id)
        #expect(lower.contains("play.transferpak"))
        #expect(lower == accented)
    }

    @Test("Every token must match somewhere")
    func allTokensMustMatch() {
        let both = SettingsSearchIndex.search("auto save").map(\.id)
        #expect(both.contains("saves.autosave"))
        #expect(SettingsSearchIndex.search("auto zzzzqqq").isEmpty)
    }

    @Test("Tokens may match across title, subtitle, keywords and section")
    func tokensMatchAcrossFields() {
        // "crt" is a keyword and "video" is the section; neither is in the title.
        let ids = SettingsSearchIndex.search("crt video").map(\.id)
        #expect(ids.contains("video.filters"))
    }

    // MARK: Ranking

    @Test("Title-prefix matches come before title-contains, which come before other matches")
    func ranking() throws {
        let ids = SettingsSearchIndex.search("rumble").map(\.id)
        let titlePrefix = try #require(ids.firstIndex(of: "haptics.profiles")) // "Rumble Profiles"
        let titleContains = try #require(ids.firstIndex(of: "haptics.rumble")) // "Game Rumble"
        let otherMatch = try #require(ids.firstIndex(of: "haptics.triggers")) // only the section name matches
        #expect(titlePrefix < titleContains)
        #expect(titleContains < otherMatch)
    }

    // MARK: Real queries

    @Test("autosave finds the auto save and timed auto save rows")
    func autosave() {
        let ids = SettingsSearchIndex.search("autosave").map(\.id)
        #expect(ids.contains("saves.autosave"))
        #expect(ids.contains("saves.timed"))
    }

    @Test("rumble finds the rumble rows in the Controller tab")
    func rumble() {
        let results = SettingsSearchIndex.search("rumble")
        #expect(results.contains { $0.id == "haptics.motors" && $0.tab == .controller })
        #expect(results.contains { $0.id == "haptics.test" })
    }

    @Test("icloud finds cloud sync entries")
    func icloud() {
        let ids = SettingsSearchIndex.search("icloud").map(\.id)
        #expect(ids.contains("libman.cloudsync"))
    }

    @Test("privacy and analytics find the Share Diagnostics opt-out")
    func diagnosticsOptOut() {
        #expect(SettingsSearchIndex.search("privacy").contains { $0.id == "adv.diagnostics" && $0.tab == .advanced })
        #expect(SettingsSearchIndex.search("analytics").map(\.id).contains("adv.diagnostics"))
    }

    @Test("clips finds Gameplay Clips")
    func clips() {
        let ids = SettingsSearchIndex.search("clips").map(\.id)
        #expect(ids.contains("play.clips"))
    }

    @Test("Gameplay features are searched under Emulation, not Advanced")
    func gameplayFeatures() {
        let netplay = SettingsSearchIndex.search("netplay").first { $0.id == "play.netplay" }
        #expect(netplay?.section == SettingsSectionTitle.gameplayFeatures)
        #expect(netplay?.tab == .emulation)
        #expect(netplay?.tvOSSection == SettingsSectionTitle.gameplayFeatures)
        #expect(!SettingsSearchIndex.entries.contains { $0.section == SettingsSectionTitle.advanced && $0.title == "Netplay" })
    }

    @Test("overlay style finds the Delta Skins picker")
    func overlayStyle() {
        let results = SettingsSearchIndex.search("overlay style")
        #expect(results.first?.id == "skins.overlaystyle")
    }

    @Test("volume hud finds the restored Volume HUD row")
    func volumeHUD() {
        #expect(SettingsSearchIndex.search("volume hud").first?.id == "audio.volumehud")
    }

    @Test("deadzone finds the analog deadzone rows")
    func deadzone() {
        let ids = SettingsSearchIndex.search("deadzone").map(\.id)
        #expect(ids.contains("deadzone.universal"))
    }

    // MARK: Scroll targets

    // The Advanced section opens with a banner, toggles and a picker; scrolling to its title
    // left the Logs row a screen below.
    @Test("A row deep in a long section scrolls to itself, not to the section title")
    func deepRowsScrollToTheirOwnAnchor() throws {
        let logs = try #require(SettingsSearchIndex.entries.first { $0.id == "adv.logs" })
        #expect(logs.scrollTarget == SettingsSearchAnchor.logs)
        #expect(logs.section == SettingsSectionTitle.advanced)

        let sessionLogs = try #require(SettingsSearchIndex.entries.first { $0.id == "adv.sessionlogs" })
        #expect(sessionLogs.scrollTarget == SettingsSearchAnchor.sessionLogs)

        let fileBrowser = try #require(SettingsSearchIndex.entries.first { $0.id == "adv.appgroupfiles" })
        #expect(fileBrowser.scrollTarget == SettingsSearchAnchor.developerTools)
    }

    @Test("A row with no anchor scrolls to its section title")
    func rowsWithoutAnAnchorScrollToTheirSection() throws {
        let autoLock = try #require(SettingsSearchIndex.entries.first { $0.id == "adv.autolock" })
        #expect(autoLock.anchor == nil)
        #expect(autoLock.scrollTarget == SettingsSectionTitle.advanced)
    }

    @Test("Anchors are distinct from each other and from every section title")
    func anchorsDoNotCollideWithSectionIDs() {
        let anchors = [SettingsSearchAnchor.developerTools, SettingsSearchAnchor.logs, SettingsSearchAnchor.sessionLogs]
        #expect(Set(anchors).count == anchors.count)
        #expect(anchors.allSatisfy { !SettingsSectionTitle.all.contains($0) })
    }
}
