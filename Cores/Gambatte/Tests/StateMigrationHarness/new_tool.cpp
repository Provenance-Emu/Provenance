// Runs gambatte-core: load a ROM, convert an old state with the template from the running
// core, load it, save it back out, run frames and save again.
// usage: new_tool rom old.gqs converted.out after.out frames [dmg] [now]
#include "gambatte.h"
#include "GambatteStateMigration.h"
#include <cstdlib>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <vector>
static unsigned noInput(void *) { return 0; }
static void write(char const *path, char const *d, std::size_t n) { std::ofstream(path, std::ios::binary).write(d, n); }
int main(int argc, char **argv) {
	gambatte::GB gb;
	gb.setInputGetter(noInput, 0);
	bool dmg = argc > 6 && argv[6][0] == 'd';
	std::ifstream rf(argv[1], std::ios::binary);
	std::vector<char> rom((std::istreambuf_iterator<char>(rf)), std::istreambuf_iterator<char>());
	unsigned flags = gambatte::GB::NO_BIOS | (!dmg && (rom[0x143] & 0x80) ? gambatte::GB::CGB_MODE : 0);
	if (gb.load(argv[1], flags) != 0) { std::puts("load failed"); return 1; }
	std::vector<char> templ(gb.saveState(0, 0, (char *)0));
	gb.saveState(0, 0, &templ[0]);
	std::ifstream sf(argv[2], std::ios::binary);
	std::vector<unsigned char> old((std::istreambuf_iterator<char>(sf)), std::istreambuf_iterator<char>());
	long long now = argc > 7 ? std::atoll(argv[7]) : 0;
	pvgb::MigrationResult r = pvgb::convertLegacyState(old.empty() ? 0 : &old[0], old.size(),
		(unsigned char const *)&templ[0], templ.size(), now);
	if (!r.ok) { std::printf("convert failed: %s\n", r.error.c_str()); return 2; }
	write(argv[3], (char const *)&r.data[0], r.data.size());
	if (!gb.loadState((char const *)&r.data[0], r.data.size())) { std::puts("core rejected converted state"); return 3; }
	std::vector<gambatte::uint_least32_t> video(160 * 144), audio(35112 + 2064);
	for (int f = 0, n = std::atoi(argv[5]); f < n; ++f) {
		std::size_t samples = 35112;
		gb.runFor(&video[0], 160, &audio[0], samples);
	}
	std::vector<char> after(gb.saveState(0, 0, (char *)0));
	gb.saveState(0, 0, &after[0]);
	write(argv[4], &after[0], after.size());
	std::puts("ok");
	return 0;
}
