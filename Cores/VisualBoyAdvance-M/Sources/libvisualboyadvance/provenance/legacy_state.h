// Provenance: loading save states written by the VBA-M 1.8-era core that
// Provenance shipped before moving to the 2.x submodule.
//
// The 2.x core writes gzip "SGM" states with SAVE_GAME_VERSION 12 and reads
// 2.x versions 10 and 11, which lack the DMA fields stored just before
// internal RAM. The 1.8 core also wrote version 10, but its cheat list had
// 100 entries instead of MAX_CHEATS; everything before the cheat block and the
// RTC block after it are byte-identical. 2.x's reader trusts the version
// number, so an unconverted 1.8 state would load with the RTC state swallowed
// into the cheat list. LoadState() works out the length each accepted version
// has for the running game, upgrades a 1.8 state first, and refuses anything
// else.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace pvvba {

enum class StateLoadResult {
    Loaded,          // 2.x state, loaded as is
    LoadedLegacy,    // 1.8 state, upgraded and loaded
    ReadFailed,      // file unreadable, or the layout probe failed
    Incompatible,    // neither layout; nothing was loaded
    CoreRejected,    // CPUReadState refused it (wrong game, BIOS mismatch...)
};

// Upgrades an uncompressed 1.8 state to a 2.x version 10 state by
// zero-filling the new cheat slots, which sit just before the last
// `tailLength` bytes; the version stays 10. `currentLength` is the length of
// the 2.x version 10 state for the running game, not of a fresh version 12
// one. Returns false, leaving `data` untouched, unless it is exactly the
// legacy counterpart of a `currentLength`-byte state.
bool UpgradeLegacyState(std::vector<uint8_t>& data, size_t currentLength, size_t tailLength);

// Loads a GBA state for the running game. `scratchDirectory` receives
// short-lived temp files. After LoadedLegacy the caller must restore
// coreOptions.saveType: 1.8 stored its own numbering in that field.
StateLoadResult LoadState(const std::string& path, const std::string& scratchDirectory);

}  // namespace pvvba
