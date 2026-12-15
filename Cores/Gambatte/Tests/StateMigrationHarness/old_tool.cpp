// Runs the previous Gambatte engine: load a ROM, run frames, write a save state.
// usage: old_tool rom out.gqs frames [dmg]
#include "gambatte.h"
#include <cstdlib>
#include <cstdio>
#include <vector>
struct NoInput : gambatte::InputGetter { unsigned operator()() { return 0; } };
int main(int argc, char **argv) {
	gambatte::GB gb;
	NoInput input;
	gb.setInputGetter(&input);
	unsigned flags = argc > 4 ? gambatte::GB::FORCE_DMG : 0;
	if (gb.load(argv[1], flags) != 0) { std::puts("load failed"); return 1; }
	std::vector<gambatte::uint_least32_t> video(160 * 144), audio(35112 + 2064);
	for (int f = 0, n = std::atoi(argv[3]); f < n; ++f) {
		std::size_t samples = 35112;
		gb.runFor(&video[0], 160, &audio[0], samples);
	}
	if (!gb.saveState(&video[0], 160, argv[2])) { std::puts("save failed"); return 1; }
	return 0;
}
