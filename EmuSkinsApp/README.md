# EmuSkins

EmuSkins is Provenance's iOS tester for controller skins. Open `EmuSkins.xcodeproj` and select the shared **EmuSkins** scheme to run the app or its test targets.

## Simulator smoke test

From a fresh checkout, initialize the dependencies used by the existing target.

```sh
git submodule update --init Dependencies/HexColors Dependencies/SWCompression Dependencies/ZipArchive PVRcheevos/rcheevos
```

Use a dedicated, booted iPhone simulator. List devices with `xcrun simctl list devices booted`, then run this from the repository root with its UDID.

```sh
EmuSkinsApp/smoke-test.sh YOUR_SIMULATOR_UDID
```

The script builds the existing EmuSkins target, installs it, stages the checked-in GBC Sunrise skin and replaces the app's catalog cache with a one-entry fixture. XCTest opens the real catalog, opens the fixture’s catalog details, returns to the installed skins, and opens the real controller preview. A fresh cache keeps the smoke independent of the live catalog.

The build is incremental. Set `EMUSKINS_DERIVED_DATA` to reuse an existing EmuSkins build directory. The first build resolves Provenance's existing package graph.
