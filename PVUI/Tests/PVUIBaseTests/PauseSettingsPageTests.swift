import Testing
@testable import PVUIBase

@Suite("Pause menu Settings page")
struct PauseSettingsPageTests {
    @Test("Auto load wins over asking, as the launcher reads them")
    func modeFromSwitches() {
        #expect(PauseLaunchSaveMode(autoLoad: true, ask: true) == .resume)
        #expect(PauseLaunchSaveMode(autoLoad: true, ask: false) == .resume)
        #expect(PauseLaunchSaveMode(autoLoad: false, ask: true) == .ask)
        #expect(PauseLaunchSaveMode(autoLoad: false, ask: false) == .off)
    }

    @Test("Each mode stores switches that read back as itself", arguments: PauseLaunchSaveMode.allCases)
    func roundTrip(mode: PauseLaunchSaveMode) {
        let switches = mode.switches
        #expect(PauseLaunchSaveMode(autoLoad: switches.autoLoad, ask: switches.ask) == mode)
    }

    @Test("A tap visits every mode and comes back")
    func cycle() {
        var mode = PauseLaunchSaveMode.resume
        var seen: [PauseLaunchSaveMode] = []
        for _ in PauseLaunchSaveMode.allCases {
            seen.append(mode)
            mode = mode.next
        }
        #expect(mode == .resume)
        #expect(Set(seen) == Set(PauseLaunchSaveMode.allCases))
    }

    @MainActor
    @Test("Every switch cell maps to a setting, and the launch cell offers each mode")
    func cells() {
        let cells = PauseTileMenuViewModel.preferenceCells()
        #expect(cells.filter { $0.id == PauseTileMenuViewModel.styleTileID }.count == 1)
        let switchIDs = cells.map(\.id).filter {
            $0 != PauseTileMenuViewModel.launchSaveTileID && $0 != PauseTileMenuViewModel.styleTileID
        }
        #expect(!switchIDs.isEmpty)
        for id in switchIDs {
            #expect(PauseTileMenuViewModel.preferenceKey(forCellID: id) != nil, "\(id) has no setting")
        }
        let launch = PauseTileMenuViewModel.launchSaveCell(mode: .ask)
        #expect(launch.longPressOptions?.count == PauseLaunchSaveMode.allCases.count)
        #expect(launch.longPressOptions?.filter(\.isSelected).map(\.id)
                == [PauseTileMenuViewModel.launchSaveOptionPrefix + "ask"])
    }

    @Test("Pause styling is opt-in and unknown preferences use Classic")
    func fallback() {
        #expect(PauseInterfaceStyle(storedValue: nil) == .classic)
        #expect(PauseInterfaceStyle(storedValue: "missing") == .classic)
        #expect(PauseInterfaceStyle.classic.theme == nil)
    }

    @MainActor
    @Test("The same style tile stays open and offers exactly one checked choice")
    func styleSelection() {
        var style = PauseInterfaceStyle.classic
        for expected in [PauseInterfaceStyle.classic, .afterglow, .workbench, .bubble2000] {
            #expect(style == expected)
            #expect(PauseInterfaceStyle(storedValue: style.rawValue) == style)
            #expect((style.theme == nil) == (style == .classic))
            let tile = PauseTileMenuViewModel.styleCell(style)
            #expect(tile.id == PauseTileMenuViewModel.styleTileID)
            #expect(!tile.dismissOnTap)
            #expect(tile.badge == style.title)
            #expect(tile.longPressOptions?.map(\.id) == PauseInterfaceStyle.allCases.map(\.rawValue))
            #expect(tile.longPressOptions?.filter(\.isSelected).map(\.id) == [style.rawValue])
            style = style.next
        }
        #expect(style == .classic)
    }
}
