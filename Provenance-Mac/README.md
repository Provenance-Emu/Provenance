# Provenance for macOS

This native macOS 14 target runs Game Boy and Game Boy Color cartridges through the pinned Gambatte wrapper. It uses AppKit, Metal, Core Image and the SDK audio engine. It runs independently of the UIKit app. The game library, Cloud Sync, save-state UI and additional cores are outside this target.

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

## Play

Open a local `.gb` or `.gbc` file with Command-O. A connected extended game controller takes priority over keyboard input.

| Action | Key |
|---|---|
| Move | Arrow keys |
| A and B | X and Z |
| Start and Select | Return and Tab |
| Pause or resume | Command-P |
| Quit | Command-Q |

Switching away from the game window pauses playback. Returning resumes play unless you paused manually with Command-P.

Battery saves go to `~/Library/Application Support/Provenance-Mac/Battery Saves/`. Gambatte names them from the ROM filename. Keep filenames distinct for games with separate saves.
