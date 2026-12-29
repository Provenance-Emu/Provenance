# Provenance for macOS

This native macOS 14 target runs Game Boy and Game Boy Color cartridges through the pinned Gambatte wrapper. It uses AppKit, Metal, Core Image and the SDK audio engine. It runs independently of the UIKit app. The Mac library reads local ROM files directly. The shipping Realm database, Cloud Sync and additional cores remain outside this target.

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

Choose **Game → Game Library** and select a ROM folder. A Provenance ROMs directory with system subfolders also works. The browser remembers the folder and searches local Game Boy and Game Boy Color files in place. Use Refresh after adding files. Hidden files, packages and symbolic links are skipped. The browser does not copy games or change library metadata.

The library browser and quick states are enabled only in this opt-in developer app. Select **Load quick save when available** to resume a saved game from the library. Play starts a new session when no slot exists.

Quick Save replaces one slot per cartridge in `~/Library/Application Support/Provenance-Mac/Save States/Gambatte/`. Load Quick Save restores it manually. Slots use the ROM contents so identical copies share a state, even after renaming. Battery saves remain separate.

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
