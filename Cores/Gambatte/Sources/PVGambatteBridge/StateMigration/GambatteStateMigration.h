//
//  GambatteStateMigration.h
//  PVGambatteBridge
//
//  Converts save states written by the old native Gambatte engine (the 2014-era
//  sinamas libgambatte Provenance vendored until it moved to gambatte-core) into
//  the format gambatte-core reads.
//
//  Plain C++ with no engine or Objective-C dependency, so it can be compiled and
//  tested on its own.
//

#ifndef PV_GAMBATTE_STATE_MIGRATION_H
#define PV_GAMBATTE_STATE_MIGRATION_H

#include <cstddef>
#include <string>
#include <vector>

namespace pvgb {

/// Save-state format versions.
enum StateFormatVersion {
    /// Not a Gambatte save state.
    stateFormatUnknown = 0,
    /// The old native engine: header `00 01`, then the thumbnail and the records.
    stateFormatLegacy = 1,
    /// gambatte-core: header `FF 02 <mode>`, then the thumbnail and the records.
    stateFormatCore = 2,
};

/// The format version `data` is in: 1 for the old engine, the version byte for
/// gambatte-core states (2 today), or 0 when it isn't a Gambatte state.
int stateFormatVersion(unsigned char const *data, std::size_t size);

struct MigrationResult {
    bool ok;
    /// The converted state, when `ok`.
    std::vector<unsigned char> data;
    /// Why it failed, in words a player can act on, when not `ok`.
    std::string error;
};

/// Converts a version 1 state into version 2.
///
/// - `legacy`: the old state.
/// - `templ`: a version 2 state the running core has just saved for the same game.
///   gambatte-core keeps records the old engine never had (prefetched opcode,
///   Super Game Boy, palette lookup, infrared, HuC3, camera...). They are taken from
///   this state, so they hold values the running core produced for this game rather
///   than zeros. Its mode byte (Game Boy Color on or off) must match the mode the
///   old state was made in.
/// - `now`: Unix time. The old engine kept the cartridge clock as a Unix base time;
///   gambatte-core keeps running counters, so the clock is read at `now`.
MigrationResult convertLegacyState(unsigned char const *legacy, std::size_t legacySize,
                                   unsigned char const *templ, std::size_t templSize,
                                   long long now);

} // namespace pvgb

#endif
