# Mac Catalyst TestFlight

The Catalyst lane uses the shipping `Provenance (AppStore)` scheme and the iOS bundle identifier on Apple silicon. Dispatch **TestFlight** with platform `catalyst`. Choose **Compile and audit a Catalyst archive without signing or uploading** for a build that needs no signing credentials.

The shipping target includes native Catalyst cores and a thin libretro frontend. `CoresRetro/RetroArch/scripts/catalyst-cores.py` reads the shared core catalog, fetches arm64 macOS nightlies from the libretro buildbot, logs their SHA-256 digests, and packages versioned frameworks and MoltenVK. The Mac catalog includes stock Flycast, Dolphin, Azahar, PPSSPP, ParaLLEl-N64, Mupen64Plus-Next and Beetle PSX. The iOS JIT-less Flycast fork stays in the mobile lane. Virtual Jaguar and EP128Emu use checksum-pinned Core-VirtualJaguar and Core-ep128emu releases. The packager links each Mac archive into a libretro dylib. The legacy EP128Emu bridge requires GL APIs unavailable on Catalyst. The remaining nightly artifacts can change between clean builds.

## Developer build and CI

From a checkout with the core submodules initialized, generate the Mac-only development workspace with the pinned Tuist version.

```sh
TUIST_DEV_CATALYST=1 Scripts/dev/check_dev_manifest.sh
TUIST_DEV_CATALYST=1 tuist generate --no-open
xcodebuild build -workspace Provenance-Dev.xcworkspace -scheme Provenance-Dev-Catalyst \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
  -skipPackagePluginValidation -skipMacroValidation
```

The Dev workspace workflow builds this scheme alongside the simulator matrix. Run Tuist again without the environment variable to restore the mobile schemes. The Mac scheme uses the shipping libretro packaging script and skips the mobile dylib download. Both the unsigned archive and signed export must contain every framework in `Scripts/release/catalyst-cores.txt`. Review that list separately from the generated catalog when changing core coverage.

Manual TestFlight selection **all** includes the internal Mac build. Scheduled and tag uploads retain the mobile matrix. The release script respects the prebuilt engine selection and falls back to source for mismatched submodule pins.

## Gameplay checks

Test a game on each target core. Use the in-game Core Options to check the CPU backend. With JIT available, expect Dolphin JITARM64, Azahar CPU JIT, PPSSPP JIT, ParaLLEl-N64 dynamic recompiler and Beetle PSX dynarec. Repeat with JIT unavailable for the interpreter paths. Play!, ParaLLEl PS2, stock Flycast and ParaLLEl DC require JIT in the Mac catalog. Play! uses a desktop GL framebuffer and sends BGRA frames to Metal. ParaLLEl PS2 uses Vulkan and looks for the user's PS2 BIOS under `pcsx2/bios` in the libretro system directory. Citra uses the shared MoltenVK framework and has a CPU JIT toggle. The Mac Mupen64Plus-Next build exposes only interpreters.

Resize during gameplay, switch full screen with Control-Command-F and check that the game, bezel and pointer remain aligned. Use Command-P to pause and resume, Command-S to save, Command-L to load, Shift-Command-M to open the game menu, and Shift-Command-W to request exit. Check the arrow keys, Return and Escape in the menu. Cancel exit once before confirming it.

## Signing and internal testing

Add the macOS platform to the existing Provenance App Store Connect record. If the signing runner needs a **Mac Installer Distribution** identity, supply its PKCS#12 and password as `MAC_INSTALLER_CERT_P12` (base64) and `MAC_INSTALLER_P12_PASS`. The workflow also uses the existing Apple Development, Apple Distribution, and App Store Connect secrets.

For a signed run, the workflow checks the exported package signature, sandbox, app group, JIT entitlements, four app extensions, and the native macOS Spotlight importer before upload. It assigns the processed `MAC_OS` build to internal groups. A standard App Store Connect export lets the same build number move to external groups after testing.

1. Install the internal **macOS** build from TestFlight. Run `python3 Scripts/release/verify-catalyst-distribution.py "/Applications/Provenance.app" --build <number>` on the installed app to check the TestFlight signature and extensions.
2. Quit Provenance and launch it with `open -a "/Applications/Provenance.app" --args -PVVerifyCatalystJIT`. In Console, look for `JIT: Catalyst executable-memory test passed`. This runs generated code through separate writable and executable mappings in the app process.
3. Open a supported game and confirm video, audio and input. Verify a widget can read the shared library, a game appears in Spotlight and opens from the result, and Finder shows a ROM thumbnail and Quick Look preview. Check raw ROM indexing separately with `mdimport -t -d2 <ROM>`. Confirm Spotlight names `Provenance.mdimporter` and returns the ROM title and Provenance keywords.
4. Confirm iCloud and the shared container still load normally. Record the installed build number and the results of each check.

## Public TestFlight

Dispatch **TestFlight** with platform `catalyst` and set **Catalyst build number to promote after internal testing** to the verified build number. Leave the build-only and internal-only options off. The workflow assigns that existing macOS build to external groups with public links and submits it for Beta App Review. After review, verify the build appears in the public group and installs as macOS through its TestFlight link.
