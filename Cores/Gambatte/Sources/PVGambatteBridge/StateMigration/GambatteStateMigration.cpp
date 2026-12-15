//
//  GambatteStateMigration.cpp
//  PVGambatteBridge
//
//  Both engines write a state as a header, a thumbnail (24-bit big-endian size, then
//  pixels) and a list of records: a NUL-terminated label, a 24-bit big-endian payload
//  size, then the payload. Numbers are big-endian, 1, 2 or 4 bytes; blocks of memory
//  are raw bytes. gambatte-core kept the old engine's labels, so most records copy
//  across unchanged. The differences handled here:
//
//  - Header: `00 01` becomes `FF 02 <mode>`. gambatte-core refuses a state whose mode
//    byte (bit 0 Game Boy Color, bit 3 Super Game Boy) isn't the running game's, and
//    the old engine's work RAM size records which mode it ran in (32 KiB in colour
//    mode, 8 KiB otherwise).
//  - The cartridge clock: the old engine stored a Unix base time (`rtcbase`, `rtchalt`)
//    and the latched registers; gambatte-core stores running counters plus separate
//    latch registers.
//  - Records gambatte-core added are taken from a state the running core saves for the
//    same game, or set where that core's value would be wrong for the old state (the
//    prefetched opcode belongs to the old program counter, for one).
//

#include "GambatteStateMigration.h"

#include <map>

namespace pvgb {

namespace {

// gambatte-core's LoadFlag bits that go into the mode byte.
unsigned char const modeCgb = 1;

// The largest state either engine writes is a few hundred KiB.
std::size_t const maxStateSize = 8 * 1024 * 1024;
/// Far more records than either format has (about 120 and 200), so a damaged save made of
/// thousands of tiny records is refused before the label lookups get slow.
std::size_t const maxRecords = 1024;
std::size_t const maxLabelSize = 32;

struct Record {
    std::string label;
    std::vector<unsigned char> payload;
};

struct ParsedState {
    std::vector<unsigned char> header;
    std::vector<unsigned char> thumbnail;
    std::vector<Record> records;
};

class Reader {
public:
    Reader(unsigned char const *data, std::size_t size) : data_(data), size_(size), pos_(0) {}

    bool atEnd() const { return pos_ == size_; }

    bool bytes(std::size_t count, std::vector<unsigned char> &out) {
        if (count > size_ - pos_)
            return false;
        out.assign(data_ + pos_, data_ + pos_ + count);
        pos_ += count;
        return true;
    }

    bool u24(unsigned long &out) {
        if (size_ - pos_ < 3)
            return false;
        out = static_cast<unsigned long>(data_[pos_]) << 16
            | static_cast<unsigned long>(data_[pos_ + 1]) << 8
            | data_[pos_ + 2];
        pos_ += 3;
        return true;
    }

