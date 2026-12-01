# EmuSkins

EmuSkins is Provenance's iOS tester for controller skins. Open `EmuSkins.xcodeproj` and select the shared **EmuSkins** scheme to run the app or its tests. A regular Test action runs the unit and launch tests. The fixture-dependent catalog and preview test runs through the script below.

## Simulator smoke test

From a fresh checkout, initialize the dependencies used by the existing target.

```sh
git submodule update --init Dependencies/HexColors Dependencies/SWCompression Dependencies/ZipArchive PVRcheevos/rcheevos
```

Use a dedicated, booted iPhone simulator. List devices with `xcrun simctl list devices booted`, then run this from the repository root with its UDID.

```sh
EmuSkinsApp/smoke-test.sh YOUR_SIMULATOR_UDID
```

The script builds the existing EmuSkins target, installs a temporary copy with its own bundle identifier, and stages the checked-in GBC Sunrise skin and a one-entry catalog cache in that copy’s fresh container. XCTest opens the real catalog, opens the fixture’s catalog details, returns to the installed skins, and opens the real controller preview. The script removes its temporary installation on exit. Existing EmuSkins installations and their skins are preserved.

The build is incremental. Set `EMUSKINS_DERIVED_DATA` to reuse an existing EmuSkins build directory. The first build resolves Provenance's existing package graph.
