# Mac Catalyst TestFlight

The Catalyst lane uses the shipping `Provenance (AppStore)` scheme and the iOS bundle identifier on Apple silicon. Dispatch **TestFlight** with platform `catalyst`. Choose **Compile and audit a Catalyst archive without signing or uploading** for a build that needs no signing credentials.

The first Catalyst builds use compatible native cores and Metal. The iOS and tvOS core downloads, OpenGL Mupen64Plus renderer, and the existing Dolphin, Azahar, emuThree, PPSSPP, Bliss, CrabEmu, and FreeDO artifacts require separate Catalyst work before they can be included.

## Signing and internal testing

Add the macOS platform to the existing Provenance App Store Connect record. If the signing runner needs a **Mac Installer Distribution** identity, supply its PKCS#12 and password as `MAC_INSTALLER_CERT_P12` (base64) and `MAC_INSTALLER_P12_PASS`. The workflow also uses the existing Apple Development, Apple Distribution, and App Store Connect secrets.

For a signed run, the workflow checks the exported package signature, sandbox, app group, JIT entitlements, four app extensions, and the native macOS Spotlight importer before upload. It assigns the processed `MAC_OS` build to internal groups. A standard App Store Connect export lets the same build number move to external groups after testing.

1. Install the internal **macOS** build from TestFlight. Run `python3 Scripts/release/verify-catalyst-distribution.py "/Applications/Provenance.app" --build <number>` on the installed app to check the TestFlight signature and extensions.
2. Quit Provenance and launch it with `open -a "/Applications/Provenance.app" --args -PVVerifyCatalystJIT`. In Console, look for `JIT: Catalyst executable-memory test passed`. This runs generated code through separate writable and executable mappings in the app process.
3. Open a supported game and confirm video, audio and input. Verify a widget can read the shared library, a game appears in Spotlight and opens from the result, and Finder shows a ROM thumbnail and Quick Look preview. Check raw ROM indexing separately with `mdimport -t -d2 <ROM>`. Confirm Spotlight names `Provenance.mdimporter` and returns the ROM title and Provenance keywords.
4. Confirm iCloud and the shared container still load normally. Record the installed build number and the results of each check.

## Public TestFlight

Dispatch **TestFlight** with platform `catalyst` and set **Catalyst build number to promote after internal testing** to the verified build number. Leave the build-only and internal-only options off. The workflow assigns that existing macOS build to external groups with public links and submits it for Beta App Review. After review, verify the build appears in the public group and installs as macOS through its TestFlight link.
