# Native PPSSPP core

Shipping and Tuist consume the `PVPPSSPP-Dynamic` SwiftPM product. The Swift module
remains `PVPPSSPP`, matching the `PVPPSSPP.PVPPSSPPCore` principal class in Core.plist.
The Thin app's libretro PPSSPP core is a separate implementation.

SwiftPM builds the native engine and its source dependencies, the local glslang
replacements, the Objective-C++ bridge and the Swift wrapper. `Package.swift`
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

Rebuild the simulator slices and repack the device archives with
`Scripts/cores/build_ppsspp_ffmpeg.sh` (Xcode required, `JOBS=4` by default).
It uses the FFmpeg submodule's matching libavcodec 57 source and feature options,
builds out of tree under `build/ppsspp-ffmpeg`, and leaves upstream source untouched.
The original device archives under `cmake/ffmpeg` remain packaging inputs.
No device archive is relabeled as a simulator library. `PV_PPSSPP_FFMPEG_BUILD`
can select another build directory. The sources and LGPL license are available
under `libretro_ppsspp/ffmpeg`; no codecs with additional licensing options are enabled.

Validate the slice metadata and legacy API linkage with
`python3 -m unittest Scripts.cores.tests.test_ppsspp_ffmpeg`.

## Engine binary releases

Development builds use source by default. TestFlight archives use SwiftPM to download the pinned engine release and verify its SHA-256 checksum. To build the static native engine for arm64 iOS,
tvOS and both simulators, run `Scripts/cores/build_ppsspp_engine.sh`. It writes
`build/ppsspp-engine/PPSSPPEngine.xcframework.zip` and prints its SwiftPM checksum.
The release workflow attaches that archive and a SHA-256 file to a
`ppsspp-engine-*` tag on the frontend repository. The tag pins the package's
source membership and local patches as well as the fork revision.

For the v1.16.6 integration, install the matching `ppsspp-engine-1.16.6-pv2`
archive by verifying the release checksum and extracting the bundle under
`SwiftPM/Artifacts/1.16.6-pv2/` in this package. Set `PV_PPSSPP_USE_BINARY=1` in the process resolving the package to select the pinned release. Use `PV_PPSSPP_USE_BINARY=release` to resolve the published binary as TestFlight does. Unset it for normal source development. SwiftPM then links the
prebuilt engine. The bridge, wrapper, resources, shared rcheevos client,
FFmpeg and MoltenVK retain their normal package ownership. The bridge needs
the matching engine headers in either mode.

See [PATCHES.md](PATCHES.md) for the fork history and the release-port procedure.
