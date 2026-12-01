# Native PPSSPP release history

The shipping SwiftPM product is `PVPPSSPP-Dynamic`. Its engine lives at
`libretro_ppsspp`, a gitlink to Provenance-Emu/ppsspp, branch
`Provenance/develop`. Thin uses a separate libretro binary.

| Engine | Upstream | Fork patches |
| --- | --- | --- |
| Previous shipping pin 4c10f663ef | hrydgard/ppsspp 7519af8481, after v1.15.4 | 2847ecfd19 loads the shared MoltenVK framework. 4c10f663ef fixes stdint linkage with Clang modules. |
| v1.16.6 | ba0ce34493 | Both patches carried. The stdint adjustment follows the new common Vulkan video header. ccb02b34ea adapts upstream achievement code to the frontend's rcheevos ABI and scopes the file callbacks to its client. 9125f2e1db leaves the active achievement session with the embedding frontend at boot. 3b77e44fc7 fixes nested Vulkan module imports, request ownership, and reviewed upstream engine regressions. 369e33d46b retains the standalone MoltenVK dylib fallback, enforces frontend achievement ownership on reinitialization, and fixes the ARM64 debugger and low-space compilation paths. |
| v1.20.4 | fa50bb1976 | Preserves the shared MoltenVK loader, Apple module headers and frontend achievement ownership. Updates request and cache lifetimes for the new APIs. The upstream ISO hash implementation reads verified sectors. NativeFrame drives asynchronous game boot and the frontend continues to own Core Audio. |

The older fork branches `Provenance/spm-2024` and `provenance/testflight-externs`
each carry an earlier variant of one shipping change. The historical version strings
in the frontend reported v1.13.2 even after the engine had moved past v1.15.4.

## Porting another tag

1. Merge a reviewed upstream stable tag into a topic branch based on the fork's
   `Provenance/develop`. Check the delta against the tag and open the fork PR.
2. Pin the tested fork commit here. Compare CMake source membership, nested
   library pins, and bridge-facing headers. Keep the local glslang overrides,
   Apple memory arena, x86 thunk guard, codec headers, and platform-specific
   FFmpeg archives. Upstream now namespaces PPSSPP's incremental MD5 functions.
3. Refresh the bundled upstream assets, preserving the app icons and shader
   overrides. Update the version reported in Core.plist and git-version.cpp.
4. Build the engine and exercise the frontend before releasing binaries. Set
   the next engine tag version in `versionname.txt`. Once the tag publishes, pin
   the public archive version and its verified SHA-256 in `Package.swift`.
