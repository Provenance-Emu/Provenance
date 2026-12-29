# Provenance for macOS

This native macOS 14 target runs Game Boy and Game Boy Color cartridges through the pinned Gambatte wrapper. It uses AppKit, Metal, Core Image and the SDK audio engine. It runs independently of the UIKit app. The Mac library reads a shared Provenance Realm or browses local ROMs directly. Cloud Sync and additional cores remain outside this target.

## Development scope

Generating this standalone Xcode project is the opt-in step. The shipping app and its release workflows do not include this target. Open ROM, pause and controller input are local controls for exercising the host. Before exposing them through a shipping app, gate the entry point with PVFeatureFlags.

Finder registration is enabled only in this opt-in development target. Launch Services reads the document types from the app bundle, so a runtime flag cannot hide the Open With entry. A shipping integration must control the document declarations at build time and gate document handling with PVFeatureFlags.

This host uses the existing Gambatte wrapper to supply software frames and audio for AppKit testing. It leaves the deprecated core, shipping picker and default core selection unchanged. Review the libretro path before integrating with the shipping library.

## Build

From the repository root with Xcode and XcodeGen installed, initialize the wrapper and generate the project.

```sh
git submodule update --init Cores/Gambatte
cd Provenance-Mac
xcodegen generate
open Provenance-Mac.xcodeproj
```

Select **Provenance-Mac** and **My Mac**. Run with Command-R, or run the host test with Command-U. The test creates its own small cartridge, opens a Metal window and uses the default audio output. It needs an interactive Mac session.

The SDK revision in `project.yml` must match the shipping workspace and Gambatte. Regenerate the project whenever the spec or source list changes.

## Game library and save states

Choose **Game → Game Library** (Command-B). The Library menu offers two sources.

- **Open Provenance Realm…** reads a snapshot of a local, unencrypted Provenance `default.realm`. It lists Game Boy and Game Boy Color titles with favorites first. Hidden patch variants are omitted. Refresh takes another atomic APFS clone on the same volume as the temporary directory. For other volumes, close Provenance and copy the database to the startup disk first. No migration or write is performed on the shared database.
- **Browse ROM Folder…** scans a folder and its subfolders for local cartridges. Hidden files, packages and symbolic links are skipped.

For a shared library, keep the database next to `Documents/ROMs` and `Documents/PVCache`, or next to `ROMs` and `PVCache`. The artwork reader also checks `Caches/PVCache` and `Library/Caches/PVCache` under the database directory. If the files are elsewhere, use **Library → Locate ROMs Folder…** and select the directory containing the system folders. Missing games stay visible. The host remembers the selected paths and never copies ROMs.

Cover art comes from the local Provenance cache, preferring custom art to original art. A PNG, JPG, JPEG or WebP with the ROM's base filename beside the cartridge also works. The app does not fetch remote artwork.

### Save states

Use **Game → Save State** and **Game → Load State** for five numbered slots with timestamps. Saving replaces the chosen slot. Empty load slots are disabled. Command-S and Command-L keep using the original, separate quick slot. The library's **On Play** picker can resume from any slot. A missing slot starts the game normally.

These controls belong to the opt-in developer app. Snapshots stay local in `~/Library/Application Support/Provenance-Mac/Save States/Gambatte/`. Identical ROM contents share slots across filenames. Battery saves and the shipping library's save-state records remain separate.

## Play

In Finder, use **Open With → Provenance-Mac** on a local `.gb` or `.gbc` file, or press Command-O in the app. Opening another cartridge replaces the current session. For a multiple-file selection, the host opens the first readable cartridge. A connected extended game controller takes priority over keyboard input.

| Action | Key |
|---|---|
| Move | Arrow keys |
| A and B | X and Z |
| Start and Select | Return and Tab |
| Game library | Command-B |
| Quick save | Command-S |
| Load quick save | Command-L |
| Pause or resume | Command-P |
| Quit | Command-Q |

Switching away from the game window pauses playback. Returning resumes play unless you paused manually with Command-P.

Battery saves go to `~/Library/Application Support/Provenance-Mac/Battery Saves/`. Gambatte names them from the ROM filename. Keep filenames distinct for games with separate saves.
