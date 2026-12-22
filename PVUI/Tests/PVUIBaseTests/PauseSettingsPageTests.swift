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
        let hidden = PauseTileMenuViewModel.preferenceCells(stylesEnabled: false)
        #expect(!hidden.contains { $0.id == PauseTileMenuViewModel.styleTileID })
        let cells = PauseTileMenuViewModel.preferenceCells(stylesEnabled: true)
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

    @Test("Themed columns preserve accessibility limits and the Studio list")
    func styleColumns() {
        #expect(PauseInterfaceStyle.classic.columns(width: 480, available: 5, television: false) == 5)
        #expect(PauseInterfaceStyle.aqua.columns(width: 549, available: 5, television: false) == 3)
        #expect(PauseInterfaceStyle.aqua.columns(width: 550, available: 5, television: false) == 5)
        #expect(PauseInterfaceStyle.aqua.columns(width: 390, available: 2, television: false) == 2)
        #expect(PauseInterfaceStyle.aqua.columns(width: 860, available: 6, television: true) == 6)
        #expect(PauseInterfaceStyle.studioRGB.columns(width: 860, available: 6, television: true) == 1)
        #expect(PauseInterfaceStyle.studioRGB.columns(width: 390, available: 3, television: false) == 1)
    }

    #if os(iOS)
    @Test("Controller selection clamps at both ends and only activation commits a choice")
    func styleController() {
        #expect(PauseInterfaceStyle.classic.responding(to: .up).highlight == .classic)
        #expect(PauseInterfaceStyle.platinum.responding(to: .right).highlight == .platinum)
        #expect(PauseInterfaceStyle.workbench.responding(to: .left).highlight == .afterglow)
        #expect(PauseInterfaceStyle.classic.responding(to: .down).highlight == .afterglow)
        for choice in PauseInterfaceStyle.allCases {
            #expect(choice.responding(to: .down).preference == nil)
            #expect(choice.responding(to: .back).highlight == nil)
            #expect(choice.responding(to: .back).preference == nil)
            #expect(choice.responding(to: .activate).preference == choice.rawValue)
            #expect(choice.responding(to: .activate).highlight == nil)
        }
    }
    #endif

    @Test("Pause styling is opt-in and unknown preferences use Classic")
    func fallback() {
        #expect(PauseInterfaceStyle(storedValue: nil) == .classic)
        #expect(PauseInterfaceStyle(storedValue: "missing") == .classic)
        #expect(PauseInterfaceStyle.classic.theme == nil)
    }

    @MainActor
    @Test("The same style control stays open and offers exactly one checked choice")
    func styleSelection() {
        var style = PauseInterfaceStyle.classic
        for expected in [PauseInterfaceStyle.classic, .afterglow, .workbench, .bubble2000, .walnut76, .studioRGB, .atomicViolet, .aquaGT,
                         .woodgrain, .win31, .win98, .starship, .aqua, .nextstep, .platinum] {
            #expect(style == expected)
            #expect(PauseInterfaceStyle(storedValue: style.rawValue) == style)
            #expect((style.theme == nil) == (style == .classic))
            let cell = PauseTileMenuViewModel.styleCell(style)
            #expect(cell.id == PauseTileMenuViewModel.styleTileID)
            #expect(!cell.dismissOnTap)
            #expect(cell.badge == style.title)
            #expect(cell.longPressOptions?.map(\.id) == PauseInterfaceStyle.allCases.map(\.rawValue))
            #expect(cell.longPressOptions?.filter(\.isSelected).map(\.id) == [style.rawValue])
            style = style.next
        }
        #expect(style == .classic)
    }

    @Test("Quit stays destructive in search without recoloring recording controls")
    func destructiveTint() {
        func destructive(_ id: String, _ color: PauseMenuTileColor) -> Bool {
            PauseMenuTile(id: id, icon: "circle", label: id, colorKey: color).usesDestructiveTint
        }
        #expect(destructive("quit", .pink))
        #expect(destructive("resetOptions", .red))
        #expect(!destructive("record", .pink))
        #expect(!destructive("resume", .green))
    }
}
