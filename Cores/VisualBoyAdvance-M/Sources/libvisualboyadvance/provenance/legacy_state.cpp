// Provenance glue: see legacy_state.h.

#include "legacy_state.h"

#include <cstdio>
#include <cstring>
#include <unistd.h>
#include <zlib.h>

#include "core/base/system.h"
#include "core/gba/gba.h"
#include "core/gba/gbaCheats.h"

namespace pvvba {
namespace {

// Cheat slots in a 1.8-era state (`CheatsData cheatsList[100]`).
constexpr size_t kLegacyCheatSlots = 100;
// Bytes the cheat block grew by between the 1.8 and 2.x layouts.
constexpr size_t kLegacyCheatGrowth = (MAX_CHEATS - kLegacyCheatSlots) * sizeof(CheatsData);
// Bytes of the 2.x cheat block: cheatsNumber, then cheatsList.
constexpr size_t kCheatBlockSize = sizeof(int) + MAX_CHEATS * sizeof(CheatsData);
// Upper bound on what follows the cheat block (RTC, plus the GBA Matrix
// mapper for >32 MB carts); bounds the layout probe.
constexpr size_t kTailSearchWindow = 1024;
// Marker written as `cheatsNumber` while probing the current layout.
constexpr int kCheatsNumberProbe = 0x5EC7A1E5;

// Bytes each older 2.x state version lacks next to the current one. Upstream
// reads every version from 1 up, but the layout probe only measures the
// current one, so a state from an older 2.x build is recognised by its version
// and this offset. v11 added the DMA latch block (4 ints + 4 words), v12 the
// DMA3 video-capture flag. A new upstream version must be added here: until it
// is, the build stops at this assert rather than refusing existing saves.
static_assert(SAVE_GAME_VERSION == SAVE_GAME_VERSION_12,
              "add the new SAVE_GAME_VERSION's layout to kOlderVersionShortfall");
constexpr struct {
    int version;
    size_t shortfall;
} kOlderVersionShortfall[] = {
    {SAVE_GAME_VERSION_10, 9 * sizeof(int32_t)},
    {SAVE_GAME_VERSION_11, sizeof(int32_t)},
};

// Largest state the layout probe accepts. A GBA state is well under 1 MB.
constexpr size_t kMaxStateLength = 16 * 1024 * 1024;

enum class GunzipResult { Ok, ReadFailed, TooLarge };

// Decompresses `path` into `out`, stopping with TooLarge once the output would
// pass `limit` so a crafted file can't exhaust memory.
GunzipResult GunzipFile(const std::string& path, std::vector<uint8_t>& out, size_t limit) {
    gzFile in = gzopen(path.c_str(), "rb");
    if (!in) {
        return GunzipResult::ReadFailed;
    }
    out.clear();
    uint8_t chunk[64 * 1024];
    int n;
    while ((n = gzread(in, chunk, sizeof(chunk))) > 0) {
        if ((size_t)n > limit - out.size()) {
            gzclose(in);
            return GunzipResult::TooLarge;
        }
        out.insert(out.end(), chunk, chunk + n);
    }
    gzclose(in);
    return n == 0 ? GunzipResult::Ok : GunzipResult::ReadFailed;
}

bool GzipFile(const std::string& path, const std::vector<uint8_t>& data) {
    gzFile out = gzopen(path.c_str(), "wb");
    if (!out) {
        return false;
    }
    const int written = gzwrite(out, data.data(), (unsigned)data.size());
    const int closed = gzclose(out);
    return written == (int)data.size() && closed == Z_OK;
}

std::string TempPath(const std::string& directory, const char* tag) {
    static unsigned counter = 0;
    char name[96];
    snprintf(name, sizeof(name), "/pvvba-%s-%d-%u.sgm", tag, (int)getpid(), counter++);
    return directory + name;
}

// Measures the running game's current state layout: its uncompressed length
// and how many bytes follow the cheat block. Writes a throwaway state with a
// marker in `cheatsNumber` and finds the marker near the end.
bool ProbeLayout(const std::string& scratchDirectory, size_t& length, size_t& tailLength) {
    const std::string probePath = TempPath(scratchDirectory, "probe");
    const int savedCheatsNumber = cheatsNumber;
    cheatsNumber = kCheatsNumberProbe;
    const bool wrote = CPUWriteState(probePath.c_str());
    cheatsNumber = savedCheatsNumber;

    std::vector<uint8_t> probe;
    const bool read = wrote && GunzipFile(probePath, probe, kMaxStateLength) == GunzipResult::Ok;
    unlink(probePath.c_str());
    if (!read) {
        return false;
    }

    for (size_t tail = 0; tail <= kTailSearchWindow && tail + kCheatBlockSize <= probe.size(); tail++) {
        int marker = 0;
        memcpy(&marker, probe.data() + probe.size() - tail - kCheatBlockSize, sizeof(marker));
        if (marker == kCheatsNumberProbe) {
            length = probe.size();
            tailLength = tail;
            return true;
        }
    }
    return false;
}

}  // namespace

bool UpgradeLegacyState(std::vector<uint8_t>& data, size_t currentLength, size_t tailLength) {
    if (data.size() + kLegacyCheatGrowth != currentLength || data.size() < tailLength) {
        return false;
    }
    data.insert(data.end() - (std::ptrdiff_t)tailLength, kLegacyCheatGrowth, (uint8_t)0);
    return true;
}

StateLoadResult LoadState(const std::string& path, const std::string& scratchDirectory) {
    std::vector<uint8_t> state;
    size_t currentLength = 0;
    size_t tailLength = 0;
    // Don't write a probe state for a save that can't be read.
    if (FILE* save = fopen(path.c_str(), "rb")) {
        fclose(save);
    } else {
        return StateLoadResult::ReadFailed;
    }
    // Probe first so the save is never decompressed past the current layout's length.
    if (!ProbeLayout(scratchDirectory, currentLength, tailLength)) {
        return StateLoadResult::ReadFailed;
    }
    switch (GunzipFile(path, state, currentLength)) {
    case GunzipResult::Ok:
        break;
    case GunzipResult::TooLarge:
        log("Save state is larger than the %zu bytes the current layout uses\n", currentLength);
        return StateLoadResult::Incompatible;
    case GunzipResult::ReadFailed:
        return StateLoadResult::ReadFailed;
    }

    int32_t version = 0;
    if (state.size() >= sizeof(version)) {
        memcpy(&version, state.data(), sizeof(version));
    }
    // The length this state's version would have for the running game.
    size_t expectedLength = currentLength;
    if (version != SAVE_GAME_VERSION) {
        expectedLength = 0;
        for (const auto& older : kOlderVersionShortfall) {
            if (older.version == version) {
                expectedLength = currentLength - older.shortfall;
            }
        }
        if (expectedLength == 0) {
            log("Save state has version %d; this core reads %d to %d\n",
                (int)version, (int)SAVE_GAME_VERSION_10, (int)SAVE_GAME_VERSION);
            return StateLoadResult::Incompatible;
        }
    }

    if (state.size() == expectedLength) {
        return CPUReadState(path.c_str()) ? StateLoadResult::Loaded : StateLoadResult::CoreRejected;
    }

    // 1.8 states are version 10 with the smaller cheat block.
    if (version != SAVE_GAME_VERSION_10 || !UpgradeLegacyState(state, expectedLength, tailLength)) {
        if (version == SAVE_GAME_VERSION_10) {
            log("Save state (version %d) is %zu bytes uncompressed; expected %zu (2.x) or %zu (1.8)\n",
                (int)version, state.size(), expectedLength, expectedLength - kLegacyCheatGrowth);
        } else {
            log("Save state (version %d) is %zu bytes uncompressed; expected %zu\n",
                (int)version, state.size(), expectedLength);
        }
        return StateLoadResult::Incompatible;
    }

    const std::string upgradedPath = TempPath(scratchDirectory, "upgraded");
    const bool loaded = GzipFile(upgradedPath, state) && CPUReadState(upgradedPath.c_str());
    unlink(upgradedPath.c_str());
    return loaded ? StateLoadResult::LoadedLegacy : StateLoadResult::CoreRejected;
}

}  // namespace pvvba
