# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Provenance is a multi-platform emulator frontend for iOS/tvOS supporting 60+ retro gaming systems. Written primarily in Swift with Objective-C/C++ bridge layers for emulator cores.

## Build & Development

### Prerequisites
- Xcode 16.x or Xcode 26+ (use `xcode-select -p` to confirm active version; both are supported)
- Ruby + Bundler (for fastlane)
- `make setup` to install all dependencies

- Minimum targets: iOS 17+, tvOS 17+ mandatory. macOS today = "Designed for iPad" (the iOS binary on Apple Silicon); a native macOS target is planned (see docs/superpowers/specs/2026-08-07-macos-visionos-strategy-design.md). Mac Catalyst is NOT supported. visionOS/watchOS/Linux: SPM packages declare them — keep code compiling with guards, but no app ships for them.

### Code Signing
Copy `CodeSigning.xcconfig.sample` to `CodeSigning.xcconfig` and fill in your developer account details.

### Building
```bash
make open          # Open Provenance.xcworkspace in Xcode
make ios           # Update submodules + build iOS
make tvos          # Update submodules + build tvOS
make update        # Pull + update submodules + install gems
make test          # Run tests via fastlane
```

**Azahar native artifact preparation:** before opening or resolving the shipping workspace, run
`make prepare-azahar AZAHAR_SLICE=ios` (or `ios-sim`, `tvos`, `tvos-sim` for the intended destination).
`make open` prepares iOS by default. The command reuses the native slice cache and packs its XCFramework;
SwiftPM owns the wrapper, bridge, Core.plist and migrator test targets. Tuist's `make dev-azahar` performs
the same preparation through `dev-generate`. Native engine changes require preparing again before building.
Arm64 simulator builds require `ARCHS=arm64` or `EXCLUDED_ARCHS=x86_64` at the build invocation level.

**Dolphin native artifact preparation:** run `make prepare-dolphin DOLPHIN_SLICE=ios`
(or `tvos` for a tvOS device) before resolving the shipping workspace. `make open`
prepares both Azahar and Dolphin. Shipping and Tuist share `PVDolphin-Dynamic`;
SwiftPM owns the bridge, wrapper, Core.plist, Config and Sys resource bundles.
`make dev-dolphin` prepares its selected slice before generating Tuist.

**PPSSPP:** shipping and Tuist share `PVPPSSPP-Dynamic`. SwiftPM compiles the native
engine, its dependencies and the Swift/ObjC++ wrapper, and owns Core.plist and PSP
assets. No CMake/Xcode project preparation is needed. `make dev-ppsspp` opts into
the native focused iOS device app; Thin retains the independent libretro core.
The checked-in FFmpeg XCFramework includes arm64 device and simulator slices for
iOS and tvOS. Rebuild it with `Scripts/cores/build_ppsspp_ffmpeg.sh`; the legacy
codec headers stay private to PPSSPP.

Build from Xcode: open `Provenance.xcworkspace` and select a scheme. Start with `Provenance-Lite` (fastest build) before moving to `Provenance-Release` or `Provenance-XL (Release)`.

**Note:** Initial builds may fail because some source files are generated lazily at compile time. Retry if Xcode gets the build order wrong on first build.

### Schemes
- **Provenance-Lite (AppStore)** — internal test build only: never published to the App Store and has no users. Not release-gated; don't spend effort on Lite-only upgrade or migration paths (it has its own `lite.realm` since 766c3605ac, with no seed from `default.realm`, by design). Keep it compiling because it's a fast build to validate against.
- **Provenance (AppStore)** — standard release
- **Provenance-XL (Release)** — includes more RetroArch and native cores, not really used but should be kept updated regardless
- Each is a multi-platform target for iOS, tvOS and macOS Catalyst, and macOS where available. iOS and tvOS are our primary focus with possible future other Apple platform support

### CI
GitHub Actions (`.github/workflows/build.yml`) builds all target variants on push/PR to `develop` and `master`.

- **CI cache can shadow source changes.** `actions/cache@v4` caches `Cores/`, `CoresRetro/`, `Dependencies/`, `PVRcheevos/` for submodule speed. A post-restore step runs `git checkout HEAD -- Cores CoresRetro Dependencies PVRcheevos` to un-shadow parent-repo-tracked files. If a CI build ignores your source changes, check that this step ran successfully.

- **xcbeautify hides Run Script output — don't debug CI from the console log.** The build pipes through `2>&1 | tee /tmp/xcodebuild.log | xcbeautify`, and xcbeautify filters out Run Script phase output. `GetModule:` / `MakeFrameworks:` lines therefore never appear in `gh run view` or `gh api .../jobs/<id>/logs`, even when the script ran fine — an empty grep means "filtered", not "never ran". Those lines exist only in the raw log, which is uploaded on failure as artifact `xcodebuild-log-<IPA_NAME>` (3-day retention):

  ```bash
  gh run download <run-id> -n xcodebuild-log-Provenance-iOS
  ```

  The failure-report step also prints, in order: `: error:` diagnostics, the `The following build commands failed:` block, and the last 100 raw lines. It greps `": (fatal )?error:"` with a **leading colon** on purpose — a bare `"error:"` also matches ObjC selectors like `loadStateToFileAtPath:error:` inside `-Wincomplete-implementation` warnings, which floods the report and buries the real errors. Run Script failures (e.g. "Generate Frameworks" exiting non-zero) produce no `error:` line at all and surface *only* in the `build commands failed` block.

