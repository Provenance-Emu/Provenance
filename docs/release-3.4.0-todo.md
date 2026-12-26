# Provenance 3.4.0 release follow-up tasks

The working list for the 3.4.0 release. Update it in the same commit as the work it tracks.

## First

- [x] **Core picker first pass.** Add the RetroArch logo to libretro cores, show a short reason for the recommended core, and keep save counts and explicit preferences. Start with GB/GBC, GBA, SNES, DS, and 3DS. Recommend Azahar for new 3DS launches where it ships and keep emuThreeDS available for its existing save states. [#3341](https://github.com/Provenance-Emu/Provenance/issues/3341) · [PR #3814](https://github.com/Provenance-Emu/Provenance/pull/3814)

## Release gate

- [ ] **Upgrade from the App Store build (3.3.1).** 3.4.0 does not ship until this pass is done on an iPhone, an iPad and an Apple TV. Install 3.3.1 from the App Store, set it up as described, update in place to the release candidate from TestFlight, and tick every item in [Upgrade from 3.3.1](RELEASE_SMOKE_TESTS.md#upgrade-from-331-full-app-first-app-store-update-in-9-months) in `docs/RELEASE_SMOKE_TESTS.md`, including the part added on 2026-11-25. Owner request of 2026-11-25: every existing user takes this path and nine months of changes sit between the two builds.
  - Run it on the build that will be submitted. A change to the Realm schema, a `Defaults` key, a storage location or a first-launch migration after the pass means running the affected items again.
  - The 3.3.1 setup has to be done before updating, and a device cannot go back to 3.3.1 without deleting the app. Keep one device on 3.3.1 with the setup done until the release is out.
  - Out of scope by earlier decisions: the Lite build (never published) and save states of retired cores other than Jaguar.
  - Any item that fails is a release blocker until it is fixed or the owner accepts it. The items worded "confirm this is intended" need the owner's answer, not a tester's.
  - Not run yet on any device.

## After the picker

- [ ] **Console mouse smoke test.** Check Mario Paint on native and libretro Snes9x, a known mouse game on Flycast, and a joypad-only game. Verify touch mouse, physical mouse where supported, and the per-game override. Close the remaining mouse epics if the shipped cores pass. This is the smaller follow-up and supplies evidence for the picker badges. [#3329](https://github.com/Provenance-Emu/Provenance/issues/3329) · [#3330](https://github.com/Provenance-Emu/Provenance/issues/3330)
  - Native Snes9x used its CRC list without reading the saved per-game override. The fix was made on `codex/snes-mouse-override` and is on `develop` as `031d5b0846` (merge `82c189375b`). All 35 focused registry tests passed on the rebased commit, including the native override regression. The Objective-C selector compiled against the iOS and tvOS simulator SDKs. The patched Provenance-Dev-UI simulator build succeeded and installed on two iPhone 17 Pro QA simulators. CoreSimulator stalled on app launch after reboot. On a fresh device, FrontBoard initially reported the registered app as unknown, and subsequent launches of Provenance and built-in Safari both hung. Mario Paint never reached gameplay. Verify touch motion in Auto and absence of automatic mouse input after setting Always Off and relaunching. Bundled libretro Snes9x, Flycast, and physical mouse input still need device QA.
  - The source-built Snes9x libretro smoke test booted Mario Paint and Super Mario World. Injected mouse motion changed Mario Paint's rendered frame on SNES controller port 1 only. Both joypad-only runs made zero mouse reads. The libretro wrapper now defaults Mario Paint to port 1 and respects saved port choices (`e0deca6072` on `develop`). All 37 focused registry tests passed. App-level pointer routing still needs a run with the bundled core.
  - Simulator run on 2026-11-13 (Provenance-Dev-UI at `develop`, iPhone simulator on iOS 26.5, native Snes9x). The app launched this time; a later reinstall left the simulator refusing to launch it until a reboot.
    - Auto: Mario Paint booted, the virtual mouse installed by itself, and a touch drag moved the game's hand across the title screen.
    - Always Off: set from Game Info, which saved `MouseGameRegistry.mouseEnabled.<md5> = false`. After a relaunch no virtual mouse installed and the same drag left the hand where it was.
    - Joypad only: Super Mario World installed no virtual mouse.
    - With no input, Mario Paint leaves its title for a self-running demo after about 40 seconds. Do the drag checks before that.
    - Fixed on the way: the simulator drew every 16-bit core at half width with wrong colors (its Metal has no packed 16-bit texture formats, so frames are now expanded to RGBA8 there; devices were never affected). The app's arrow cursor was drawn over the hand the game draws on SNES; it is now hidden. The per-game pointer pickers in Game Info had no labels.
    - Still needs a device: bundled libretro Snes9x, Flycast, and a physical mouse.
- [ ] **LAN netplay smoke test.** Use two peers with the same build, native mGBA, and a known link-capable game. Check discovery, manual join, input from both players, disconnect, and rejoin. Then repeat on one thin libretro core that registers netpacket, such as gpSP. Simulators can exercise the app flow. Use devices to confirm Wi-Fi discovery and permissions. [#2483](https://github.com/Provenance-Emu/Provenance/issues/2483)
  - Simulator run on 2026-11-13: two iPhone simulators on one Mac, Provenance-Dev-UI at `develop`, native mGBA, Super Mario Advance 2. Buttons were pressed through the debug API (`POST /api/debug/input`, which now takes GBA buttons).
    - Passed: hosting from the library and from the in-game menu; Bonjour discovery in the library page and the in-game browser; joining a discovered room; joining by typed address; both games running in step, also across a reset on both; button input on each side; the host's "partner disconnected" notice when the joiner quit; hosting again and rejoining.
    - Fixed on the way, all of which blocked the flow:
      - The pause menu hung at 100% CPU as soon as it opened. Its hardware-switch subscription re-ran the menu rebuild on every redraw. It now skips positions it has already drawn.
      - "Host This Game" launched the game and then did nothing. The first read of the cached "emulation is on" flag returned false, so the pause menu request was dropped with "Core isn't on".
      - The host's waiting room stayed at 1/2 after a join, and the advertised room kept `players=1`. Hosting states that differed only in player count compared as equal, so mGBA (and PPSSPP) never published the change.
      - The port was shown as "55,435".
    - Game data crosses the link (checked later the same day). In Super Mario Advance 2 both consoles choose Multiplayer on the title screen, the host presses Start, picks Classic and presses Start again. Both screens then show the same two-player Mario Bros. game, and moving Mario from the host and Luigi from the joiner shows on both. Seven of seven scripted runs from fresh launches reached that game. The first attempt had gone through Single Player, which never uses the link.
      - One more fix came out of it: linking after the game had booted left the host reading "child" on the cable, so Multiplayer did nothing unless both games were reset after connecting. The driver now sets the parent and child lines when the link connects or drops.
      - The debug API can now host and join without the lobby (`POST /api/debug/netplay`), which is how those runs were scripted.
    - Rough edges from that run, fixed the same day and checked on the two simulators:
      - "Start Game" in the waiting room now closes the netplay screens and the pause menu, and the game resumes.
      - Joining from the in-game browser or by typed address now returns to the game with a "Joined" notice.
      - While a session is up, the in-game Network Play screen shows it ("Hosting a room, 2 of 2 players", or who you are connected to) with Close Room or Leave Room, in place of Host and Browse.
      - A joined player reads "Connected" in the waiting room.
      - On a phone the library hub's search field has its own row, and the multiplayer details form scrolls its notes field and Save above the keyboard.
    - Left as designed: a ROM that is not in the multiplayer catalog must have its details confirmed on every device before Join is enabled.
    - Still needs devices: Wi-Fi discovery between two devices, the local network permission prompt, and a thin libretro netpacket core such as gpSP (the buildbot dylibs cannot load in a simulator).

## TV bezels on by default (built 2026-11-19, in TestFlight since 2026-11-20)

Design and plan: `docs/superpowers/specs/2026-11-19-bezels-on-by-default-design.md`,
`docs/superpowers/plans/2026-11-19-bezels-on-by-default.md`. The rules, catalogue, strip and picker
moved to the shared SkinKit package on 2026-11-20 (`docs/superpowers/specs/2026-11-19-shared-bezel-module-design.md`,
#3820), which iCube and iFly also use. The TestFlight run of 2026-11-19 failed; the runs of
2026-11-20 to 2026-11-22 succeeded and carry this work. One simulator screenshot showed the Living
Room TV filling a landscape iPhone with the picture in its tube. Unit tests pass; the rest needs a person:

- [ ] Simulator, iPhone and iPad, landscape touch play: the picture sits in the Living Room TV, the generated buttons do not cover the tube, rotating to portrait removes the TV and the picture returns to its usual rect.
- [ ] Pause menu, Bezels tile: the strip shows over the paused game; stepping changes the TV with no bare frame between two shader TVs; Keep saves, Cancel restores, "This game only" pins.
- [ ] Controller in the strip: d-pad steps, L1/R1 jump groups, A keeps, B cancels, X room light, Y this game only. Button hints are generic letters, wrong on PlayStation pads.
- [ ] Apple TV: focus moves along the strip, Select keeps, Menu returns to the pause menu. The GPU view layout on tvOS was left as it is.
- [ ] A12Z iPad Pro, twenty game launches with Automatic and a video filter selected, device log watched for a GPU hang (`idevicesyslog`, see CLAUDE.md). The filter that hung it on 2026-11-18 is still unidentified.
- [ ] Fifteen minutes of touch play in a TV on the oldest supported iPhone: frame pacing and heat.
- [ ] External display on iOS 27 (scene accessory, `ccfccf0d76`): the game goes to the display in Game on External Display mode, Mirror Device still mirrors, the pause tile still shows in Mirror mode.
- [ ] Known gaps: the light gun turns the TV off while its touch layer is up; switching between an image bezel and a shader TV still passes through the bare picture.

## Missing ROM recovery (built 2026-11-20, run between two iPhone simulators the same day)

Design and plan: `docs/superpowers/specs/2026-11-19-missing-rom-recovery-design.md`,
`docs/superpowers/plans/2026-11-20-missing-rom-recovery.md`.

Seen working between two simulators (Provenance-Dev-UI, GBA test ROMs, a Provenance host). The run found and fixed
four faults: the launch stopped at "Game File Not Found" before recovery ran, an identical file was called a
different version, the prompt's Copy button counted as Cancel, and a host's game list was never fetched again.

- [x] Same ROM on both, host's library opened once, file deleted, game started: "Copy it from …?", Copy, the file is back with the same MD5 and the game boots.
- [x] Always Allow chosen: the next loss is restored with no question, only the "Looking for … on your network" alert.
- [x] A different version on the host (same name, other size and MD5): the "different version" question even with Always Allow on; Use It puts the file under the old name and the game entry is unchanged.
- [x] Nothing has it: the alert names who was asked. Host switched off: the alert says no paired device was found.
- [x] Cancel on the question: no copy, no game, no second alert.

Still needs a person or hardware:

- [ ] The same on real devices, and with save states and play time checked on the game afterwards.
- [ ] Apple TV with a purged game, iCube on a Mac as the host (paired with its 6-digit code first).
- [ ] iFly as the host: its metering and per-game approval while the copy alert is up.
- [ ] A content server as the source, with a saved token; and with an expired one ("Needs sign-in" in the alert).
- [ ] iCloud Sync on: a game with a cloud copy still downloads from iCloud first, and recovery runs when that download fails.
- [ ] A multi-file game (cue and bins). Its sizes are known only when the library measured them before the loss; otherwise it asks as a different version.
- [ ] Cancel during a large copy; start the game again and the copy resumes.
- [ ] Game menu, Restore Missing File.
- [ ] Recover from a saved RomM server on iOS and tvOS. Confirm the same-name prompt and restoration under the original filename.
- [ ] Exercise fast lookup against updated iCube, iFly and ECS builds, and catalogue fallback against older hosts.
- [ ] Prefer same-device apps before LAN ones.
- [ ] Seen once, not reproduced: the host's row left the client's Nearby Libraries list right after it was tapped, and was back on reopening the screen.

To repeat the simulator run without taps: `GET /api/debug/alert` reads the showing alert and `POST /api/debug/alert {"button": "Copy"}` answers it, on either simulator.

## Libraries in the sidebar, cloud-only games, cover grid (built 2026-11-20 and 21, not run)

From tvOS TestFlight feedback. Commits `259aba49d4` and `e0f59456cc`. Both built for the tvOS and iOS simulators;
nothing was seen in a simulator or on a device.

- The tvOS Media sidebar's Nearby item is a Libraries section: devices found, saved content servers, "Add or Manage…"
  (the old screen), and a count when it is closed or the sidebar is icon-only. A picked library shows in the main area.
- A library's games are a cover grid (`NearbyItemCard`), in the sidebar view and in Nearby Libraries, on both platforms.
- Core launcher entries (`PVGame.contentless`, "MAME") are not shared, and are dropped from an older host's list by
  the shape of their MD5.
- "In your library" needs the file on this device. A game listed without its file shows Get File, and the copy goes
  to the entry's own path (`MissingROMRecoveryService.restore`). Single-file games only.

Needs a person or hardware:

- [ ] Apple TV: the Libraries section opens and closes, the count shows, focus moves from the sidebar into the grid and back with left.
- [ ] Apple TV: the grid's columns and card size at 1080p and 4K; long titles; a game without artwork.
- [ ] iPhone with a controller: the cursor moves left and right in a grid row and down into the next system.
- [ ] Apple TV with a CloudKit-only game, iPhone as host: Get File, then the game boots with its saves and artwork.
- [ ] An iPhone on an older build as host: no "mame" entry in the Apple TV's list.
- [ ] A library that leaves the network while open ("Library Not Found"; iCube goes back to the local library instead).
- [ ] Not built: RomM servers and unsaved discovered content servers in the sidebar section; Get File for multi-file
      games and for content server or iCube sources; a host flag for games it lists without a file (a host only
      lists games on its disk, so none is sent); proxying a file the host does not hold.

## Home Screen game list widgets from PVWidgets (built 2026-11-19 and 20, not seen on a Home Screen)

Recently Played and Favorites are drawn by the shared PVWidgets package (0.1.0), which lays the grid or list out from
the widget's real size. Commits `9683a32931` and `01b3acd288`. Checked by package tests, renders at iPhone and iPad
widget sizes, and a Lite simulator build; nothing was placed on a Home Screen. iCube and iFly use the same package
(Provenance-Emu/iCube#116 and #117, JoeMatt/iFly#937 and #940, all merged).

- Edit Widget has Show (Recently Played, Continue, Favorites, Recently Added) and Layout (Automatic, Grid, List).
- Covers are fitted whole, not cropped to squares; a large widget holds up to 12 games.
- Continue is the newest save state of each game, up to 16. A tap opens `provenance://open?saveStateId=`.
- Both widgets kept their `kind` but moved from a fixed to a configurable widget.

Needs a person or hardware:

- [ ] A widget placed before the update is still on the Home Screen and still shows games.
- [ ] Edit Widget shows Show and Layout, and each choice changes what is drawn.
- [ ] iPad, large and extra large: no cover or title is clipped (the original report).
- [ ] Continue: a tap resumes the save, not a fresh boot; a save made on quit shows without opening the app again.
- [ ] iCube: the app writes real saves into its Continue list (seen with seeded data only).
- [ ] iFly: either widget on a Home Screen (its test simulator hung).

## Computer systems boot with working controls (written 2026-11-23; packages build and the new unit tests pass in the simulator, not run on a device)

After an iPad report on DOSBox Pure: the touch mouse had to be switched off and on, then
reached only the left half of the screen, and the keyboard was off.

- [ ] **Device check, iPad and iPhone.** Boot a DOS game, an Atari ST disk, an Amiga disk
  (PUAE) and an Apple II disk with no hardware attached. Expect: the keyboard handle at the
  bottom, the touch mouse working at once, the pointer reaching all four edges after several
  swipes, and the generated buttons still pressing where they overlap the picture.
- [ ] Same with a hardware keyboard connected at launch: no on-screen keyboard; it comes back
  when the keyboard disconnects.
- [ ] Landscape with a TV around the picture: the mouse works over the tube as soon as the TV
  has loaded.
- What changed: the trackpad sends movement, not clamped positions, to machines that draw
  their own pointer; a saved per-game "off" no longer disables the mouse on always-mouse
  systems, and the pause menu shows one mouse tile; a picture that fills the view is accepted
  under the generated controls, whose buttons the trackpad now leaves alone; home computers
  put the keyboard up at launch with their own layout; PUAE (Amiga) gets keyboard and mouse.
- Not looked at: port device defaults (still the joypad on every port) and packaged skins
  whose picture fills the screen, where the touch mouse stays off as before.

## Wii Remote tilt (written 2026-12-21; PVCoreBridge unit tests pass in the simulator, PVUI and the Dolphin core not built, nothing run on a device)

After a player asked for the tilting platforms in New Super Mario Bros. Wii.

- [ ] **Device check, iPhone, touch controls only.** NSMBW with the default (Nunchuk) layout
  and with the sideways Wii Remote layout: stand on a tilting lift and turn the phone like a
  steering wheel. Expect the lift to follow, in the same direction, in both landscape
  orientations, and to sit level when the phone is held still at any recline.
- [ ] Same with a DualSense or Switch Pro pad: the lift follows the pad, not the phone.
- [ ] Shake still works in NSMBW, and a Wii game outside the tilt list (Mario Galaxy, Wii
  Sports) plays as before. The emulated Remote now reads 1 g at rest in every Wii game; it
  read 0 g before.
- [ ] Mario Kart Wii with the sideways layout steers by tilt.
- [ ] Settings > Mouse Input: "Wii Remote Tilt Sensitivity" (0.5x to 2x) changes how far the
  lift tilts for the same turn of the phone, and "Invert Wii Remote Tilt" flips it, both while
  a game is running. The same two values in a Wii game's pointer settings override the global
  ones. (Added 2026-12-25 with PVCoreSDK f72064c and PVUI 7f6daa5; unit tests pass, the app
  was not built locally.)
- What changed: the core's Wii Remote accelerometer inputs were bound but never written, so
  tilt had nothing to act on. The app now writes a gravity reading each frame. Wii Tilt has an
  Automatic setting, the default, which turns tilt on for known tilt games (NSMBW, Mario Kart
  Wii, Excite Truck, Sonic and the Secret Rings, Wario Land: Shake It!) with the grip the
  layout implies. With no motion pad, the phone's own sensors tilt player 1.
- Not looked at: tvOS without a motion pad (no tilt source), players 2 to 4, Nunchuk tilt.

## Backlog

- [ ] **Core capability coverage.** Verify link cable, mouse, camera, microphone, and netplay support for specific shipped cores before adding badges. Extend the curated recommendations to more systems. [#3341](https://github.com/Provenance-Emu/Provenance/issues/3341)
  - First pass on 2026-11-15. A badge is added only where the feature was seen working.
    - Added: a Link Cable capability, declared for native mGBA (two-player Mario Bros. in Super Mario Advance 2 between two simulators, 2026-11-13). Native Snes9x already declares mouse support, and that was checked the same day.
    - Added picker recommendations for Genesis, Sega CD, Master System, Game Gear and SG-1000 (Genesis Plus GX) and 32X (PicoDrive), the cores the capability notes already single out.
    - Not badged yet, needs a device:
      - Mouse: libretro Snes9x with the bundled core, the bsnes cores (they already declare it, unchecked), Flycast.
      - Microphone and camera: melonDS DS on the thin wrapper, which implements both interfaces. The only declarations today sit on the native melonDS core, which was pruned.
      - Local wireless and netplay: melonDS DS and gpSP (netpacket), PPSSPP ad hoc, Mednafen, Dolphin.
  - Second pass on 2026-11-16, the parts that need no device:
    - `CoreCapabilities.json` no longer describes the five pruned cores (native melonDS, DeSmuME 2015, Mupen64Plus-NX, DuckStation, PCSX ReARMed). The four ranking tests that used them as fixtures now use cores that ship. The DS microphone rules stay, and a test holds that no microphone tip shows while no shipped core declares one.
    - Picker recommendations now cover every system the list named. Owner decisions (Nov 16): prefer the libretro cores, which are updated often, and fall back to Provenance's own core; use our own core first only where it is the best one.
      - NES and Famicom Disk System: Mesen, then FCEUmm, Nestopia, FCEUX. Mesen is the core most often recommended online; FCEUmm is next because Mesen is hidden in App Store builds.
      - N64: Mupen64Plus-Next, then native Mupen64Plus.
      - PlayStation: Beetle PSX HW, then Beetle PSX, native Mednafen.
      - Dreamcast: Flycast JIT-less first. The picker cannot tell whether JIT is active, so the build that always runs is the default.
      - PSP: native PPSSPP. GameCube and Wii: native Dolphin (the libretro build needs JIT and is hidden in App Store builds). These three were not put to the owner; PSP is the one that could go the other way under the rule above.
    - `PVPrimitives` tests build and pass on the host again (220 tests). The aspect ratio assertions unwrap their optional. Behind the build break one `GameMatchSource` assertion had never passed: it compared against a bare `.none`, which is `Optional.none` there.
    - Tested: the recommendation tests live in a package that cannot build on the host (it pulls in the cores), so they were run through a scratch package holding the real engine file, the real JSON and the real test file, with the Core.plist loader stubbed empty: 27 pass (22 before, all passing before the change too). They were not run in the real `PVCoreLoader` target.
    - Found on the way: Mesen is `appstore: true` in `cores.yml` and `PVAppStoreDisabled` in `CoresRetro/RetroArch/Core.plist`, and the two are meant to match. As it stands the dylib is listed for App Store builds while the app hides the core there. Which one is right is an owner decision.
    - Still to do:
      - From the owner (Nov 16): check what the recommended libretro NES cores (Mesen, FCEUmm, Nestopia) lack on the thin wrapper against native FCEUX, and add what is missing. Checked the same day by reading the thin wrapper and the shipped dylibs; nothing was run on a device, and no code was changed.
        - Cheats: no gap in the code. The thin wrapper applies cheats for every core through `retro_cheat_set` and offers Game Genie and Pro Action Replay for NES (`PVThinLibretroCore+Features.swift`); FDS games get raw codes only. The Cheats badge is missing because the three entries in `CoresRetro/RetroArch/Core.plist` declare no `PVSupportedCheatTypes`. Add it after one code is seen working.
        - RetroAchievements: no gap found in the code. The thin wrapper's client is not per system: it builds memory from the core's memory maps and ticks every frame. No badge for the three cores. The device check is the `[CHEEVOS-DIAG] rc_libretro_memory_init OK` log line and one unlock.
        - Zapper: undetermined. The thin wrapper answers light gun, pointer and mouse queries and shows the light gun overlay for known titles (`LightGunGameRegistry`), but nothing selects a zapper on the core: `platformDefaultPortDevice` has no NES branch. Whether each core selects the Zapper itself for a known game while the port stays a joypad could not be read statically. The option keys in the dylibs are `fceumm_zapper_mode` (`clightgun`, `stlightgun`, `touchscreen`, `mouse`) and `nestopia_zapper_device` (`lightgun`, `mouse`, `pointer`); Mesen has no zapper option. Do not force a port device without a device to test on: the cores define their own device ids.
        - Famicom Disk System sides: a real gap for touch players. FCEUmm and Nestopia bind "Disk Side Change" to joypad L and "Insert/Eject Disk" to R (read from the descriptor tables in the dylibs). Mesen names "(FDS) Insert Next Disk" and "(FDS) Switch Disk Side" but builds its table in code, so its buttons were not read. `PVNESButton` has no shoulder buttons and the thin wrapper's NES map never sends L or R, so skins and touch cannot reach them; a physical pad can. The pause menu's disc swap would cover a core that registers the disk control interface; FCEUmm's strings suggest it does, Nestopia and Mesen were not determined. Native FCEUX switches sides through that disc swap.
        - Built on Nov 17: FDS games on Mesen, FCEUmm and Nestopia now offer the two drive actions in the pause menu (`PVThinLibretroCore+FDSDiskActions.swift`). Each presses the button the core listens to for six emulated frames, counted by the per-frame controller poll, because the action is chosen while the core is paused. Mesen's buttons were read from its binary after all, and they differ: R switches the side and L inserts the next disk, where the other two use L for the side and R for insert or eject. The thin wrapper package builds and its 194 tests pass on the iPhone 17 Pro simulator, 13 of them new. Not built for tvOS, and not run on a device: the cores cannot load in the simulator, so whether a core reacts to the press is unverified.
        - Still to do on a device, one run per core: a two-sided FDS game with touch controls (switch the side from the pause menu), a Zapper game, a Game Genie code and an achievement set, then the badges for what passes.
      - The device checks listed under "Not badged yet" above.
- [ ] **Internet netplay.** Update the WAN ticket for the current thin wrapper. After LAN passes, scope the first WAN milestone to one supported core and a private invite that connects across two networks without port forwarding. This needs transport design and device testing. [#3087](https://github.com/Provenance-Emu/Provenance/issues/3087)
  - Scoped on 2026-11-15. The ticket still describes the RA.ME relay and the RetroArch lobby API, which went away with the RetroArch runtime. The replacement scope is posted on the ticket ([comment](https://github.com/Provenance-Emu/Provenance/issues/3087#issuecomment-6891579385)); the ticket's title and original body are unchanged.
    - Proposed first milestone: gpSP (thin wrapper, netpacket) between two friends through a Game Center invite, with the session's packets carried over the match itself. Apple relays match data across networks, so there is no port forwarding and no server to run.
    - Why not what exists: the Game Center screen only exchanges the host's addresses and port and then connects directly, which fails across two networks. `NetpacketTransport` talks to `NWConnection` directly and needs a carrier seam first.
    - Before it starts: gpSP netpacket has to pass the LAN smoke test on two devices.
    - Limits to state in the ticket: sideloaded builds have no Game Center entitlement, so they need a relay later; native mGBA's link uses its own sockets and costs a round trip per transfer, so it is a later candidate.
- [x] **Swift lock cleanup.** Review Swift-only critical sections in `MouseGameRegistry` and `EntityStores` first. Use scoped locking and evaluate state-owning locks where appropriate. Preserve the timing and shutdown semantics of the bridge locks. [#1681](https://github.com/Provenance-Emu/Provenance/issues/1681)
  - First pass on 2026-11-15: `MouseGameRegistry` and the three App Intents entity stores (`GameEntityStore`, `SystemEntityStore`, `SaveStateEntityStore`).
    - Each now keeps its values inside the lock that guards them (`OSAllocatedUnfairLock` with state), so code cannot reach them without holding it. The hand-written `lock()` / `unlock()` pairs and `@unchecked Sendable` are gone; the compiler checks the types now. No public API changed.
    - `MouseGameRegistry.registerProvider` adds a core's whole list in one step. It used to take the lock once per entry, so a query could see a provider half registered. The provider's own lists are read before the lock is taken.
    - The entity stores build the replacement library before taking the lock, and `SystemEntityStore.allEntities()` sorts after releasing it.
    - Checked: all 38 mouse registry tests on the iOS simulator, including a new one that registers and queries from many threads; and the PVAppIntents suite on the Mac, with a new test that replaces the library while 1,500 reads run. Two older `SaveStateEntityTests` display tests fail there with and without this change.
    - No bridge lock was touched.
  - Second pass on 2026-11-15: the four other PVCoreBridge stores (`LightGunGameRegistry`, `LightGunSystemRegistry`, `MIDISystemRegistry`, `ControllerMappingStore`), done the same way.
    - The mouse and light gun game registries were two copies of the same lists and rules. Both now hold one shared `PeripheralGameRegistryState`, and `LightGunGameRegistry.registerProvider` adds a core's lists in one step like the mouse one.
    - `ControllerMappingStore` still loads a missing table inside the lock (a load that finished after a newer write would put the old table back) and still saves outside it (saving posts the defaults notification, whose observer takes the lock). It had no tests of its own; it has three now.
    - Checked: the whole PVCoreBridge suite on the iOS simulator, 347 tests, none failing.
  - Third pass on 2026-11-15: PVLogging (`PVLogChannel`, `PVLogChannelRegistry`, `PVLogPublisher`).
    - PVLogging also builds on Linux, where `OSAllocatedUnfairLock` does not exist, so it has its own small `LockedState` (an `NSLock` that owns its state). The lock type on the logging path is the same as before.
    - The publisher keeps its three separate locks (recent logs, category filters, stream listeners), and entries are still handed to listeners after the lock is released. The channel keeps a separate lock for its log file.
    - `PVLogChannel` had no tests; it has five now, including one that logs from many threads.
    - Checked: the PVLogging suite on the Mac, 110 tests, none failing. Not built on Linux here; CI does that.
  - Fourth pass on 2026-11-15: the five files the earlier passes named as left.
    - State moved inside the lock: `ArtworkLookupDeadline` (its continuation is still resumed, and its tasks cancelled, after the lock is released), the `CancelFlag` in `LibraryMoveEngine`, and `PVDebugAPIRegistry`.
    - Scoped locking only, on the same `NSLock`: `SlangFilterRenderer` and `TVBezelLibrary`. The renderer holds its lock across a frame's encode and guards a Metal chain that is not `Sendable`, so a state-owning lock would need the unchecked calls everywhere and check nothing.
    - Checked: PVShaders suite on the Mac (84 tests, with `--build-system native`; the default build system loses the test fixtures in a fresh checkout and fails 15 tests with or without this change). PVWebServerHost builds on the Mac. The three state-owning conversions were type-checked on their own in Swift 5 and 6 modes. PVLibrary and PVUI were not built for this pass; `TVBezelLibrary` is the only PVUI change.
  - The list of files left in the earlier passes was cut short. Still using hand-written pairs, one or two each: `ShaderThumbnailView`, `SwiftImage`, `SceneCoordinator` (PVUI); `ThemeManager`; `CloudSyncContentAccess`; `PeerIdentityStore`; `PVMediaCache`, `PVWebFileEventObserver`, `FileStabilityChecker`, `BackgroundActivity`, `LibraryMoveCoordinator` (PVLibrary); `RuntimeLibrary`, `ShaderPreviewSource`, `ShaderPreviewCache` (PVShaders); `PVThinLibretroCore+Scaling` and `+Netplay` (thin wrapper, next to the bridge locks: check before touching). Most are a `lock()` followed at once by `defer { unlock() }`, which is already safe.
  - Review of those files on 2026-11-15, for locks that could slow the app: none can, so they are left as they are and the task is closed.
    - Every one holds its lock for a read or a write of one value, and none is taken per frame. The thin wrapper's two (`+Scaling`, `+Netplay`) are taken when a setting changes or netplay state is read, not in the frame loop.
    - `ThemeManager.paletteForColorResolution` is the most often taken (once per dynamic colour resolved). It copies one value and is written only on a theme change.
    - Two hold a lock across slow work on purpose, so the work happens once: `RuntimeLibrary` (loading the runtime's Metal library, once per device) and the preview texture cache in `ShaderPreviewSource`. Only background threads call them. In the app `RuntimeLibrary` loads a prebuilt library; the slow compile from source exists only under the SwiftPM command line.
    - Not in the earlier list and also left: `MednafenGameCore+Cheats` (`objc_sync_enter(self)`, the same monitor the emulation loop holds per frame, so a bridge lock), `NetpacketTransport`'s once-flag, and the non-Apple fallback in `PVFeatureFlags`.
- [x] **Disc import.** Add compressed CHD serial reads, define the CRC matching rules for discs without useful serials, and scope the remaining serial-first performance work around the importer's MD5 identity requirement. [#872](https://github.com/Provenance-Emu/Provenance/issues/872) · [#2786](https://github.com/Provenance-Emu/Provenance/issues/2786) · [#2787](https://github.com/Provenance-Emu/Provenance/issues/2787) · [#2788](https://github.com/Provenance-Emu/Provenance/issues/2788)
  - First pass on 2026-11-15: serials from compressed CHDs ([#2786](https://github.com/Provenance-Emu/Provenance/issues/2786)).
    - Test discs built with `chdman` showed the reader was wrong for more than compressed files: it failed on 9 of 10 layouts. Uncompressed CD images were read at a fixed offset that only suits one track type, so a cooked image gave garbage and a PlayStation image gave the volume name in place of the serial.
    - `CHDImage` (PVHashing) now reads single hunks of a CHD v5 file: the packed hunk map, hunks stored as they are, copies of other hunks, and the `zlib`, `lzma`, `cdzl` and `cdlz` codecs. Only the hunks holding the sectors asked for are decompressed. The user-data offset inside a CD frame is found by looking for the volume descriptor.
    - Owner decision: pure Swift, no new dependency. DEFLATE comes from Apple's Compression framework and the LZMA decoder is written from the specification. zstd has no decoder, so `zstd` and `cdzs` CHDs are not read and still match by MD5.
    - Checked: PVHashing suite on the Mac, 112 tests. Every sector of eight CHD fixtures is compared byte for byte with the image they were built from, and 200 damaged files are read without a crash. Not checked in the app: no import of a real game CHD has been run.
    - Still open for CHDs: Dreamcast (a GD-ROM's boot header is in its third track and only the first is read), CHD v1 to v4, and parent CHDs.
  - Matching rules for discs without a useful serial (PC Engine CD, Neo Geo CD, 3DO, CD-i, Jaguar CD), from the rows in the bundled databases (release `databases-2026-10-17`) ([#2788](https://github.com/Provenance-Emu/Provenance/issues/2788)):
    - Match by MD5 of a track, not by CRC32. Every row that has a CRC also has an MD5, libretrodb has MD5 only, and `searchROM(byCRC:)` asks OpenVGDB alone, whose disc rows are hashes of redump cue text. A CRC search would add no match that the MD5 search misses.
    - The track to hash is the first file that holds a data track, whole, as dumped (raw 2352-byte sectors). That is already a cue set's identity (`MultiFileSetIdentity`), and the importer already looks it up, so cue and bin sets need no new code.
    - Never Track 01 by position. On PC Engine CD it is the audio warning track: 542 redump games have 222 distinct Track 01 hashes, and one is shared by 118 games. libretrodb stores only that track for PC Engine CD, so those games match through ShiraGame's rows for the other tracks.
    - A whole-disc `.bin` or `.iso` (3DO, most CD-i) is the track, so its file MD5 matches as it is. The redump `.bin` and TOSEC `.iso` of Hotel Mario are the same bytes.
    - A `.chd` matches nothing by hash: no database holds a CHD hash. Its lookup key has to be the MD5 of its first data track decoded back to raw sectors. Not built: it needs the track table from the CHD metadata, a whole-track decode, and the error-correction bytes chdman strips put back. Until then a CHD of these systems matches by file name only.
    - A track hash that belongs to more than one game is not a match. First data tracks repeat in the redump data (Jaguar CD 17 distinct of 21, Sega CD 500 of 539, Saturn 2159 of 2355, counted on Track 01), so systems with a serial keep using the serial first. How PVLookup answers when several games share a hash was not checked.
    - Coverage: 3DO and Neo Geo CD are in libretrodb and ShiraGame; CD-i and Jaguar CD are in ShiraGame only, which is asked only when the other two miss. The "serials" libretrodb lists for these systems are catalogue numbers (`KMCD3005`, `NGCD-201`); whether they can be read from the disc was not checked.
    - Found on the way, in PVSystems 1.0.0 (`SystemIdentifier+LibretroDB.swift`): Neo Geo CD maps to libretrodb platform 136, which does not exist (it is 1); Neo Geo maps to 1, the Neo Geo CD platform; Jaguar CD maps to 29, the cartridge platform. Lookups filtered by platform miss or cross over for those systems. Fixed in [Provenance-Emu/PVSystems#1](https://github.com/Provenance-Emu/PVSystems/pull/1), merged and tagged `1.0.1` on Nov 16: Neo Geo CD is 1, and cartridge Neo Geo has no libretrodb platform. Jaguar CD was not unmapped (owner decision, Nov 16: get the real platform through): it moves to the new platform 120 described below, and its folder name becomes `Atari - Jaguar CD`. Every other id in the file matches the platforms table. Provenance pins 1.0.1 in every tracked `Package.resolved` (revision and version edited by hand; PVPrimitives resolves and builds against it).
    - Jaguar CD in libretrodb, upstream state on Nov 16: `rdb/Atari - Jaguar CD.rdb` is in libretro-database (libretro/libretro-super#2149 merged Oct 20, first built Nov 1), and RetroArch's scanner matches these discs since Nov 7. The dat now hashes the first track of session 2 (`Track 02`), not Track 1, and carries serials for some games. The thumbnail repository (`libretro-thumbnails/Atari_-_Jaguar_CD`, libretro-thumbnails/libretro-thumbnails#141) still does not exist. Our side: the bundled libretrodb (`databases-2026-10-17`) is an older build with no Jaguar CD platform. Built, published, merged and pinned on Nov 16; an end-to-end check is left:
      - Database: PVLookup's new `Tools/libretrodb/add_platform.py` ([Provenance-Emu/PVLookup#1](https://github.com/Provenance-Emu/PVLookup/pull/1)) appends one platform to the full libretrodb from a libretro-database dat and checks that every existing row is unchanged. Run on the `databases-2026-10-17` file with the Nov 14 dat, it adds platform 120, Jaguar CD: 31 games and 31 track hashes. Games with no serial (17), or with a serial another game already has (4, one of them Iron Soldier 2, whose cartridge has the same serial), are keyed by their hash. It is published as the `libretrodb.sqlite.zip` of PVLookup's [`databases-2026-11-16`](https://github.com/Provenance-Emu/PVLookup/releases/tag/databases-2026-11-16) release (sha256 `52f41042c76d…`); the other five assets are the same bytes as `databases-2026-10-17`. A fresh download through the fetch script matches the checksum.
      - Importer: an all-audio cue with a second session (`REM SESSION 02`) now takes the first track of that session as its identity, the rule RetroArch's scanner uses. Before, such a cue fell back to the MD5 of its own text, which no database holds. Of the 35 redump Jaguar CD cue sets on the dev Mac, 33 hash to a row of the new database; the other two are Myst demos the dat does not list. Games already imported keep their identity through the legacy index match. The PVLibrary suite was not run here: the parser was compiled on its own and checked on 12 sheets.
      - PVSystems: Jaguar CD is platform 120 in PVSystems#1. PVLookup's 221 tests pass against the new database with that branch, 8 of them new Jaguar CD lookups (in PVLookup#1; 7 of the 8 fail against PVSystems 1.0.0, so PVSystems goes first).
      - Pinned here in one commit: `Scripts/lookup/databases.lock.json` points at `databases-2026-11-16` and PVSystems is 1.0.1. The two had to move together: the new database with PVSystems 1.0.0 gives a Jaguar CD hash match no system, and the new PVSystems with the old database finds nothing on platform 120. PVLookup#1's 221 tests pass against the 1.0.1 tag and the released database.
      - PVLookup#1 (the tool, the tests and a PVSystems 1.0.1 minimum) is merged; it changes no code Provenance runs, so PVLookup was not tagged and its pin here stays at 1.0.0.
      - Still to do: no app build or run was made with the new pins, so import a Jaguar CD cue set on a device or simulator and check that it is matched and titled. Artwork still waits on the upstream thumbnail repository.
  - Serial-first performance, scoped ([#2787](https://github.com/Provenance-Emu/Provenance/issues/2787)):
    - Already in place: every disc import tries the serial before hashing, applies the metadata on a hit, and stores the serial on the game.
    - The MD5 cannot be skipped. It is the game's primary key, and saves, CloudKit records and per-game settings hang off it. So a serial hit saves no hashing time; it only gives a better match.
    - What is left is the cost of the identity hash. A set hashes one track. A single-file image hashes the whole file, which is gigabytes for a DVD image or a CHD.
    - First step: measure on a device. The importer already logs the serial time and the MD5 time for each disc. No work is justified without those numbers.
    - If the numbers are bad, the cheap fix for CHDs is an identity taken from the SHA-1 in the CHD header (20 bytes, no hashing). That changes the identity of every CHD already imported, so it needs the same legacy match cue sets got, and the other apps that share libraries by MD5 would have to agree. Owner decision.
    - Loose ends in the serial path: no PVLibrary test covers it; the match type is not recorded; and when a disc has no `SYSTEM.CNF` the ISO and CHD readers return the volume name as the serial, which is then stored on the game and looked up.
- [ ] **Diagnostic export smoke test.** On iOS, export and reopen a log bundle from Files. On tvOS, export and download it through WebDAV. File any concrete polish gaps against the affected flow. [#3612](https://github.com/Provenance-Emu/Provenance/issues/3612)
  - iOS half passed on 2026-11-17, in the iPhone 17 Pro simulator (iOS 27) with the Dev-UI build of Nov 16: Settings, Advanced, Logs, export as a zip bundle, Save to Files, then the viewer's import button and the same zip from "On My iPhone".
    - The bundle is well formed: `device_info.txt`, `app_logs.txt` (743 entries), two files under `session_logs/` and `provenance_log_manifest.json`, 55 KB.
    - The import picker offers the zip and greys out unrelated files. The viewer shows the bundle with a "Viewing log file" banner and a "Live logs" button back.
    - Not tried: sharing the zip from Files straight to Provenance (tapping a zip in Files only unpacks it), the text-file format, and search or level filtering on an imported bundle.
  - Polish gaps seen, none filed as issues yet:
    - Log viewer header on an iPhone: the toolbar does not fit. "LOGS" wraps onto two lines and the level picker draws "Level: Info" one letter per line. Fixed in 16bf45c4ae: the header is a `ViewThatFits` that falls back to two lines, and the title does not wrap. Not seen running yet.
    - Export sheet: after a finished export the top-left button still reads "Cancel", and the sheet stays open after the share completes. Fixed: the button reads "Done" once an export exists (16bf45c4ae), and the share now goes through `ActivityViewController` with a completion handler that closes the sheet when the share completes (a cancelled share leaves it open). Not seen running yet.
    - Export sheet: the note says files are copied "next to manifest.json"; the file is `provenance_log_manifest.json`.
    - Settings search: choosing the "Logs" result opens the Advanced tab at its top; it neither opens Logs nor scrolls to it. Fixed in 16bf45c4ae: the result carries a scroll anchor and the Logs row has that id, so choosing it scrolls to the row. Not seen running yet.
    - Accessibility: on the Advanced settings tab the accessibility tree could not be read at all by the simulator automation tool (it reads the other tabs, the export sheet and Files). Check with VoiceOver before treating it as a defect.
  - tvOS half not done: the export has to be started from the Apple TV interface, and nothing here drives a tvOS simulator's remote. It needs a device, or a way to send remote presses to the simulator.
- [x] **Maintenance reports.** Tighten the controller-audit freshness check so save-state changes that leave the report identical do not trigger a warning. Improve the health monitor's orphan check to account for linked PRs. The workflows manage both report issues. [#3741](https://github.com/Provenance-Emu/Provenance/issues/3741) · [#3666](https://github.com/Provenance-Emu/Provenance/issues/3666)
  - Controller audit ([#3741](https://github.com/Provenance-Emu/Provenance/issues/3741)): the warning could never clear in CI. The job needed submodules, so CI never ran it, and maint judged it by commit order alone; any bridge commit (save states, video) counted.
    - `audit_controls.py --check` compares the committed report with a fresh audit, and the job uses it. A passing check now overrides maint's commit-order rule for every job; a cached pass does not cover an input committed after it.
    - The submodule requirement is gone: the two bridges inside submodules (4DO, CrabEMU) bind no GameController inputs, so the report is the same with or without them. The script stops if the report ever lists a file whose submodule is not checked out, instead of dropping its rows.
    - The report really was out of date, for Sega 32X (the tvOS-only Start mapping went away on Nov 11), and is regenerated. The warning named Mednafen only because that was the last bridge file committed.
    - The bezel audit scripts are registered in `jobs.toml`; they were failing the "every script is registered" test.
  - Health monitor ([#3666](https://github.com/Provenance-Emu/Provenance/issues/3666)): Check 4 searched open pull requests for the text `agent/issue-N`, which matched by loose words and never saw a merged pull request or another branch name. It now runs `.github/scripts/orphaned-agent-issues.py`: an `agent-work` issue is orphaned when no open or merged pull request closes it, mentions it or is named for it. The report's own issue is skipped. A failed read or a failed self-test shows in the row instead of counting as zero. On Nov 16 that takes the row from 3 orphans to none (#3761 and #3726 have merged fixes; #3666 is the report).
  - Tested: 8 audit tests, 35 maint tests (4 new), 13 orphan-check tests, the whole `script-tests` job, and the workflow's Check 4 block run locally in its three outcomes. A throwaway bridge commit that moves no button left the job current.
  - Left alone: `core-lists` is stale (`cores.yml` changed in 3 commits). It is an auto job that rewrites the shipped core URL lists, so the Monday Maintenance run regenerates it in its usual pull request. The #3741 issue text refreshes on that run.
- [ ] **Input re-recording spike.** Record and replay frame inputs on one Pokémon Mini core. Confirm repeatable checkpoints before planning save-state branching or a timeline editor. [#3680](https://github.com/Provenance-Emu/Provenance/issues/3680)

## Closed in this triage

- [#2810](https://github.com/Provenance-Emu/Provenance/issues/2810) — scoped emulator lock changes
- [#2880](https://github.com/Provenance-Emu/Provenance/issues/2880) and [#888](https://github.com/Provenance-Emu/Provenance/issues/888) — cartridge hash normalization and the original N64 report
- [#3612](https://github.com/Provenance-Emu/Provenance/issues/3612) — log export and import
- [#3335](https://github.com/Provenance-Emu/Provenance/issues/3335), [#3339](https://github.com/Provenance-Emu/Provenance/issues/3339), and [#3331](https://github.com/Provenance-Emu/Provenance/issues/3331) — Flycast mouse selection, per-game override, and mouse detection UI