    bool label(std::string &out) {
        out.clear();
        while (pos_ < size_ && out.size() <= maxLabelSize) {
            char const c = static_cast<char>(data_[pos_++]);
            if (c == '\0')
                return !out.empty();
            out.push_back(c);
        }
        return false;
    }

private:
    unsigned char const *data_;
    std::size_t size_;
    std::size_t pos_;
};

bool parseState(unsigned char const *data, std::size_t size, std::size_t headerSize,
                ParsedState &out) {
    if (!data || size > maxStateSize)
        return false;
    Reader reader(data, size);
    unsigned long thumbnailSize = 0;
    if (!reader.bytes(headerSize, out.header) || !reader.u24(thumbnailSize)
            || !reader.bytes(thumbnailSize, out.thumbnail))
        return false;
    while (!reader.atEnd()) {
        Record record;
        unsigned long payloadSize = 0;
        if (!reader.label(record.label) || !reader.u24(payloadSize)
                || !reader.bytes(payloadSize, record.payload))
            return false;
        if (out.records.size() == maxRecords)
            return false;
        out.records.push_back(record);
    }
    return true;
}

Record const *find(std::vector<Record> const &records, char const *label) {
    for (std::size_t i = 0; i < records.size(); ++i) {
        if (records[i].label == label)
            return &records[i];
    }
    return 0;
}

/// A number record's value, read the way both engines read them: the last four bytes
/// of a longer payload, big-endian.
unsigned long number(Record const &record) {
    std::vector<unsigned char> const &p = record.payload;
    std::size_t const start = p.size() > 4 ? p.size() - 4 : 0;
    unsigned long value = 0;
    for (std::size_t i = start; i < p.size(); ++i)
        value = value << 8 | p[i];
    return value;
}

/// Big-endian payload of `size` bytes, the width gambatte-core writes for that record.
std::vector<unsigned char> encode(unsigned long value, std::size_t size) {
    std::vector<unsigned char> out(size);
    for (std::size_t i = size; i--;) {
        out[i] = value & 0xFF;
        value >>= 8;
    }
    return out;
}

void put24(std::vector<unsigned char> &out, std::size_t value) {
    out.push_back(value >> 16 & 0xFF);
    out.push_back(value >> 8 & 0xFF);
    out.push_back(value & 0xFF);
}

/// Records gambatte-core added whose value must not come from the running core,
/// because it describes that core's moment rather than the old state's. Zero is what a
/// freshly booted machine holds for each of them.
char const *const zeroedRecords[] = {
    "op", "fetched",     // the opcode prefetched at the running core's program counter
    "lcbusup",           // last cartridge bus access, a cycle time
    "hlthdma",           // HDMA pending across HALT
    "bios", "stopped",   // the boot ROM is never mapped; STOP isn't in the old state
    "ramflag",
    "spucntl",           // sound update phase
    "env1clk", "env2clk", "env4clk",
    "timesec",           // non-zero would reset the clock from a seconds count
    "rtcc",              // sub-second clock cycles
};

bool isZeroed(std::string const &label) {
    for (std::size_t i = 0; i < sizeof zeroedRecords / sizeof zeroedRecords[0]; ++i) {
        if (label == zeroedRecords[i])
            return true;
    }
    return false;
}

/// The cartridge clock as gambatte-core stores it, from the old engine's base time.
/// Mirrors the old engine's own latch (Rtc::doLatch): the counter is the time since
/// the base, frozen at `rtchalt` while the halt bit (0x40 of the day-high register)
/// is set, and past 511 days it wraps and sets the carry bit (0x80).
void convertClock(std::vector<Record> const &legacy, long long now,
                  std::map<std::string, std::vector<unsigned char> > &out) {
    Record const *base = find(legacy, "rtcbase");
    Record const *halt = find(legacy, "rtchalt");
    Record const *dh = find(legacy, "rtcdh");
    Record const *dl = find(legacy, "rtcdl");
    Record const *h = find(legacy, "rtch");
    Record const *m = find(legacy, "rtcm");
    Record const *s = find(legacy, "rtcs");
    // No base time: the cartridge has no clock, or it never ran. Keep the running
    // core's values.
    if (!base || !dh || !number(*base))
        return;

    unsigned long const oldDh = number(*dh);
    long long const stoppedAt = oldDh & 0x40 && halt ? static_cast<long long>(number(*halt)) : now;
    long long elapsed = stoppedAt - static_cast<long long>(number(*base));
    if (elapsed < 0)
        elapsed = 0;
    unsigned long dayHigh = oldDh & 0xC0;
    long long const wrap = 0x200LL * 86400;
    if (elapsed >= wrap) {
        elapsed %= wrap;
        dayHigh |= 0x80;
    }
    long long const days = elapsed / 86400;
    dayHigh |= days >> 8 & 1;

    out["rtcdh"] = encode(dayHigh, 1);
    out["rtcdl"] = encode(days & 0xFF, 1);
    out["rtch"] = encode(elapsed / 3600 % 24, 1);
    out["rtcm"] = encode(elapsed / 60 % 60, 1);
    out["rtcs"] = encode(elapsed % 60, 1);

    // The old engine's data registers only changed on a latch, so they are the
    // latched values a game reads.
    out["rtcldh"] = encode(oldDh, 1);
    if (dl) out["rtcldl"] = encode(number(*dl), 1);
    if (h) out["rtclh"] = encode(number(*h), 1);
    if (m) out["rtclm"] = encode(number(*m), 1);
    if (s) out["rtcls"] = encode(number(*s), 1);
}

// Every record the old engine's state saver writes, in its (sorted) order, with the
// payload size it always writes (0 for cartridge RAM and work RAM, whose sizes depend on
// the cartridge and the colour mode). It writes all of them every time, so a state
// missing any of them, or with one of another size, is damaged, and the converter must
// not fill the gap from the running game or read a wrong-sized value as a number.
struct LegacyRecord {
    char const *label;
    std::size_t size;
};
LegacyRecord const legacyRecords[] = {
    {"a", 1}, {"b", 1}, {"bgatrb", 1}, {"bgnatrb", 1}, {"bgntw", 2}, {"bgp", 64}, {"bgtw", 2},
    {"c", 1}, {"c1mastr", 1}, {"c2mastr", 1}, {"c3mastr", 1}, {"c4mastr", 1}, {"cc", 4},
    {"csprite", 1}, {"d", 1}, {"dmadst", 2}, {"dmasrc", 2}, {"dut1ctr", 4}, {"dut1hi", 1},
    {"dut1pos", 1}, {"dut2ctr", 4}, {"dut2hi", 1}, {"dut2pos", 1}, {"e", 1}, {"edM0tim", 4},
    {"endx", 1}, {"env1ctr", 4}, {"env1vol", 1}, {"env2ctr", 4}, {"env2vol", 1},
    {"env4ctr", 4}, {"env4vol", 1}, {"f", 1}, {"h", 1}, {"halt", 1}, {"hdma", 1},
    {"hram", 512}, {"ime", 1}, {"l", 1}, {"lcdsirq", 1}, {"ldivup", 4}, {"len1ctr", 4},
    {"len1val", 2}, {"len2ctr", 4}, {"len2val", 2}, {"len3ctr", 4}, {"len3val", 2},
    {"len4ctr", 4}, {"len4val", 2}, {"lfsrctr", 4}, {"lfsrreg", 2}, {"lodmaup", 4},
    {"ltimaup", 4}, {"lwavrdt", 4}, {"lyc", 1}, {"m0lyc", 1}, {"m0time", 2}, {"minintt", 4},
    {"nm0irq", 2}, {"nr10", 1}, {"nr13", 1}, {"nr14", 1}, {"nr23", 1}, {"nr24", 1},
    {"nr33", 1}, {"nr34", 1}, {"nr44", 1}, {"nsprite", 1}, {"objp", 64}, {"odmapos", 1},
    {"oldwy", 1}, {"pc", 2}, {"ppur0", 1}, {"ppur1", 1}, {"ppustat", 1}, {"rambank", 1},
    {"rambmod", 1}, {"rombank", 2}, {"rtcbase", 4}, {"rtcdh", 1}, {"rtcdl", 1}, {"rtch", 1},
    {"rtchalt", 4}, {"rtclld", 1}, {"rtcm", 1}, {"rtcs", 1}, {"serialt", 4}, {"skip", 1},
    {"sp", 2}, {"spattr", 10}, {"spbyte0", 10}, {"spbyte1", 10}, {"sposbuf", 80},
    {"spszbuf", 40}, {"spucntr", 4}, {"sram", 0}, {"sramon", 1}, {"swpcntr", 4}, {"swpneg", 1},
    {"swpshdw", 2}, {"tmatime", 4}, {"unhaltt", 4}, {"vcycles", 4}, {"vram", 16384},
    {"wavectr", 4}, {"wavepos", 1}, {"waveram", 16}, {"wavsmpl", 1}, {"wemastr", 1},
    {"windraw", 1}, {"winypos", 1}, {"wram", 0}, {"wscx", 1}, {"xpos", 1},
};

bool hasAllLegacyRecords(std::vector<Record> const &records) {
    for (std::size_t i = 0; i < sizeof legacyRecords / sizeof legacyRecords[0]; ++i) {
        Record const *record = find(records, legacyRecords[i].label);
        if (!record || (legacyRecords[i].size && record->payload.size() != legacyRecords[i].size))
            return false;
    }
    Record const *wram = find(records, "wram");
    return wram->payload.size() == 0x2000 || wram->payload.size() == 0x8000;
}

MigrationResult failure(std::string const &error) {
    MigrationResult result;
    result.ok = false;
    result.error = error;
    return result;
}

} // namespace

int stateFormatVersion(unsigned char const *data, std::size_t size) {
    if (!data || size < 2)
        return stateFormatUnknown;
    if (data[0] == 0x00 && data[1] == 0x01)
        return stateFormatLegacy;
    if (data[0] == 0xFF && size >= 3)
        return data[1];
    return stateFormatUnknown;
}

MigrationResult convertLegacyState(unsigned char const *legacy, std::size_t legacySize,
                                   unsigned char const *templ, std::size_t templSize,
                                   long long now) {
    if (stateFormatVersion(legacy, legacySize) != stateFormatLegacy)
        return failure("This isn't a save state from the previous Gambatte engine.");
    if (stateFormatVersion(templ, templSize) != stateFormatCore)
        return failure("Gambatte couldn't prepare the game to convert this save state.");

    ParsedState old;
    if (!parseState(legacy, legacySize, 2, old) || !hasAllLegacyRecords(old.records))
        return failure("This save state is damaged or incomplete.");
    ParsedState current;
    if (!parseState(templ, templSize, 3, current))
        return failure("Gambatte couldn't prepare the game to convert this save state.");

    // Colour mode. The old engine sized work RAM by it: 8 banks of 4 KiB in colour
    // mode, 2 otherwise.
    Record const *oldWram = find(old.records, "wram");
    Record const *newWram = find(current.records, "wram");
    if (!oldWram || !newWram)
        return failure("This save state is damaged or incomplete.");
    bool const oldCgb = oldWram->payload.size() == 0x8000;
    bool const newCgb = (current.header[2] & modeCgb) != 0;
    if (oldCgb != newCgb) {
        return failure(oldCgb
            ? "This save state was made in Game Boy Color mode. If this game has colour, turn off Force DMG Mode, close and reopen the game, then load this save state again."
            : "This save state was made in original Game Boy mode. Turn on Force DMG Mode, close and reopen the game, then load this save state again.");
    }

    std::map<std::string, std::vector<unsigned char> > replacements;
    convertClock(old.records, now, replacements);

    std::vector<unsigned char> out;
    out.reserve(templSize + legacySize);
    out.push_back(0xFF);
    out.push_back(stateFormatCore);
    out.push_back(current.header[2]);

    // The old thumbnail, when it has the size gambatte-core expects.
    std::vector<unsigned char> const &thumbnail =
        old.thumbnail.size() == current.thumbnail.size() || current.thumbnail.empty()
            ? old.thumbnail : current.thumbnail;
    put24(out, thumbnail.size());
    out.insert(out.end(), thumbnail.begin(), thumbnail.end());

    // gambatte-core's records, in its order.
    for (std::size_t i = 0; i < current.records.size(); ++i) {
        Record const &record = current.records[i];
        std::vector<unsigned char> payload = record.payload;

        std::map<std::string, std::vector<unsigned char> >::const_iterator replaced =
            replacements.find(record.label);
        Record const *fromOld = find(old.records, record.label.c_str());
        if (replaced != replacements.end()) {
            payload = replaced->second;
        } else if (isZeroed(record.label)) {
            payload = encode(0, record.payload.size());
        } else if (fromOld) {
            // Numbers are 1 to 4 bytes. An empty record is a block of memory the game
            // doesn't have (cartridge RAM on most cartridges) and has to stay empty.
            bool const isNumber = !record.payload.empty() && record.payload.size() <= 4
                && fromOld->payload.size() <= 4;
            if (isNumber) {
                payload = encode(number(*fromOld), record.payload.size());
            } else if (fromOld->payload.size() == record.payload.size()) {
                payload = fromOld->payload;
            } else {
                // A block of memory of a different size means a different layout (or,
                // for cartridge RAM, a different cartridge). gambatte-core would load
                // part of it over the running game's memory, so refuse.
                return failure("This save state doesn't match this game's memory layout ("
                    + record.label + ").");
            }
        }

        out.insert(out.end(), record.label.begin(), record.label.end());
        out.push_back(0);
        put24(out, payload.size());
        out.insert(out.end(), payload.begin(), payload.end());
    }

    MigrationResult result;
    result.ok = true;
    result.data.swap(out);
    return result;
}

} // namespace pvgb