- **Symbolicating a crash log.** `release.sh` (local and `testflight.yml`) copies each archive's dSYMs to `build/export/<version>-<build>/dSYMs/<ios|tvos>/` and uploads them to Sentry (`provenance-emu/provenance`, needs `SENTRY_AUTH_TOKEN` or `~/.sentryclirc`; a failed upload only warns). Sentry's crash handler is off, so crashes arrive via MetricKit and on-device `.ips` files. To symbolicate by hand, match the `.ips` binary UUID to a dSYM (`dwarfdump --uuid <x>.dSYM`), then `xcrun atos -arch arm64 -o <x>.dSYM/Contents/Resources/DWARF/<name> -l <load address> <address>` (frames in an embedded framework need that framework's dSYM). Prebuilt binaries — libretro buildbot `*.libretro.framework`, ffmpeg, MoltenVK, Sentry, `PVlibDolphin-ios` — ship no dSYM and stay unsymbolicated.

- **Sideload feed (AltStore/SideStore).** `sideload-feed.yml` writes `apps.json` into the `provenance-emu.github.io` repo's `static/`; that repo's `gh-pages.yml` (Hugo) publishes it to `provenance-emu.com/apps.json`. Three things must agree with the IPA or SideStore refuses the install:
  - `bundleIdentifier` is `org.provenance-emu.provenance` (alpha: `.alpha`), from `ORG_IDENTIFIER` in `Build.xcconfig`. The source's own `identifier` (`com.provenance-emu.provenance.altstore` / `.sidestore`) is a different thing and must not change.
  - `build.yml`'s "Fakesign app" step fills the `$(APP_GROUP_IDENTIFIER)`, `$(ICLOUD_CONTAINER_IDENTIFIER)` and `$(CFBundleIdentifier)` placeholders of `Provenance-AppStore.entitlements` from the built Info.plist before `ldid`; a new build-setting placeholder in that file needs a line there.
  - A stale live feed (compare `buildVersion` with the alpha release) means the site deploy failed, not the feed job. Hugo is pinned to 0.169.0 there because 0.170 dropped the extended build the theme's Sass needs. `gh workflow run sideload-feed.yml --ref develop` regenerates the feed by hand.

## Architecture

### Module Structure
The app is split into ~26 `PV*` Swift Package frameworks. Key modules:

- **PVAppIntents** — Siri and App intents
- **PVAudio** — Swift audio apis
- **PVCheevos** — RetroAchievements API integration
- **PVCoreAudio / PVAudio** — Audio engine and playback
- **PVCoreBridge** — Protocol/bridge between app and emulator cores
- **PVCoreBridgeRetro** — RetroArch-specific core bridge
- **PVCoreLoader** — Dynamic loading of emulator core packages
- **PVEmulatorCore** — Base classes for emulator implementations
- **PVFeatureFlags** — Feature flags manager
- **GamepadKit** (separate repo, github.com/Provenance-Emu/GamepadKit, shared with iFly and iCube) — the synthesized extended gamepad for pads the system exposes without one (Switch Online SNES/N64/Mega Drive pads, plain USB/Bluetooth HID pads): name tables, positional fallback, pad family, wrap rules, pause triggers, the wrapping `PhysicalProfileController` (Objective-C name `GPKPhysicalProfileController`, which `PVIsPhysicalProfileController` looks up). Provenance's choices are `PhysicalProfileConfiguration.provenance` in PVSupport (`Controller/PhysicalProfile/ProvenancePhysicalProfile.swift`); `PVControllerManager` holds the wrappers. Change the package there, run its **Release XCFramework** workflow, then bump the requirement in `PVSupport/Package.swift` and `PVUI/Package.swift` and the pin in `Provenance.xcworkspace`'s `Package.resolved` by hand
- **PVHashing** — ROM file hashing for identification
- **PVHelp** (separate repo, github.com/Provenance-Emu/PVHelp, shared with iCube) — wiki navigation, page fetch/cache and GitBook preprocessing. App-neutral: Provenance's URLs, page paths and offline SUMMARY.md are `ProvenanceWiki` in PVUIBase (`Resources/WikiContent`)
- **PVJIT** — JIT compilation support for emulator cores
- **PVLibrary** — Data models, Realm persistence, game database, CloudKit sync
- **PVLogging** — Logging infrastructure (CocoaLumberjack-based)
- **PVLookup** (separate repo, github.com/Provenance-Emu/PVLookup, shared with iFly and iCube) — game metadata, artwork and cheat lookup over libretrodb, OpenVGDB, TheGamesDB, ShiraGame and the libretro cheat database. Ships no database bytes (see "Lookup databases" below). Change it there, tag a release, then bump the pin in `Provenance.xcworkspace`'s `Package.resolved` by hand
- **PVLibrarySnapshot** (separate repo, github.com/Provenance-Emu/PVLibrarySnapshot, shared with iCube and iFly) — the App Group snapshot and cover JPEGs the tvOS Top Shelf reads. Provenance's configuration (app group, `provenance://open?md5=` launch URL) is `PVLibrarySnapshotConfig` in PVAppIntents; PVUIBase `LibrarySnapshotWriter` (tvOS only for now) writes it from `WidgetDataWriter.writeFromRealm()`. Widgets and Quick Look still read `PVLibrarySnapshotLegacy` (`widget.*` keys), whose type names collide with the shared package's: no file may import both
- **PVNetplay** — Central netplay support code for retroarch and game center
- **SkinKitBezels / SkinKitBezelsUI** (in the SkinKit repo, github.com/Provenance-Emu/SkinKit, shared with iCube and iFly) — the TV around the game picture: selection rules, bundled TVs, image bezels, The Bezel Project, the pause-menu strip and the picker. It runs no shader and stores nothing itself. Provenance's side is `ProvenanceBezels.swift` in PVUIBase `ExternalDisplay/` (the `Defaults` keys and `DefaultsBezelSettings`, `ProvenanceBezels.configure()`, scene to `ResolvedShader`); the renderer and emulator glue stay in PVUIBase. Change the package in SkinKit, then bump the revision in `PVUI/Package.swift`, `PVTouchOverlay/Package.swift` and every `Package.resolved` by hand. Design: `docs/superpowers/specs/2026-11-19-shared-bezel-module-design.md`
- **PVPLlists** — Core and System plist processing and other serializer
- **PVPatching** — ROM/disc patches (IPS, IPS32, BPS, UPS, PPF, xdelta3): import, matching, cache, Patch Applier, patch creation, online catalog
- **PVPatchEngine** — the streaming patch engine PVPatching applies through (bounded memory, 64-bit offsets, vendored Apache-2.0 xdelta3). Its own repo, github.com/Provenance-Emu/PVPatchEngine, which iCube and iFly also depend on by URL: change it there, tag a release, bump the version in `PVPatching/Package.swift`. Only `PVPatching/Sources/PVPatching/Engine/EngineBridge.swift` may import it (its `PatchFormat`/`PatchError`/`PatchProgress` clash with PVPatching's)
- **PVPrimitives** — Base data types shared across modules
- **PVSystems** (separate repo, github.com/Provenance-Emu/PVSystems) — `SystemIdentifier` and per-system metadata (TheGamesDB/libretrodb/OpenVGDB IDs, RetroAchievements console IDs, per-game BIOS manifest). Shared with iCube and iFly: change it there, tag a release, then bump the pin in `Provenance.xcworkspace`'s `Package.resolved` by hand
- **PVQuicklookSupport** — iOS and macOS Quicklook api support code
- **PVRcheevos** — RetroAchievements C client integration
- **PVSettings** — User preferences
- **PVShaders** — video filters: Provenance's hand-written Metal filters, the bundled libretro slang library (runtime in `PVSlangRuntime`), filter catalog/selection store, previews, non-linear stretch
- **PVSupport** — Shared utilities
- **PVThemes** — UI Theming Support
- **PVTouchOverlay** — Programmatic on-screen controller: layout families, live editor, shared touch primitives
- **PVUI** — SwiftUI-based shared UI components
- **PVWidgets** (separate repo, github.com/Provenance-Emu/PVWidgets, shared with iCube and iFly) — the home screen game list widgets: grid and list drawn from the widget's real size (`WidgetLayoutEngine`), the Show and Layout options on the edit screen, cover decoding. Provenance's side is `Extensions/ProvenanceWidgets/Widgets/ProvenanceFeedWidgets.swift` (`ProvenanceWidgetDataSource` reads the `widget.*` app group keys, `ProvenanceWidgetTheme`). Its lists are Recently Played, Continue, Favorites and Recently Added; Continue is the newest save state of each game (`widget.continueGames`, written by `WidgetDataWriter.writeFromRealm()` through `WidgetContinueSelection`), and its entries carry a `saveStateID` so a tap opens `provenance://open?saveStateId=`. Lock Screen, StandBy, stats and Live Activity widgets are still drawn in the extension. Change the package there, tag a release, then bump the pin in both `Package.resolved` files by hand
- **PVWebServer** (separate repo, github.com/Provenance-Emu/PVWebServer, shared with iCube and iFly) — the Network.framework HTTP and WebDAV server, both on one port. Change it there, tag a release, then bump the requirement in `PVWebServerHost/Package.swift` and the pin in `Provenance.xcworkspace`'s `Package.resolved` by hand
- **PVWebServerHost** — Provenance's side of the web server: `PVWebServerManager`, the port map, the file-manager page and its routes, the debug API. App code imports this, never `PVWebServer`, whose `PVWebServer` class shares the module's name

### Emulator Cores (`Cores/`)
Each core lives in `Cores/<CoreName>/` and typically contains:
- A git submodule with the upstream emulator source
- An Xcode project (`PV<Core>.xcodeproj`) and/or `Package.swift`
- A bridge layer (`PV<Core>Core/`) with `PV<Core>CoreBridge+Controls.mm` (Objective-C++) connecting the emulator to `PVCoreBridge`

Cores depend on `PVEmulatorCore`, `PVCoreBridge`, `PVSupport`, `PVObjCUtils`, and `PVLogging` via relative SPM paths.

RetroArch-based cores live in `CoresRetro/RetroArch/` and use `PVCoreBridgeRetro`.

**Core taxonomy — not every `Cores/PV*` directory is an active shipping core.**
- **Active native PV* cores** (custom forks or long-supported legacy we
  actively extend): Azahar, Dolphin, FCEU, Genesis-Plus-GX, Mednafen,
  Mupen64Plus, ProSystem, snes9x, Stella, plus mGBA, PicoDrive and TGBDual
  for native-only features. Source of truth:
  `docs/superpowers/specs/2026-10-10-core-audit.md` (KEEP rows). Retired
  cores live on as `PVCore.retiredCores` entries (`RetiredCoreMigration`,
  `RetiredBatterySaveMigration`); `Cores/Debug` stays for its `PVDebug.c` simulator stub; no new `Cores/` project without an audit row.
- **Deprecated native cores** (`PVCore.deprecatedCores`): Atari800, Bliss,
  CrabEMU, Gambatte and VisualBoyAdvance-M still ship because they shipped in
  3.3.x and users have save states on them that the libretro dylibs cannot
  load, but the libretro cores are the recommended choice. Pickers label them "(Deprecated)" and sort them last;
  nothing migrates away from them. Don't extend them.
- **Pruned (2026-10, `feature/prune-dead-cores`):** 27 `Cores/` projects that
  duplicated a libretro buildbot dylib or were never wired were deleted:
  PokeMini, VirtualJaguar, O2EM, Desmume2015, melonDS, BeetlePSX, DosBox, DuckStation,
  FreeIntv, GameMusicEmu, Gearcoleco, JollyGoodEmulation, Mini_vMac, Mu,
  Mupen64Plus-NX, Play, Potator, Reicast, Sudachi, VecX, Yabause, fuse, opera,
  pcsx_rearmed, sm64ex, snesticle, supergrafx. Their games run on the thin
  wrapper through the replacement table in `PVCore.swift` where a replacement exists (17
  entries); cores that were disabled or never shipped have no entry.
- **Rule of thumb:** if a libretro buildbot dylib already serves the
  core and the thin wrapper handles it, fix the thin wrapper (or the
  upstream dylib via Provenance fork), not a native PV* shell.
  The whole point of the thin wrapper is to make those cores feel
  basically native without per-core PV* maintenance.

**Wrapper platform defaults — patch the right file:**
- **Both iOS and tvOS** now default to the THIN libretro wrapper
  (`PVCoreBridgeRetro/Sources/PVLibRetro/PVThinLibretroFrontend.mm`
  + `PVThinLibretroCore*.swift`). dlopen + function pointers against
  the libretro buildbot dylibs; no full RetroArch runtime.
- **PPSSPP runs on the THIN wrapper, on Vulkan** (no force-route since `2f09fd7802`, 2026-05-28). On GLES, PPSSPP spawns its own render thread (`useEmuThread = GPUCORE_GLES`) that never has a current EAGL context, so GL can't work on thin; `GET_PREFERRED_HW_RENDER` returns Vulkan for PSP and GL is rejected (`e66b2a28a4`, `79a091c4b2`), with `context_reset` deferred until after `retro_load_game`. A failed deferred Vulkan setup now fails the load, and fence waits are bounded (`f87b9d17e1`).
- **Thin `rendersToOpenGL` is true for every HW-render core, Vulkan included.** `PVThinLibretroFrontend` returns `_hwRenderRequested`, so a Vulkan core takes the "OpenGL" branch of `PVMetalViewController.draw(in:)` and never reaches the software-upload path. `rendersToVulkan` is the one that distinguishes them.
- **Thin core options are replayed at boot, not read on demand.** The frontend holds option values only in memory; `PVThinLibretroCore.applyPersistedCoreOptions()` pushes the saved ones in from `afterCoreInitBlock` (after `retro_init`, before `retro_load_game`). The UI stores a switch state or a choice *label*; `ThinCoreOptionDefinition.rawValue(forStored:)` maps it to the core's value. A replay that never finishes booting is skipped once on the next launch.
- The thick RetroArch wrapper (full in-process RetroArch, `PVRetroArch.framework`) has been removed; every libretro core runs on thin. What remains under `CoresRetro/RetroArch/` serves thin: `Core.plist` (the libretro core list, bundled via the `PVCoreLoader` resource symlink `RetroArchCore.plist`), `scripts/` (dylib download/packaging, `cores.yml`), `modules/` and `libretro-super`. A core from that list is available (`PVCore.hasCoreClass`) only when its `<name>.libretro.framework` is in the app bundle. Its top-level `com.provenance.core.retroarch` entry (the old launcher) is `PVDisabled`; its `PVRetroArch.PVRetroArchCoreCore` principleClass strings stay because `PVCoreFactory` keys on them.
- **Thin netplay is libretro netpacket (env 78) only** — cores that register it (gpSP, melonDS DS) get netplay; RetroArch rollback netplay went with the RetroArch runtime. `NetpacketTransport` (PVNetplay) carries packets over framed TCP; `PVThinLibretroFrontend` hands every netpacket callback to the core on the emulation thread from a per-frame pump before `retro_run`, never from the network queue. Hosts advertise Bonjour `_provenance-np._tcp`, which must stay listed in every app Info.plist's `NSBonjourServices`. Cores with their own netplay socket (Dolphin ENet, mGBA, Mednafen, PPSSPP ad hoc) set `netplayAdvertisesOwnRoom = false` (the default) and `PVNetplayManager.host(settings:game:)` publishes the room for them (`NetServiceRoomAdvertiser`); TXT keys live in `NetplayRoomTXTRecord`. Without that, a LAN room is invisible to Browse.
- **Thin wrapper gaps:** deferred Vulkan context setup (GL is now eagerly activated; Vulkan still deferred). BIOS files synced from `BIOSPath` into system directory before `retro_load_game`. `ScalingMode` integration works (via `PVMetalViewController` + DeltaSkin skin container). Fast-forward wired (`setGameSpeed:` override syncs `_speedMultiplier` + `_audioPaused`).

### App Targets
- **Provenance/** — Main iOS app
- **ProvenanceTV/** — tvOS-specific app target
- **Extensions/** — Spotlight indexing, TopShelf (tvOS)

### Persistence
- **Realm** for local metadata, game library, and CloudKit record IDs
- **CloudKit** for syncing ROMs, save states, and BIOS files across devices
- Realm objects are thread-confined: pass Object IDs or freeze objects for cross-thread access (see DEVELOPER.md for patterns)

### Key Patterns
- CloudKit syncers manage records by directory scope (ROMs, Save States, BIOS) with deterministic record IDs
- Emulator cores are loaded as dynamic packages at runtime via `PVCoreLoader`
- Controller input mapping is handled per-core in `*Bridge+Controls.mm` files

## Linting & Formatting

**SwiftLint** (`.swiftlint.yml`):
- Line length: 200 chars
- Only lints: `Provenance`, `ProvenanceTV`, `PVLibrary`, `PVSupport`, `TopShelf`, `Spotlight`
- Excludes: `Cores`, `Carthage`, `Scripts`, `fastlane`, `.build`
- `force_cast` and `force_try` are warnings (not errors)

**SwiftFormat** (`.swiftformat`):
- 4-space indent, no indent for `case`
- Excludes: `Carthage`, `Cores`

## Important Conventions

- The `develop` branch is the main development branch
- Emulator core submodules are in `Cores/<name>/<upstream-submodule-dir>` — avoid modifying third-party upstream source directly
- Each PV* module is a standalone Swift Package with its own `Package.swift`
- The top-level `Package.swift` is minimal (legacy SPM support for PVLibrary only); the real build system is the Xcode workspace
- Build variants (Lite/Standard/XL) differ in which cores are included; see `CoresRetro/RetroArch/Scripts/` for core lists per target

### Build & toolchain gotchas

- **Most workspace `.xcodeproj`s list sources explicitly** (e.g. the remaining native core projects), so a new file compiles in SwiftPM yet breaks the archive build. `Scripts/audits/check_pbxproj_sources.py` (CI: `xcode-project-sources.yml`) flags a source file sitting beside compiled ones that its project doesn't reference.
- **Every script under `Scripts/` or `CoresRetro/RetroArch/scripts/` must be in `Scripts/maint/jobs.toml`** (as a job, or under `[ignore]`); `maint.yml` fails PRs that add an unregistered one. `make maint` (dashboard) / `python3 Scripts/maint/maint.py status` show which generated files are stale. Scripts that find the repo root from their own path sit two levels deep (`Scripts/<category>/`).
- **PVUI cannot build inside a git worktree.** The PackageBuildInfo plugin reads `.git/HEAD`; a worktree's `.git` is a file. Run PVUI tests from an rsync'd copy with a fake `.git/HEAD` and submodule symlinks (see the Phase 1 overlay plan, Global Constraints).
- **`gh issue list` has no `--sort` flag.** Use `gh issue list --search "sort:created-desc"` or `gh issue list --json number,title,createdAt --jq '.'` for sorted/filtered queries.

### Dev workspace (Tuist)

A second, generated workspace for fast iteration. `Provenance.xcodeproj` still ships
(CI, fastlane, release.sh). Spec: `docs/superpowers/specs/2026-10-10-dev-workspace-design.md`.

- **Generate / open:** Tuist 4.200.0 is pinned in `.mise.toml`. Run `mise exec -- tuist generate --no-open`
  (or `make dev-generate`) from the repo root; `make dev` also opens `Provenance-Dev.xcworkspace`.
  Generated files (`Provenance-Dev.xcworkspace`, `Dev/Provenance.xcodeproj`, `Dev/Derived`) are
  gitignored. Never commit them. The Tuist project is named `Provenance` and lives in `Dev/`
  because `Build.xcconfig` derives bundle ids, the app group and the iCloud container from
  `$(PROJECT_NAME:lower)`.
- **Focused apps:**
  - `Provenance-Dev-UI`: mGBA, Stella, snes9x.
  - `Provenance-Dev-Thin`: no native cores; 4 libretro dylibs (mednafen_psx_hw, mupen64plus_next, snes9x, ppsspp).
  - `Provenance-Dev-Azahar`: Azahar.
- `Provenance-Dev-EmuThree` (opt-in, iOS device): `make dev-emuthree` uses the same
  `PVEmuThree-Dynamic` SwiftPM product as shipping. The package compiles the legacy engine
  and bridge sources and selects the arm64 iOS/tvOS device or simulator vendor slice;
  no core Xcode project is needed. Rebuild those slices with
  `python3 Scripts/cores/build_emuthree_vendors.py`.
  - `Provenance-Dev-Dolphin` (opt-in, device only): `Cores/Dolphin/Package.swift` wraps
    `PVlibDolphin.xcframework` as a `.binaryTarget`. SwiftPM will not load the package until
    `build_slice.py dolphin <slice>` has produced the xcframework, so `make dev-dolphin` runs it first
    and sets `TUIST_DEV_DOLPHIN=1`; without that variable the app and package are not in the generated
    project (CI never sets it). The ObjC++ target reaches the Swift module through the runtime
    (`#if SWIFT_PACKAGE` in `PVDolphinCore.mm`), because SwiftPM can't build the mixed target as one.

  Build with `make dev-ui|dev-azahar|dev-thin` (derived data in `build/dev-dd`; override with
  `DEV_DERIVED=`). Each app is one iOS+tvOS target with bundle id
  `org.provenance-emu.provenance.dev.<slug>`.
- **Simulator builds are ad-hoc signed by `Dev/Config/Dev.xcconfig`.** Never pass
  `CODE_SIGNING_ALLOWED=NO` to a dev build: the app then dies in dyld on the unsigned embedded
  MoltenVK.
- **Dev apps are arm64-only; Intel is unsupported** (decided 2026-10-12: no Intel Mac runs a
  supported Xcode). `DevSettings` sets `EXCLUDED_ARCHS[sdk=*simulator*] = x86_64` for every focused
  app, and the Makefile, harness and both CI workflows also pass `EXCLUDED_ARCHS=x86_64` to
  xcodebuild, because a project setting never reaches package targets (CI kept compiling x86_64
  for every package without it). Prebuilt cores need no x86_64 slice and SwiftPM core targets need
  no per-arch source lists. Don't add x86_64 workarounds (stubs, generic-source fallbacks) here.
- **The dev workspace has no committed Package.resolved, so it resolves the newest remote
  packages.** Anything that only works because `Provenance.xcworkspace`'s resolved file pins an
  older version breaks here first. Fix such breaks with a version cap in the declaring package,
  not with xcodebuild flags.
- **Helpers:** `Tuist/ProjectDescriptionHelpers/` holds `CoreProduct` (the core table),
  `FocusedApp` (the target template plus `FocusedApp.all`), `LibretroCores` and `DevSettings`. Tuist
  only finds helpers at `<root>/Tuist/ProjectDescriptionHelpers`; don't add a `Dev/Tuist/`.
- **How cores get in:**
  - SwiftPM dynamic cores are embedded with `.package(product:, type: .runtimeEmbedded)`.
  - Cores from a hand-maintained `Cores/<X>/*.xcodeproj` are linked by `-framework <Product>` in `OTHER_LDFLAGS`.
    That project is referenced from `Workspace.swift` (Xcode then builds it as an implicit dependency),
    and the "Embed core frameworks" post script copies and signs the framework. Tuist can't
    depend on targets of projects it doesn't generate.
- **Libretro dylibs per app:**
  - `FocusedApp.libretro` names (cores.yml) become a pre script calling
    `CoresRetro/RetroArch/scripts/get-modules.sh --urls <file>`, plus a post script running
    `make_frameworks_retroarch.sh` and `validate_frameworks.sh`.
  - `--urls` keeps its own state dir (`modules_compressed/<iOS|tvOS>-urls-<sha12>`) and never prunes the shared `modules/`.
  - The buildbot dylibs are iOS-platform binaries and cannot `dlopen` in a simulator, so
    **Provenance-Dev-Thin plays games on a device only**.
- **Manifest checks:** `Scripts/dev/check_dev_manifest.sh` compiles the helpers against Tuist's
  `ProjectDescription.framework` and checks three things: every libretro name is enabled in cores.yml,
  every path exists, and no local package is declared twice. Prebuilt artefacts (e.g. `PVlibDolphin.xcframework`) are
  required only for rows a `FocusedApp` uses.
- **Harness:** `make dev-harness ROM=<path> TARGET=ui|azahar FRAMES=n CORE=<id> SIM_DEVICE=<udid|booted>`
  builds the app, launches it with the `-PVHarnessROM`, `-PVHarnessCore`, `-PVHarnessFrames`,
  `-PVHarnessOut` and `-PVHarnessExit` launch arguments, and copies `screenshot.png`, `frames.json`, `log.txt` (or
  `error.txt`) to `build/harness/<Scheme>/`. `TARGET=thin` is refused (exit 2): Thin runs on a device only.
  Synthetic test ROMs come from `Scripts/dev/make_harness_rom.py` (2600 and gba). Frame counts are
  time-based estimates (`"frameCountSource": "estimated"`). Its first catch was a native Stella VFS
  regression (`16da1e4c40`).
- **Core slices:** `Scripts/cores/build_slice.py <azahar|dolphin> <ios|ios-sim|tvos|tvos-sim>
  [--print-key|--force|--xcframework|--cache-dir DIR|--no-fetch|--upload]` builds, downloads or links one slice.
  - The key is a content hash: submodule working tree (dirty edits bust the cache; `--force` rebuilds),
    the nested commits HEAD records plus any nested repo checked out elsewhere (not
    `submodule status --recursive`, whose list depends on which unused submodules are initialized),
    build script and toolchain, flags, the exact Xcode build and SDK, and Azahar's MoltenVK slice.
  - Dolphin keys only on the dolphin-ios paths its CMake build reads (`DOLPHIN_BUILD_PATHS`: top-level
    CMake files, `Externals`, `Source/Core`, `Source/iOS/Library`, `ApprovedInis.json`), as HEAD tree
    hashes plus dirty edits under them. iCube app commits and edits there no longer force a rebuild;
    if the build starts reading a new path, add it to that list.
  - The cache is `$PV_CORE_CACHE` or `~/Library/Caches/Provenance/cores/<core>/<slice>/<key12>/`.
  - `--remote[=HOST]` (`make prepare-<core> REMOTE=1`, or `PV_CORE_REMOTE`) builds a miss on the Studio
    (`studio-cable`, then `studio-runner`): the build inputs rsync to `~/Builds/pv-slices/<core>` there and
    the framework comes back. Dolphin syncs only `DOLPHIN_BUILD_PATHS`, so iCube's 31 GB app tree stays home.
  - On a hit, the legacy `build/xcframework/<Product>-<slice>.framework` path is a symlink into it.
  - **Shared cache:** a local miss first downloads `<core>-<slice>-<key12>.zip` (32 MB for Azahar's
    162 MB slice) from the `core-slices` release of public `Provenance-Emu/core-slices`
    (`PV_CORE_SLICE_REPO` overrides); no asset or no network builds as before, `--no-fetch` /
    `PV_CORE_FETCH=0` skips it. CI's "Share core slices" steps run `--upload` (needs the
    `CORE_SLICES_TOKEN` secret; a no-op when the asset exists; keeps 6 keys per core and slice).
    Keys only match on the same Xcode build, so keep the Studio runner and dev Macs on one Xcode.
    Upload by hand only slices built with this Mac's Xcode: a `--remote` build uses the Studio's
    while the key names this Mac's.
  - Only `--xcframework` repacks the multi-slice xcframework (Dolphin's is repacked after every miss).
    If its hard links fail, set `PV_CORE_CACHE` to a folder on the repo's volume.
- **CI:** `build.yml` and `testflight.yml` cache `~/Library/Caches/Provenance/cores` per platform,
  keyed on `build_slice.py --print-key`, and upload them to the shared cache. `dev-workspace.yml` smoke-builds `Provenance-Dev-UI` on
  both simulators (Tuist via mise, which needs `GITHUB_TOKEN`).
- **Pruning rule:** no new `Cores/` project without an audit row in
  `docs/superpowers/specs/2026-10-10-core-audit.md`.

### Azahar core build gotchas

- **Shipping Xcode and Tuist consume `PVAzahar-Dynamic` from `Cores/Azahar/Package.swift`.** Prepare its cached CMake-built `PVlibAzahar.xcframework` before package resolution: `make prepare-azahar AZAHAR_SLICE=ios` (or `ios-sim`, `tvos`, `tvos-sim`). `make open`, dev generation, CI and release entry points do this automatically. A cold slice takes ~30–40 min and needs cmake, ninja and python3 ≥ 3.10. The content key includes the submodule/externals, builder, toolchain, Xcode/SDK and MoltenVK slice; a hit reuses native output and refreshes `build/headers`. Force a rebuild with `build_slice.py azahar <slice> --force --xcframework`.
- **The package graph always declares the native binary.** Missing output must be prepared before resolving; a build phase cannot produce an XCFramework early enough. The package's ObjC++ bridge (`PVAzaharBridge`) must never import the Swift module (`PVAzahar-Swift.h`): that is a target cycle. The Swift core pushes `renderViewClass` and `userDirectoryPath` into it from `init`, and runs its per-load setup (options, `respectsMuteSwitch`, emuThreeDS import) from the bridge's `willLoadFile` hook. A `loadFile` override on a Swift core never runs: `PVEmulatorViewController.createEmulator` calls `bridge.loadFile` for every `ObjCBridgedCore` (and `PVEmulatorCore.loadFile` only throws), which is how 3.4 TestFlight shipped "Azahar has no user directory".
- **PVlibAzahar is arm64-only, and so is every simulator build.** `PVAzahar` excludes x86_64 simulator slices, as do `Build.xcconfig` (the shipping app) and the dev apps; the old link-only x86_64 stub is gone. Package targets ignore project settings, so generic-simulator builds also pass `EXCLUDED_ARCHS=x86_64` to xcodebuild.
- **Never include azahar's `core/hle/service/nwm/nwm_uds.h`.** Azahar headers come in with `-idirafter`, so its `#include "network/network.h"` resolves to the SDK's Network framework header instead. The bridge includes azahar's own copy as `"network.h"` via a narrow `HEADER_SEARCH_PATHS` entry.
- **Emulator changes go on the fork.** Commit them to `Provenance-Emu/azahar` branch `provenance` and list them in `Cores/Azahar/PATCHES.md`. Never edit `Cores/Azahar/azahar` in place.
- **The tvOS user root is Caches.** `PVAzaharCore.userRootURL` is `Documents/Azahar` on iOS and `Library/Caches/Azahar` on tvOS, where Documents is not writable.
- **`-fcxx-modules` is on** so the ObjC++ glue can `@import` its PV* dependencies. It must not import `PVAzahar-Swift.h`.
- **`runOnEmuThreadAndWait:` jobs can outlive their timeout.** Capture only by value or `shared_ptr`, never by reference.
- **PVAzahar links with `-unexported_symbols_list unexported_symbols.txt` (`__Z*`).** dyld coalesces *exported* weak C++ definitions (template instantiations, inline functions) across every loaded image. PVlibDolphin loads first and exports its own glslang and fmt instantiations from different library versions, and azahar's shader compiler crashed in glslang's parser after calling Dolphin's `addSwizzle`. Keep the C++ surface private; apply the same to any new core framework that static-links glslang, fmt, SPIRV-Cross or similar. PVEmuThree uses the same list. PVlibDolphin cannot (the PVDolphin bridge imports Dolphin's C++ API, including weak `MMU::HostRead<>` instantiations), so dolphin-ios's `BuildiOSXCFramework.py` relinks a second time with a generated list of third-party weak symbols via `-DDOLPHIN_UNEXPORTED_SYMBOLS_LIST`; the global `CMAKE_SHARED_LINKER_FLAGS` never reaches the `dolphin` target. Audit a built app with `nm -m <fw> | grep 'weak external'` per framework and `comm -12` the sorted lists.
- **Keep C++ visibility filtering at the final framework link.** Compile-time hidden visibility lets Xcode's SwiftPM `ld -r` step localize bridge definitions before the Swift module and engine can resolve them. `Package.swift` forwards `-ObjC` with `-Xlinker` for the Swift link driver; `unexported_symbols.txt` hides C++ symbols in the final image.

### Metal rendering gotchas

- **A GPU hang is fatal for the session.** After two GPU restarts iOS refuses every command buffer the app submits (`kIOGPUCommandBufferCallbackErrorSubmissionsIgnored`, kernel log "Deny submissions/ignore app"); a new `MTLCommandQueue` is refused too, so the picture stays black until the app is relaunched. Prevent the hang instead of recovering: `directRender` draws the plain picture while a TV is loading (`GameExternalOutputView.isBezelPending`) rather than the full-screen filter the TV replaces. To see the first error on a TestFlight build, stream the device log: `idevicesyslog -n -u <udid>` (the network stream stalls after about 30 s; restart it in a loop). Messages are `<private>` but file and line are not.
- **`CAMetalLayer.nextDrawable` blocks forever when backgrounded.** Metal reclaims drawables during background. The CA runloop observer fires `MTKView.draw(in:)` before `didBecomeActiveNotification`, so `currentDrawable` deadlocks the main thread. ALL `draw(in:)` implementations MUST early-return when `UIApplication.shared.applicationState != .active`.
- **`@synchronized(self)` in emulation loop vs main thread.** The emu loop holds `@synchronized(self)` around `executeFrame` at 60fps. Any main-thread code that acquires the same lock (e.g., `setPauseEmulation`) will starve. Set atomic flags BEFORE acquiring the lock so the emu loop sees the change and releases.
- **Thin wrapper reports its geometry/aspect/sample-rate LATE.** `PVThinLibretroFrontend` populates `_rawAVInfo` (geometry, aspect, `timing.sample_rate`, fps) only at the END of `startWithROMPath` — which runs inside `startEmulation`, NOT during `loadFile` (that only dlopens the core). But `createEmulator()` sets up the audio graph (`setupAudioGraph`/`startAudio`) AND the DeltaSkin viewport BEFORE `core.startEmulation()`. So anything that reads the core's geometry/aspect/sample-rate at view/audio-setup time gets the fallback defaults (`?: 640/480/256`, `audioSampleRate → 44100`), not the real values. Native/thick cores populate av_info during `loadFile`, so they don't hit this. This has caused: (1) thin-wrapper audio built at 44100 then never rebuilt → bassy/glitchy (fixed by rebuilding the audio graph after start if the rate changed, #cb40fef061); (2) skin render view stuck full-screen/wrong-size until rotation because the viewport was computed before geometry settled (fixed by recomputing on layout-settle, #a63e1622f1). Pattern for any new feature that reads core geometry/rate: recompute/refresh AFTER `startEmulation`, gated on the value actually having changed.

- **External display (cabled or AirPlay): the picture is drawn twice, the GPU view never moves.** The display arrives as a `.windowExternalDisplayNonInteractive` scene (`PVExternalDisplaySceneDelegate` → `ExternalDisplayCoordinator`); until a window is put on it the system mirrors. An app built with the iOS 27 SDK gets that scene only while a view controller has a scene accessory registered (`UISceneAccessory.externalNonInteractive`, `registerExternalDisplayAccessory()` on the emulator view controller); the registration is enabled only while the game goes to the display, so Mirror Device holds no scene and `isExternalDisplayAttached` asks the registration instead. Before iOS 27 the system connects the scene by itself. `PVEmulatorViewController.updateExternalDisplay()` adds a window holding a `GameExternalOutputView`, and `PVMetalViewController.directRender` draws each frame snapshot into it as well (`presentOnExternalOutput`, with that screen's own filter: `ShaderScope.screen(.external)`). "Picture off on the device" is `blanksPicture` (a black frame), not a hidden view: some 35 skin and viewport call sites re-parent or re-frame the GPU view, which is why the old "move the GPU view to a `UIWindow.screen`" code never worked. `ExternalDisplayPlan` (PVSettings) holds the rules. The device's skin can be drawn around the picture there as artwork (`ExternalDisplaySkin`: Always / Real Skins Only / Never): `ExternalDisplaySkinLayout` picks a landscape layout that frames exactly one screen (a `tv` or `externalDisplay` one first, else the device layout with the largest picture on that display) and the output view draws the skin's image over the picture. Cores that present on their own surface (`presentsCoreFrames == false`: Dolphin, Azahar, native PPSSPP) are mirrored. The external window is never key.

- **TVs around the picture on an external display are data, drawn in two stages.** `TVBezelCatalog` (SkinKitBezels) reads its bundled `Resources/TVBezels/catalog.json`; each TV names a format 2 skin document whose one `screen` node is the tube (centred, on the 1920x1080 `tv` canvas) and whose other nodes draw the cabinet and room. `presentOnExternalOutput` first draws the game through the screen filter into a tube-sized texture (`GameExternalOutputView.tubeTarget`), then runs a `bezel/uborder` preset over the 16:9 scene with that texture as its picture and the rendered artwork as its `BORDER` texture (`ShaderTextureOverrides`). `TVBezelShader` (SkinKitBezels; its filter rules are an extension in `ProvenanceBezels.swift`) holds the preset ids and the measured geometry rule: `fr_zoom` is the tube's height as a percentage of the scene's **width**. Room light uses `uborder-koko-ambi`, whose built-in crt-nobody look is turned down by `neutralTubeValues`; its ambient passes run at the tube's size, so it costs several times the plain preset. Only one thing may bend the picture: a library filter's curvature switch is forced off inside a TV, and a built-in filter that curves flattens the TV's glass instead. The shader's centre parameters use mismatched units, so off-centre tubes do not work yet. Design: `docs/superpowers/specs/2026-11-11-external-display-tv-bezels-design.md` (pieces 2 and 3, imported bezels and format 2 live effects, are not built).

- **A TV shows around the game by default, on the device too.** The stored choice (`externalDisplayBezel`) defaults to `"auto"`: `ExternalDisplayBezelRules.resolve` gives a system whose screen type is CRT the TV that lists it, else `living-room-tv`, and gives handhelds none; a stored `""` is still None. `TVBezelCatalog.resolve` and `PVEmulatorViewController.resolvedBezel()` are the one path both screens use. Whether the device may draw it is `GameplayBezelPlacement` (SkinKitBezels): Apple TV always; elsewhere in landscape with a controller or the generated controls, never around a skin, never in the layout editor or with the light gun's touch layer up. Portrait counts like landscape (`supportsPortrait`): there the bezel presets cannot place the tube, which is at the top, so `GameExternalOutputView.showPortraitBezel` lays the TV's portrait room over the picture as a plain image with a see-through tube (no glass or reflections), the set placed below the window's top safe-area inset (`TVBezelPlainArtwork` `topInset:`). A list of TVs shown over a running game saves through `BezelChoice.chooseForEveryGame`, never by writing `externalDisplayBezel`: a game's pin or artwork would keep hiding the choice. `SlangFilterRenderer` records a failed load per textures key (`hasFailed(_:textureKey:)`), because every built-in TV runs the same preset with its own `BORDER` texture. For a picture of 16:10 or wider a built-in TV is drawn with its 16:9 tube (`TVBezelPictureShape`); a core that reports its shape late has the TV redrawn from `drawBezel`. `updateGameplayBezel()` re-evaluates on rotation, when controls or a skin mount, and on any bezel setting. While a TV shows on iOS the GPU view is forced to the emulator view's bounds inside `applyFrameToGPUView` (the cabinet sits behind the buttons, the picture goes in the tube) and the scaling mode is skipped; pointers that map onto the game use `gameplayBezelPictureFrame`, not the GPU view's frame. Room light is "unset means by device" (`TVBezelRoomLight`, on from Apple GPU family 7). Design: `docs/superpowers/specs/2026-11-19-bezels-on-by-default-design.md`.

- **A built-in TV's room is drawn for the screen's shape, not for 16:9.** `GameExternalOutputView.showBezel` asks `TVBezelCanvas.size(display:seat:)` (SkinKitBezels) for a canvas with the drawable's proportions (4:3 to 2.4:1; height 1080 / 980 / 900 points for the Back / Middle / Front seat, `Defaults[.externalDisplayBezelSeat]`) and `TVBezelScene.make(... canvas:)` lays the TV's document out on it, so the scene is the whole drawable. Use `scene.canvas`, never the static `TVBezelArtwork.canvas`, to map `tubeRect` to pixels. A display outside that range, and a standalone preset's fixed 16:9 scene, are placed by `RenderGeometry.sceneRect(aspect:drawableSize:framing:)`: covering the display with the tube kept on screen, so the rect can be larger than the drawable (a viewport, not a region). On Apple TV the picture view is full screen while a TV shows. Design: SkinKit `docs/specs/2026-11-23-tv-bezels-screen-shaped-scenes-design.md`.

- **The pause menu's Bezels tile opens a strip over the paused game, not a cover.** `BezelSwitcherHost` (SkinKitBezelsUI) holds a `BezelSwitcherModel` (SkinKitBezels, pure) and sets `PVEmulatorViewController.bezelPreview` through `EmulatorBezelSession`, which `resolvedBezel()` reads ahead of the saved settings; nothing is saved until Keep. A `nil` preview is "no preview" and a `""` choice is Off: do not fold them. Inside the strip X and Y are room light and "this game only", L1 and R1 jump groups. Stepping is fast because `TVBezelSceneCache` (app-wide, six scenes) keeps built scenes, and flash-free because `GameExternalOutputView` compiles the next TV in a second processor and `promotePendingBezelIfReady()` swaps it in. Frames drawn through a TV are watched (`watchTVFrame`): `TVFrameFailure` drops the TV for the session on a timeout or page fault, and shows one alert when iOS has revoked GPU access.

- **Imported and downloaded bezels are images laid plainly over the picture, not shader TVs.** `TVBezelLibrary` (SkinKitBezels) is `Bezels/` under the documents root: `Imported/` (a PNG dropped there is adopted by `refresh()`) and `The Bezel Project/<repository>/`. Each image has `<image>.bezel.json` beside it (name, screen rect, system, listed) and a TV's id is `file:<path inside Bezels>`. The screen is read from the image's alpha (`BezelScreenDetector`, SkinKitBezels); a RetroArch overlay `.cfg` carries no geometry and is read only for the image's name and to refuse touch-control overlays. `GameExternalOutputView` shows an image TV with an image view and a screen frame, like the skin path; the two-stage `uborder` path serves the built-in TVs only (through the shader, opaque art hides the reflections, and an off-centre screen cannot be placed). `BezelProjectService` lists a system with one unauthenticated GitHub request (`git/trees/HEAD:retroarch/overlay?recursive=1`; 60 an hour per address; kept 30 days in Caches) and downloads single images from `raw.githubusercontent.com`; the package's `Resources/TVBezels/bezel-project.json` maps system ids to repository suffixes. Which TV shows (`ExternalDisplayBezelRules.bezelID`): the one pinned to the game (`externalDisplayBezelByGame`), then game artwork (`externalDisplayGameBezels`, matched by ROM name in `BezelNameMatcher`, never fuzzily), then a TV that lists the system, then the chosen TV. No Bezel Project artwork may be committed, bundled or used as a test fixture. Design: `docs/superpowers/specs/2026-11-11-external-display-bring-your-own-bezel-design.md`.

### Shader / filter system

- **The slang library is fetched at build time, never committed.** `Scripts/shaders/fetch_slang_shaders.py` downloads the release pinned in `Scripts/shaders/slang-shaders.lock.json` (JoeMatt/slang-shaders-metal, `.oecompiledshader` zips compiled from libretro slang by OpenEmu-Shaders' `oeshaders`), unpacks each preset into a `shader.json` directory (no runtime unzip), merges the hand-written presets in `PVShaders/Library/native-metal/`, and writes `manifest.json`. Every app target (shipping xcodeproj and Tuist `FocusedApp`, `slangShaders:`) copies it into the bundle as `SlangShaders/` via `embed_slang_shaders.sh`. To bump the snapshot: change the lock, run `Scripts/shaders/validate_slang_shaders.sh` (renders every preset on the Mac GPU, writes `slang-shaders-excluded.json`), commit both.
- **Which filter draws is per game.** `ShaderLibraryStore` (PVShaders) holds selections for global / `system:<id>` / `game:<md5>` scopes (game wins), parameter overrides, favorites and recents; selections, parameters and favorites sync through iCloud KVS as timestamped per-key maps (`StampedMap`, merged both ways via `iCloudSettingsSync.register`). Native filters keep their values in their old `Defaults` keys. The legacy `metalFilterMode` key is still bridged into the global selection; its raw values are case names (`Always(vhs)`, not `Always(VHS)`).
- **`ShaderSelection.off`, not `.none`.** A `.none` case on an enum passed as `ShaderSelection?` silently becomes `Optional.none` and clears the scope.
- **Renderers:** `PVMetalViewController` resolves the filter every frame (native → `PVMetalFilterRenderer`, library → `SlangFilterRenderer`, which compiles presets off the main thread and draws the plain picture until ready). Cores that present from their own thread (Dolphin Metal backend, native PPSSPP) use `ShaderPostProcessor`, fed a resolved snapshot on `ShaderLibraryStore.didChangeNotification`. Dual-screen layouts and Azahar are never filtered (pause tiles hidden via `filtersApplyToCurrentLayout`); `LCDScreenFilter` (CIFilter) is the intended DS/3DS look.
- **Filters draw into the picture rect, not the drawable.** Until a skin reports its screen rect the GPU view is full screen; `RenderGeometry.contentRect` letterboxes the picture inside it. Code that draws over the frame must use the same rect (this was the "VHS covers the whole screen" bug).
- **`swift test` in PVShaders runs real Metal tests on the host GPU**, but the SwiftPM CLI only copies `.metal` files: the slang runtime compiles its bundled source as a fallback, while native-filter pipelines (package metallib) exist only in Xcode builds, so those tests skip.

### Lookup databases (PVLookup)

- **The databases are fetched at build time, never committed.** `Scripts/lookup/databases.lock.json` pins five assets by sha256 on a `databases-YYYY-MM-DD` release of Provenance-Emu/PVLookup. Every app target (shipping xcodeproj "Script: Embed Lookup Databases", Tuist `DevSettings.embedLookupDatabasesScript`) runs `embed_lookup_databases.sh`, which fetches them into the gitignored `LookupDatabases/` (cache: `~/Library/Caches/PVLookupDatabases`) and copies the zips to the bundle ROOT, where PVLookup's default `LookupDatabases` source looks for `<file name>.zip` in `Bundle.main`. No `LookupDatabases.configure` call is needed. `make lookup-databases` fetches by hand.
- **`fetch-lookup-databases.sh` is a copy of PVLookup's canonical script**; keep it identical. To bump the databases: publish a new release in the PVLookup repo, then update the lock file.
- **The cheat database generator still lives here.** `make update-cheatdb` writes `build/cheatdb/libretro_cheats.sqlite.zip` for publishing as a PVLookup release asset; the app never builds from it.
- **PVLookup logs through `PVLookupLog`**, routed into PVLogging by `LoggingBootstrapTask` on a serial queue: PVLogging's `log()` holds four `Logger` interpolations, and calling it at the bottom of a deep lookup overflowed a 512 KB concurrency stack in a Debug build (iFly).
- **`PVLookupTypes` and `TheGamesDB` are not products.** Their imports in PVLibrary/PVUI resolve through the `PVLookup` product's transitive modules, as they always did.

### Debugging emulator cores

- **"Black screen" reports: ask for the `[NO-FRAME]` log line.** Five seconds after a successful boot with nothing presented, `PVEmulatorViewController+FirstFrameWatchdog` logs the presenter, render path, pause state, geometry and the GPU view's frame/visibility. Cores that draw to their own view (native Dolphin, PPSSPP, RetroArch `skipLayout`) trip it by design.
- **Per-game core options depend on `CoreOptionsContext.currentGameMD5`.** It is set in `initCore()` before the core initializes and cleared in `quit`; `CoreOptional.currentGameMD5` defaults to it. Without it a core reads only the core-wide key and per-game overrides are silently ignored.
- **flycast cannot be debugged with Xcode attached.** It installs `signal(SIGSEGV, ...)` for VRAM lazy-mapping; Xcode catches SIGSEGV and pauses, breaking the core. Use Console.app (filter `Process = Provenance`) for live logs OR `iOS Settings → Privacy & Security → Analytics → Analytics Data` for `.ips` crash files post-mortem.
- **Sentry's `enableCrashHandler` is disabled** at `SentryBootstrapTask.swift:48` because its SIGSEGV handler conflicts with flycast's MMU path. Do NOT re-enable it. Crash telemetry flows through MetricKit instead.
- **iPad MoltenVK surface_caps lie.** On iPadOS 26 with Stage Manager / adaptive scaling, `VkSurfaceCapabilitiesKHR.currentExtent` / `minImageExtent` / `maxImageExtent` ALL report `view.bounds × contentScaleFactor`, NOT the actual `CAMetalLayer.drawableSize`. They can differ (e.g. 2732×2048 vs 2092×1568). The authoritative source for iOS Vulkan is `metalLayer.drawableSize`. Never clamp against MoltenVK surface caps on iOS.
- **libretro core option key prefixes don't always match the core name.** flycast's options are `reicast_*` (per `CORE_OPTION_NAME` in `shell/libretro/libretro_core_option_defines.h`). Always grep the core's `libretro_core_options.h` before guessing key names.
- **Jaguar numpad uses keyboard input.** The upstream `virtualjaguar-libretro` core reads numpad buttons 0-9/*/# via `RETRO_DEVICE_KEYBOARD` (`RETROK_0`-`RETROK_9`, `RETROK_MINUS`, `RETROK_EQUALS`), NOT joypad buttons. Buttons 7-9/*/# have NO joypad mapping. The thin wrapper dispatches both keyboard events (via `_bridge.setKeyState`) and joypad presses for compatibility.

### Code conventions

- **Library storage: `LibraryLocation` owns the roots; never move library folders by hand.** `URL.documentsPath`/`cachesPath` and `LibraryLocation.current` share one launch-fixed precedence (stored `libraryLocation` → legacy `useAppGroups`, both snapshotted at launch). Flipping `useAppGroups` alone no longer moves files.
  - Moves go through `LibraryMoveCoordinator` (PVFileSystem `LibraryMove/`): journaled in the app's Application Support, verified (size; MD5 under `ROMs/`+`BIOS/`), switched by writing the setting, and cleaned up on the *next* launch after a delta sweep.
  - Leaving the App Group moves every top-level entry except hidden files, `.realm` names and the journal, including entries created after the move started. "Identical" means size **and** MD5, in every folder. A copy-phase conflict moves the destination's own file aside to `Conflicts/` and puts the live file at the real path; the post-switch sweep files a changed source under `Conflicts/`. Nothing is ever deleted or overwritten, and copies go through a hidden temp file and a rename.
  - "RESET TO DEFAULT" must not touch `libraryLocation`/`useAppGroups`. Lite and the full app share the group, so a move keeps a copy while the other app still uses it.
  - A folder picked in Files is `LibraryLocation.pickedFolder`: the security-scoped bookmark is `Defaults[.libraryPickedFolder]`, resolved once per launch by `LibraryLocation.pickedFolderAtLaunch` (never stopped; a failure is `.unavailable` and the UI offers re-pick / App storage / retry). It means two roots: `rootURL` for `ROMs/`, `BIOS/`, `System/` and `savesRootURL` for the five saves folders, which join the picked folder only when `includesSaves` is on. `LibraryFolderInspector` gates every pick (writable, not the library itself, not inside a moved folder). The journal is version 2 (`sourceFolder`, `destinationFolder`, `deduplicateByMD5`, `remaps`).
  - Joining a folder that already has `.provenance-library.json` de-duplicates `ROMs/` and `BIOS/` by size + MD5 under any name; the resulting `remaps` must be applied to the database before cleanup deletes sources, so a remap applier (`LibraryPathRemapper`) has to be registered before `resumeIfNeeded()` (`PVGameLibrary.init` does this). iCloud-located picked folders are watched by `PickedFolderCloudWatcher`.
- **Changing a game's MD5 goes through `GameRekey`, never a delete.** `PVGame.md5Hash` is the Realm primary key, so a ROM rewritten in place ("Replace the Original") needs a new row: `GameRekey.rekey(gameWithMD5:to:crc:fileSize:in:)` copies the game (keeping `id`), re-points saves, cheats, recents, patches, libraries and controller profiles, then raw-deletes the old row. `RomDatabase.delete(game:)` would delete the ROM file, saves and patches. The library MD5 is the importer's (`GameImporterDatabaseService.calculateMD5(forGame:)`, header-aware), not the raw file MD5. Replacing is blocked while iCloud Sync is on: another device's soft-delete of the old game removes the file at the shared path.
- **Notification names — no magic strings.** Declare `FOUNDATION_EXPORT NSNotificationName const FooBarNotification;` in an ObjC `.h`, define in the matching `.mm`, mirror via `Notification.Name` extension in Swift referencing the same string. Posters reference the const; observers reference `Notification.Name.fooBar`. Single string literal lives in one `.mm` — never at a call site.
- **Email in public-facing files / comments:** use `git@joemattiello.com` (SECURITY.md, README, GitHub issue comments, anything that ships publicly).
- **ObjC categories in SwiftPM modules can be silently elided.** When a category is declared in a separate `.h` file referenced by a modulemap, Swift module synthesis may drop it entirely — no error, just "no member" at call sites. Workaround: declare methods in the main `@interface` block. Known to affect `(LightGun)` categories on PVStellaBridge and PVProSystemGameCore. Other categories (Cheats, Trackball) in the same files work fine — root cause unclear.

### Subagent worktree rules

- Subagents in `isolation: worktree` MUST stay on their own branch — never `git reset` / `rebase` / `push` / touch `develop`. Their commits get cherry-picked onto develop afterward.
- Always include "DO NOT git reset / rebase / push / touch develop" in subagent prompts. Without it, parallel agents have historically collided (one agent ran `git reset HEAD~1` and dropped another agent's commit).
- After an agent reports completion: cherry-pick from the agent's branch onto develop in the MAIN worktree's `Provenance/` directory. Shell can land in the agent's worktree if you're not careful — verify `pwd` and `git branch --show-current` before each cherry-pick.

## Agent Development Guidelines

### Quick Validation Commands
```bash
# Lint changed Swift files
swiftlint lint --path <file>

# Build a standalone SPM module (Tier 0-2 only)
cd PV<Module> && swift build

# Test a standalone SPM module
cd PV<Module> && swift test

# PVUI unit tests (PVUIBaseTests + PVSwiftUITests). Use the committed
# PVUI-UnitTests scheme, not the auto-generated PVUI one: that also builds the
# snapshot suite, whose Prefire-generated code doesn't compile. On Xcode 26.6
# realm-core needs `-xcconfig` with OTHER_CFLAGS/OTHER_CPLUSPLUSFLAGS =
# $(inherited) -Wno-invalid-specialization (CI's Xcode 26.3 doesn't).
cd PVUI && xcodebuild test -scheme PVUI-UnitTests \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation -skipMacroValidation

# PVLibrary tests: the committed PVLibrary-UnitTests scheme, through the
# package workspace (PVLibrary/PVLibrary.xcodeproj shadows Package.swift, and
# the auto-generated scheme has no test action). Same realm-core -xcconfig on
# Xcode 26.6. CI: pvlibrary-tests.yml (develop pushes + PRs via agent-validation).
cd PVLibrary && xcodebuild test -workspace .swiftpm/xcode/package.xcworkspace \
  -scheme PVLibrary-UnitTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -collect-test-diagnostics never CODE_SIGNING_ALLOWED=NO \
  -skipPackagePluginValidation -skipMacroValidation

# PVCoreBridgeRetro (thin wrapper) tests: PVLibRetroTests in Package.swift.
# Open the package in Xcode and select its test scheme, or use its package workspace.
# Ad-hoc signing is required for MoltenVK.
xcodebuild test -workspace PVCoreBridgeRetro/.swiftpm/xcode/package.xcworkspace -scheme PVCoreBridgeRetro \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  -skipPackagePluginValidation -skipMacroValidation

# Xcode simulator build (full app, slow)
xcodebuild build -workspace Provenance.xcworkspace \
  -scheme "Provenance-Lite (AppStore)" \
  -destination "generic/platform=iOS Simulator" \
  CODE_SIGNING_ALLOWED=NO | xcpretty
```

### Module Dependency Tiers
Modules are organized by dependency depth. Agents should scope changes to the lowest tier possible.

| Tier | Modules | Can `swift build` standalone? |
|------|---------|------------------------------|
| 0 | PVObjCUtils, PVFeatureFlags, PVCheevos | Yes |
| 1 | PVLogging, PVPlists, PVHashing | Yes |
| 2 | PVSettings, PVPrimitives | Yes |
| 3 | PVSupport, PVAudio, PVCoreAudio | Needs Xcode |
| 4 | PVCoreBridge, PVEmulatorCore, PVShaders | Needs Xcode (PVShaders: `swift test` works) |
| 5 | PVCoreBridgeRetro, PVCoreLoader, PVLibrary | Needs Xcode |
| 6 | PVUI, App targets | Full workspace build |

### Emulator Core Bridge Pattern
Each core has a `PV<Core>CoreBridge+Controls.mm` file that maps controller input:
```objc
- (void)didMoveGamepad:(GCExtendedGamepad *)gamepad {
    // Map GCController buttons to emulator-specific button constants
    // Use PVCoreBridge protocol methods to forward input
}
```
When modifying bridge files, ensure all controller types are handled (Extended, Micro, Keyboard).

### What NOT to Modify
- **GitHub workflow files** — `.github/workflows/*.yml` may be edited when fixing CI issues or optimizing builds. However, GitHub Actions bot PRs cannot push workflow changes (requires `workflows` permission) — if an agent PR needs to include workflow changes, note this in the PR description so a maintainer can push them manually.
- **Submodule source** — `Cores/<name>/<upstream-dir>/` contents are third-party upstream code (do not casually fork in place)
- **Generated files** — `Version.h`, `Version.swift`, files in `cmake/` build dirs
- **CodeSigning.xcconfig** — contains developer-specific credentials
- **project.pbxproj** — editing is permitted and sometimes required (e.g., adding new app targets). When you add a new target, use deterministic UUID prefixes (e.g. `C0C0CAFE...`) to make additions easy to identify. Use `PBXFileSystemSynchronizedRootGroup` for source directories (Xcode 16+). Prefer minimal diffs — only touch the sections that need changing.

### Minimum Deployment Targets

Provenance ships for **iOS 17+ and tvOS 17+**. The PV* packages also declare **macOS 14+ and visionOS 1+** so keep code compiling for them with platform guards, but no Catalyst/native-mac/visionOS app target ships today (native macOS is planned — see the 2026-08-07 macOS strategy spec). All new code MUST be written against these minimum versions — do **not** add availability guards or fallbacks for APIs available since iOS 17 or earlier.

**Prefer modern Swift/SwiftUI APIs** when the minimum deployment target supports them:

| Prefer (iOS 16+/17+) | Over (older) |
|---|---|
| `ShareLink` | `UIActivityViewController` wrapped in `UIViewControllerRepresentable` |
| `@Observable` macro (iOS 17+) | `@ObservableObject` + `@Published` |
| `NavigationStack` | `NavigationView` |
| `.navigationBarTitleDisplayMode(.inline)` on non-tvOS | conditional guard |
| `UIWindowScene.keyWindow` | `UIApplication.shared.keyWindow` (deprecated iOS 13) |

**`@StateObject` vs `@ObservedObject` rule:**
- `@StateObject` — use only when the view **creates and owns** the object's lifetime (new instances).
- `@ObservedObject` — use for **singletons** (e.g. `Foo.shared`) and objects passed in from outside.
  Using `@StateObject` with a singleton is semantically wrong even though it compiles.

### Pre-PR Validation (MANDATORY)
Agents MUST run these checks before creating a PR. Do NOT skip any step.

1. **Compile check** — Every changed file must compile. For Tier 0-2 modules: `cd PV<Module> && swift build`. For higher tiers or ObjC files: verify syntax is correct (no undefined symbols, no mismatched types, no missing imports).

2. **Lint** — Run `swiftlint lint --path <file>` on every changed Swift file.

3. **Unit tests** — If the module has tests, run them: `cd PV<Module> && swift test`. If adding new logic, add test coverage.

4. **No dead code** — Don't add unused properties, unused imports, or commented-out code blocks. If Copilot flags dead code, that means you should have caught it.

5. **No magic numbers** — Extract constants. Don't hardcode values that are used in multiple places.

6. **Use `SystemIdentifier` enum, not raw strings** — Never compare system identifiers using raw string literals like `"com.provenance.n64"`. Use the `SystemIdentifier` enum from `PVSystems`:

   ```swift
   // ❌ WRONG — fragile, typo-prone, no compile-time safety
   if self.systemIdentifier == "com.provenance.n64" { ... }
   if self.systemIdentifier?.contains("atarist") == true { ... }

   // ✅ CORRECT — type-safe, refactor-safe
   if SystemIdentifier(rawValue: self.systemIdentifier ?? "") == .N64 { ... }

   // ✅ CORRECT — check multiple systems
   let sysID = SystemIdentifier(rawValue: self.systemIdentifier ?? "")
   if sysID == .SNES || sysID == .NES { ... }

   // ✅ CORRECT — switch
   switch SystemIdentifier(rawValue: self.systemIdentifier ?? "") {
   case .AtariST: setupHatari()
   case .DOS, .DOOM: setupDOSBox()
   default: break
   }
   ```

   In **Objective-C** there is no enum, so use the `SystemIdentifier` raw string constants directly via `PVSystem` or define a local `NSString * const` — do NOT embed the `com.provenance.*` string inline more than once:

   ```objc
   // ❌ WRONG
   if ([self.systemIdentifier containsString:@"com.provenance.atarist"]) { ... }

   // ✅ CORRECT — define a constant or use the existing PVSystem identifier
   static NSString * const PVAtariSTSystemIdentifier = @"com.provenance.atarist";
   if ([self.systemIdentifier isEqualToString:PVAtariSTSystemIdentifier]) { ... }
   ```

   The `SystemIdentifier` enum lives in the PVSystems package (github.com/Provenance-Emu/PVSystems, shared with iCube and iFly). `import PVSystems`, and give the target `.product(name: "PVSystems", package: "PVSystems")`. `systemIdentifier` on the core (`PVEmulatorCore`) is a `String?`.

7. **Type safety** — Check that optional unwrapping is correct (no double-optionals from `?.` chains). Check that enum cases exist before referencing them. Check that function signatures match call sites.

8. **Thread safety** — If reading a property from a background queue that's written from main, snapshot it into a local `let` first. Don't use `@Published` properties across threads without synchronization.

9. **Multi-platform compilation** — Provenance ships for **iOS and tvOS**; the PV* packages additionally declare **macOS and visionOS**, so guarded code must keep compiling for them. All new code MUST compile on all declared platforms. Agents must mentally verify every changed file compiles for at least iOS AND tvOS before creating a PR.

   **Platform guard patterns:**
   - `#if os(iOS)` / `#if os(tvOS)` — OS-specific code
   - `#if !os(tvOS)` — iOS/macOS features unavailable on tvOS (e.g., `DragGesture`, `UIImpactFeedbackGenerator`, `UIDevice.current.orientation`)
   - `#if canImport(UIKit)` — UIKit vs AppKit
   - `#if targetEnvironment(simulator)` — simulator-only code
   - `#if targetEnvironment(macCatalyst)` — Mac Catalyst specifics

   **Common tvOS pitfalls** (these WILL fail to compile on tvOS):
   - `DragGesture` — unavailable on tvOS
   - `UIImpactFeedbackGenerator` / haptics — iOS only
   - `UIDevice.current.orientation` — no orientation on tvOS
   - `.onHover` — not available on tvOS
   - `NavigationSplitView` details differ on tvOS

   **Linux support** — Non-UI SPM modules (Tier 0-2: PVHashing, PVPlists, etc.) should compile and test on Linux. Use `#if canImport(Foundation)` not `#if canImport(UIKit)` for cross-platform code. CI runs `swift test` on Debian runners for these modules.

### PR Requirements

Follow **Pull request CI and review ownership** in `AGENTS.md` for every app, fork, and release-tooling PR.
- Target the `develop` branch
- **Push first on an open PR.** When a branch already has a pull request, commit and push each fix as soon as it is written (review-bot fixes included), then run local builds and tests while CI runs. Never hold a push for a local build; if the local build fails, push a follow-up. Say in the PR what is still unverified.
- **Include unit tests for new logic** — this is not optional. If you add a new class, manager, or utility, add tests. Use `swift test` for SPM modules.
- Keep scope focused — one logical change per PR
- Run `swiftlint` on changed files before submitting
- Agent PRs should use the `[Agent]` prefix in title
- **All Pre-PR Validation steps above must pass before creating the PR**

### Branch Naming & Commit Messages
- Branches: `agent/issue-<N>` for agent work, `feature/<description>` for features
- Commits: Use conventional commits (`fix:`, `feat:`, `chore:`, `build:`, `refactor:`, `test:`, `docs:`)
- Keep commit messages concise (< 72 chars for subject line)
