# Native PPSSPP core

Shipping and Tuist consume the `PVPPSSPP-Dynamic` SwiftPM product. The Swift module
remains `PVPPSSPP`, matching the `PVPPSSPP.PVPPSSPPCore` principal class in Core.plist.
The Thin app's libretro PPSSPP core is a separate implementation.

SwiftPM links the published native engine and compiles the Objective-C++ bridge and Swift wrapper.
In source mode it also compiles the engine, its dependencies and the local glslang replacements. `Package.swift`
records explicit source membership and per-library definitions. The tracked
configuration headers under `cmake/` are source inputs; no generated Xcode project
or CMake cache is consulted during the build. Keep source membership and these
configuration inputs aligned when updating the upstream submodule. The translation unit under
`SwiftPM/Native` guards the x86 thunk on ARM. Upstream prefixes its MD5 functions.

Core.plist belongs to the Swift resource bundle. `cmake/assets` belongs to the
bridge resource bundle and preserves its font, flash0 and shader directories.
The renderer continues to use the app's shared MoltenVK framework, with its
existing dylib fallback.

Build the shipping workspace normally, or run `make dev-ppsspp` for the focused
iOS device app. To include that target during Tuist generation, set
`TUIST_DEV_PPSSPP=1`. FFmpeg is provided by the checked-in
`SwiftPM/FFmpeg/PPSSPPFFmpeg.xcframework`, with distinct arm64 iOS, tvOS,
iOS Simulator and tvOS Simulator slices. Intel simulators are unsupported.
Private header search priority keeps the app's newer FFmpeg frameworks from
changing PPSSPP's legacy codec API/ABI.

Rebuild all four slices with
`Scripts/cores/build_ppsspp_ffmpeg.sh` (Xcode required, `JOBS=4` by default).
It uses the FFmpeg submodule's matching libavcodec 57 source and feature options,
builds out of tree under `build/ppsspp-ffmpeg`, and leaves upstream source untouched.
`PV_PPSSPP_FFMPEG_BUILD`
can select another build directory. The sources and LGPL license are available
under `libretro_ppsspp/ffmpeg`; no codecs with additional licensing options are enabled.

Validate the slice metadata and legacy API linkage with
`python3 -m unittest Scripts.cores.tests.test_ppsspp_ffmpeg`.

## Engine binary releases

By default the package links the prebuilt `libppsspp` engine from the pinned
[Core-PPSSPP](https://github.com/Provenance-Emu/Core-PPSSPP) release, which SwiftPM downloads and
checks against its SHA-256 checksum. When the `ppsspp` submodule is checked out at a different
commit than that release was built from, or `PV_SOURCE_CORES` names PPSSPP, it compiles from source.
`PV_PPSSPP_USE_BINARY` overrides this: `release` selects the older published `PPSSPPEngine`
archive, `1` a local copy of it, and `0` the engine source.

Set `PV_PPSSPP_USE_BINARY=0` in the process resolving the package to develop against local engine source. To build the static native engine for arm64 iOS,
tvOS and both simulators, run `Scripts/cores/build_ppsspp_engine.sh`. It writes
`build/ppsspp-engine/PPSSPPEngine.xcframework.zip` and prints its SwiftPM checksum.
The release workflow attaches that archive and a SHA-256 file to a
`ppsspp-engine-*` tag on the frontend repository. The tag pins the package's
source membership and local patches as well as the fork revision.

For the v1.20.4 integration, install the matching `ppsspp-engine-1.20.4-pv1`
archive by verifying the release checksum and extracting the bundle under
`SwiftPM/Artifacts/1.20.4-pv1/` in this package. Set `PV_PPSSPP_USE_BINARY=1` in the process resolving the package to select that local copy.
Use `PV_PPSSPP_USE_BINARY=release` to select the published `PPSSPPEngine` archive. The bridge, wrapper, resources, shared rcheevos client,
FFmpeg and MoltenVK retain their normal package ownership. The bridge needs
the matching engine headers in either mode.

See [PATCHES.md](PATCHES.md) for the fork history and the release-port procedure.
