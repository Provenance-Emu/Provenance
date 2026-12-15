/* Build configuration of the prebuilt engine. Every consumer of the engine's
 * headers must see the same values, because they change structure layouts. */
#ifndef GENESISPLUS_CONFIG_H
#define GENESISPLUS_CONFIG_H

#ifndef LSB_FIRST
#define LSB_FIRST
#endif
#ifndef HAVE_ZLIB
#define HAVE_ZLIB
#endif
#ifndef Z7_ST
#define Z7_ST
#endif
#ifndef ZSTD_DISABLE_ASM
#define ZSTD_DISABLE_ASM
#endif
#ifndef ZSTD_STATIC_LINKING_ONLY
#define ZSTD_STATIC_LINKING_ONLY
#endif
#ifndef USE_32BPP_RENDERING
#define USE_32BPP_RENDERING
#endif
#ifndef __LIBRETRO__
#define __LIBRETRO__
#endif
#ifndef HAVE_OVERCLOCK
#define HAVE_OVERCLOCK
#endif
#ifndef HAVE_OPLL_CORE
#define HAVE_OPLL_CORE
#endif
#ifndef HAVE_YM3438_CORE
#define HAVE_YM3438_CORE
#endif
#ifndef INLINE
#define INLINE static inline
#endif
#ifndef Z80_OVERCLOCK_SHIFT
#define Z80_OVERCLOCK_SHIFT 20
#endif
#ifndef M68K_OVERCLOCK_SHIFT
#define M68K_OVERCLOCK_SHIFT 20
#endif
#ifndef USE_LIBCHDR
#define USE_LIBCHDR 1
#endif
#ifndef HAVE_LROUND
#define HAVE_LROUND
#endif

#endif
