//
//  PVThinLibretroFrontend.mm
//  PVCoreBridgeRetro
//
//  Created by Claude (Agent) on 2026-03-13.
//  Copyright © 2026 Provenance Emu. All rights reserved.
//
//  Implementation of the thin, RetroArch-free libretro frontend.
//  See PVThinLibretroFrontend.h for the design rationale.
//
//  Key design decisions:
//  - No RetroArch headers: only libretro.h, dlopen/dlsym, EAGL, and Provenance frameworks
//  - Static C callbacks forward to the ObjC instance via a weak _thinCurrent pointer
//  - Core options stored in a mutable dictionary; dirty flag drives VARIABLE_UPDATE
//  - HW-render cores get an EAGLContext + IOSurface-backed FBO (same approach as PVLibRetroGLESCore)
//  - Vulkan HW-render cores get MoltenVK via dlopen + retro_hw_render_interface_vulkan
//  - Serialization uses retro_serialize_size / retro_serialize / retro_unserialize directly
//

#import "PVThinLibretroFrontend.h"
#import "PVRetroArchStateDecoder.h"
#import "PVThinCoreCallGate.h"
#if TARGET_OS_MACCATALYST
#include "PVCatalystPlayGL.hpp"
#endif
#if SWIFT_PACKAGE
@import PVLibRetroSupport;
#else
#import <PVCoreBridgeRetro/PVCoreBridgeRetro-Swift.h>
#endif

@import Foundation;
@import QuartzCore;   // CACurrentMediaTime
@import CoreVideo;    // kCVPixelFormatType_32BGRA
#if TARGET_OS_IOS || TARGET_OS_MACCATALYST
@import UIKit;        // UIDevice battery API
#elif TARGET_OS_TV
@import UIKit;        // UIApplication state (teardown wait budget)
#endif
@import PVLoggingObjC;
@import PVCoreBridge;
@import PVCoreObjCBridge;
@import PVAudio;
@import PVSettings;
@import PVSupport;

// Peripheral hardware frameworks
#if __has_include(<AVFoundation/AVFoundation.h>)
#import <AVFoundation/AVFoundation.h>
#define PV_HAS_AVFOUNDATION 1
#else
#define PV_HAS_AVFOUNDATION 0
#endif

#if __has_include(<AudioToolbox/AudioToolbox.h>)
#import <AudioToolbox/AudioToolbox.h>
#define PV_HAS_AUDIOTOOLBOX 1
#else
#define PV_HAS_AUDIOTOOLBOX 0
#endif

#if __has_include(<CoreMIDI/CoreMIDI.h>) && !TARGET_OS_TV
#import <CoreMIDI/CoreMIDI.h>
#define PV_HAS_COREMIDI 1
#else
#define PV_HAS_COREMIDI 0
#endif

#if __has_include(<Accelerate/Accelerate.h>)
#import <Accelerate/Accelerate.h>
#define PV_HAS_ACCELERATE 1
#else
#define PV_HAS_ACCELERATE 0
#endif

#include <dlfcn.h>
#include <fcntl.h>
#include <os/lock.h>
#include <string.h>
#include <dirent.h>
#include <exception>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <unistd.h>
#include <mach/mach_time.h>
#import <objc/message.h>

#if DEBUG
#include <os/signpost.h>
#endif

/// Returns true if Provenance has acquired JIT at runtime (bridged from DOLJitManager).
/// Defined in PVLibRetro+JIT.swift via @_cdecl("pvjit_acquired").
extern "C" bool pvjit_acquired(void) noexcept;

/// Returns true when the thin VFS should memory-map this open (FREQUENT_ACCESS or
/// read-only disk image). Defined in ThinVFSDiskImagePolicy.swift.
extern "C" bool pv_thin_vfs_should_memory_map(const char *path, uint32_t mode, uint32_t hints, int64_t fileSize) noexcept;

// Peripheral interfaces: sensor (CoreMotion), location (CoreLocation), LED (GameController)
#if __has_include(<CoreMotion/CoreMotion.h>) && !TARGET_OS_TV && !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
#import <CoreMotion/CoreMotion.h>
#define PV_HAS_COREMOTION 1
#else
#define PV_HAS_COREMOTION 0
#endif

#if __has_include(<CoreLocation/CoreLocation.h>) && !TARGET_OS_TV
#import <CoreLocation/CoreLocation.h>
#define PV_HAS_CORELOCATION 1
#else
#define PV_HAS_CORELOCATION 0
#endif

@import GameController;

@interface NSObject (PVLibRetroRumbleHelperDecl)
+ (void)rumbleWithPort:(uint32_t)port isStrong:(BOOL)isStrong strength:(uint16_t)strength;
@end

/// Rumble callback matching retro_set_rumble_state_t.
/// Dispatches to PVLibRetroRumbleHelper (Swift) via ObjC runtime.
static bool pv_retro_rumble_callback(unsigned port, enum retro_rumble_effect effect, uint16_t strength) {
    Class helper = [PVLibRetroRumbleHelper class];
    if (!helper) return false;
    BOOL isStrong = (effect == RETRO_RUMBLE_STRONG);
    SEL sel = @selector(rumbleWithPort:isStrong:strength:);
    if ([helper respondsToSelector:sel]) {
        ((void(*)(id, SEL, uint32_t, BOOL, uint16_t))objc_msgSend)(helper, sel, (uint32_t)port, isStrong, strength);
        return true;
    }
    return false;
}
#include <stdarg.h>
#include <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <atomic>

#if HAVE_RCHEEVOS
#include "rc_client.h"
// rc_libretro.h lives in rcheevos/src (not the public include/ dir CRcheevos
// exposes), and the SPM cSettings header path doesn't reach this .mm's
// quote-includes under the Xcode workspace build. Quote-includes resolve
// relative to this file first, so reference it by relative path. Its own
// sub-includes (libretro.h, rc_consoles.h) resolve via the existing search paths.
#include "../../../PVRcheevos/rcheevos/src/rc_libretro.h"
#endif

// ---------------------------------------------------------------------------
// MARK: - libretro Performance Interface
// ---------------------------------------------------------------------------

#define PV_PERF_MAX_COUNTERS 256

/// Mach timebase ratio cached once for mach_absolute_time -> microsecond conversion.
static double pv_perf_timebase_ratio = 0.0;

static void pv_perf_ensure_timebase(void) {
    if (pv_perf_timebase_ratio == 0.0) {
        mach_timebase_info_data_t info;
        mach_timebase_info(&info);
        pv_perf_timebase_ratio = (double)info.numer / (double)info.denom;
    }
}

/// Registered perf counters from cores. Each points at a static inside the
/// core's dylib, so entries must be dropped before that dylib is dlclosed
/// (`pv_perf_unregister_image`); a stale entry is read by the next core's
/// `perf_log` (virtualjaguar calls it from `retro_deinit`) and faults.
static struct retro_perf_counter *pv_perf_counters[PV_PERF_MAX_COUNTERS];
static unsigned pv_perf_counter_count = 0;
/// Guards the registry: cores register on their own threads while another
/// frontend's teardown unregisters on its own.
static os_unfair_lock pv_perf_lock = OS_UNFAIR_LOCK_INIT;

#if DEBUG
/// Signpost log handle for Instruments profiling of libretro perf counters.
static os_log_t pv_perf_signpost_log(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("org.provenance-emu.PVCoreBridgeRetro", "libretro-perf");
    });
    return log;
}
#endif

/// Returns current time in microseconds (retro_perf_get_time_usec_t).
retro_time_t pv_perf_get_time_usec(void) {
    pv_perf_ensure_timebase();
    return (retro_time_t)(mach_absolute_time() * pv_perf_timebase_ratio / 1000.0);
}

/// Returns a raw performance tick (retro_perf_get_counter_t).
retro_perf_tick_t pv_perf_get_counter(void) {
    return (retro_perf_tick_t)mach_absolute_time();
}

/// Returns a bitmask of detected SIMD CPU features (retro_get_cpu_features_t).
uint64_t pv_perf_get_cpu_features(void) {
#if defined(__aarch64__) || defined(__arm64__)
    return RETRO_SIMD_NEON | RETRO_SIMD_ASIMD;
#elif defined(__x86_64__)
    return RETRO_SIMD_SSE | RETRO_SIMD_SSE2;
#else
    return 0;
#endif
}

/// Register a performance counter (retro_perf_register_t).
void pv_perf_register(struct retro_perf_counter *_Nullable counter) {
    if (!counter) return;
    os_unfair_lock_lock(&pv_perf_lock);
    if (!counter->registered && pv_perf_counter_count < PV_PERF_MAX_COUNTERS) {
        pv_perf_counters[pv_perf_counter_count++] = counter;
        counter->registered = true;
    }
    os_unfair_lock_unlock(&pv_perf_lock);
}

void pv_perf_unregister_image(const void *_Nullable imageHeader) {
    if (!imageHeader) return;
    os_unfair_lock_lock(&pv_perf_lock);
    unsigned kept = 0;
    for (unsigned i = 0; i < pv_perf_counter_count; i++) {
        struct retro_perf_counter *c = pv_perf_counters[i];
        Dl_info info;
        if (c && dladdr(c, &info) && info.dli_fbase == imageHeader) {
            // Still mapped here; clear the flag so a reload re-registers.
            c->registered = false;
            continue;
        }
        pv_perf_counters[kept++] = c;
    }
    for (unsigned i = kept; i < pv_perf_counter_count; i++) {
        pv_perf_counters[i] = NULL;
    }
    pv_perf_counter_count = kept;
    os_unfair_lock_unlock(&pv_perf_lock);
}

unsigned pv_perf_registered_count(void) {
    os_unfair_lock_lock(&pv_perf_lock);
    unsigned count = pv_perf_counter_count;
    os_unfair_lock_unlock(&pv_perf_lock);
    return count;
}

/// Start a registered counter (retro_perf_start_t).
void pv_perf_start(struct retro_perf_counter *_Nullable counter) {
    if (!counter) return;
    counter->call_cnt++;
    counter->start = mach_absolute_time();
#if DEBUG
    if (counter->ident) {
        os_signpost_interval_begin(pv_perf_signpost_log(),
            (os_signpost_id_t)(uintptr_t)counter,
            "perf_counter", "%s", counter->ident);
    }
#endif
}

/// Stop a registered counter (retro_perf_stop_t).
void pv_perf_stop(struct retro_perf_counter *_Nullable counter) {
    if (!counter) return;
    counter->total += mach_absolute_time() - counter->start;
#if DEBUG
    if (counter->ident) {
        os_signpost_interval_end(pv_perf_signpost_log(),
            (os_signpost_id_t)(uintptr_t)counter,
            "perf_counter", "%s", counter->ident);
    }
#endif
}

/// Log all registered perf counters (retro_perf_log_t).
void pv_perf_log(void) {
    pv_perf_ensure_timebase();
    double ns_ratio = pv_perf_timebase_ratio;
    os_unfair_lock_lock(&pv_perf_lock);
    unsigned count = pv_perf_counter_count;
    for (unsigned i = 0; i < count; i++) {
        struct retro_perf_counter *c = pv_perf_counters[i];
        if (!c) continue;
        double total_ms = (double)c->total * ns_ratio / 1e6;
        ILOG(@"[PERF] %s: %.3f ms (%llu calls)",
             c->ident ? c->ident : "(null)", total_ms, (unsigned long long)c->call_cnt);
    }
    os_unfair_lock_unlock(&pv_perf_lock);
#if DEBUG
    os_signpost_event_emit(pv_perf_signpost_log(), OS_SIGNPOST_ID_EXCLUSIVE,
                           "perf_log", "dumped %u counters", count);
#endif
}

// Vulkan support via MoltenVK (loaded at runtime via dlopen)
#if HAVE_VULKAN
#include "libretro_vulkan.h"
/// Triple-buffer: 3 sync slots allow zero-copy texture sharing — by the time
/// the core wraps around to reuse slot 0 (on frame 3), our Metal present of
/// frame 0 is guaranteed to have completed. This eliminates the GPU blit that
/// was previously needed to snapshot each frame.
#define THIN_VULKAN_SYNC_SLOTS 3
/// Upper bound for every wait on a per-slot frame fence. A frame's GPU work
/// finishes in milliseconds; a fence still unsignaled after this long belongs to a
/// hung or lost device. Waiting forever there wedges the emu thread (and, when the
/// wait used to happen under `_vulkanQueueLock`, the core's own queue submits), so
/// we log and carry on instead.
static const uint64_t kThinVulkanFenceTimeoutNs = 2ull * NSEC_PER_SEC;
/// A zero timeout turns vkWaitForFences into a non-blocking status query. Used to
/// check, under `_vulkanQueueLock`, whether a slot's previous submission retired
/// before its fence is reset for reuse.
static const uint64_t kThinVulkanFencePollTimeoutNs = 0;
#endif

// ---------------------------------------------------------------------------
// MARK: - Microphone ring buffer
// ---------------------------------------------------------------------------

/// Simple lock-free single-producer/single-consumer ring buffer for mic PCM data.
/// AudioUnit callback writes, libretro read_mic reads.
#define PV_MIC_RING_BUFFER_SIZE (16384) // 16 KB — ~170 ms at 48kHz mono 16-bit

typedef struct pv_mic_ring_buffer {
    int16_t *data;
    size_t capacity;    // in samples (int16_t count)
    _Atomic size_t writePos;
    _Atomic size_t readPos;
} pv_mic_ring_buffer_t;

static pv_mic_ring_buffer_t *pv_mic_ring_create(size_t capacity_samples) {
    pv_mic_ring_buffer_t *rb = (pv_mic_ring_buffer_t *)calloc(1, sizeof(*rb));
    if (!rb) return NULL;
    rb->data = (int16_t *)calloc(capacity_samples, sizeof(int16_t));
    if (!rb->data) { free(rb); return NULL; }
    rb->capacity = capacity_samples;
    atomic_store(&rb->writePos, 0);
    atomic_store(&rb->readPos, 0);
    return rb;
}

static void pv_mic_ring_free(pv_mic_ring_buffer_t *rb) {
    if (!rb) return;
    free(rb->data);
    free(rb);
}

static size_t pv_mic_ring_available(pv_mic_ring_buffer_t *rb) {
    size_t w = atomic_load(&rb->writePos);
    size_t r = atomic_load(&rb->readPos);
    return (w >= r) ? (w - r) : (rb->capacity - r + w);
}

static size_t pv_mic_ring_write(pv_mic_ring_buffer_t *rb, const int16_t *samples, size_t count) {
    size_t written = 0;
    size_t w = atomic_load(&rb->writePos);
    size_t r = atomic_load(&rb->readPos);
    for (size_t i = 0; i < count; i++) {
        size_t next = (w + 1) % rb->capacity;
        if (next == r) break; // full
        rb->data[w] = samples[i];
        w = next;
        written++;
    }
    atomic_store(&rb->writePos, w);
    return written;
}

static size_t pv_mic_ring_read(pv_mic_ring_buffer_t *rb, int16_t *samples, size_t count) {
    size_t readCount = 0;
    size_t r = atomic_load(&rb->readPos);
    size_t w = atomic_load(&rb->writePos);
    for (size_t i = 0; i < count; i++) {
        if (r == w) break; // empty
        samples[i] = rb->data[r];
        r = (r + 1) % rb->capacity;
        readCount++;
    }
    atomic_store(&rb->readPos, r);
    return readCount;
}

// ---------------------------------------------------------------------------
// MARK: - Microphone handle (opaque retro_microphone_t)
// ---------------------------------------------------------------------------

#if PV_HAS_AUDIOTOOLBOX
struct retro_microphone {
    AudioUnit audioUnit;
    AudioStreamBasicDescription format;
    pv_mic_ring_buffer_t *ringBuffer;
    bool isRunning;
    unsigned sampleRate;
};
#endif

// ---------------------------------------------------------------------------
// MARK: - MIDI state
// ---------------------------------------------------------------------------

#if PV_HAS_COREMIDI
#define PV_MIDI_READ_BUFFER_SIZE 4096

typedef struct pv_midi_state {
    MIDIClientRef client;
    MIDIPortRef inputPort;
    MIDIPortRef outputPort;
    MIDIEndpointRef inputEndpoint;
    MIDIEndpointRef outputEndpoint;
    uint8_t readBuffer[PV_MIDI_READ_BUFFER_SIZE];
    _Atomic size_t readWritePos;
    _Atomic size_t readReadPos;
    bool initialized;
} pv_midi_state_t;

static pv_midi_state_t s_midiState = {0};
/// Lock protecting concurrent ring-buffer reads and writes during active MIDI use.
/// Ensures byte data is written before the index advances (no TOCTOU window).
/// NOTE: lifecycle transitions (thin_midi_ensure_initialized / thin_midi_shutdown)
/// are not fully protected by this lock; they must be called on non-concurrent paths
/// (i.e., before any CoreMIDI callbacks or libretro reads are in flight).
static os_unfair_lock s_midiRingLock = OS_UNFAIR_LOCK_INIT;

/// Thread-safe cache of user-selected MIDI output destination endpoint refs.
/// Updated by +setMIDIOutputEndpoints: (called from Swift via MIDIDeviceManager observation).
/// -1 = never explicitly set by the user — legacy fallback: thin_midi_write uses MIDIGetDestination(0).
///      This preserves the pre-PR behaviour for cores that use pv_libretro_midi_interface() but
///      do not wire up the MIDIDeviceManager observer (e.g. the full RetroArch bridge PVLibRetroCore).
///  0 = user explicitly selected "None" — thin_midi_write is a no-op.
/// >0 = N user-selected destinations.
static os_unfair_lock s_midiDestCacheLock = OS_UNFAIR_LOCK_INIT;
static MIDIEndpointRef s_midiCachedDests[16] = {0};
static int s_midiCachedDestCount = -1; // -1 = never set; 0 = "None"; >0 = N destinations

/// User-level MIDI master switch (the pause-menu "MIDI" toggle, driven from Swift via
/// +setMIDIEnabled:). Kept outside `s_midiState` so `thin_midi_shutdown()`'s memset does
/// not reset it. libretro's `retro_midi_interface` contract is that `input_enabled` /
/// `output_enabled` report the *current* state, so flipping this mid-game is visible to any
/// core that re-checks; `read` / `write` also honour it so cores that cached an earlier
/// "enabled" answer stop sending and receiving as soon as the user turns MIDI off.
static _Atomic bool s_midiEnabled = true;
#endif

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
@import OpenGLES.ES3;
@import OpenGLES.EAGL;
@import IOSurface;
@import OpenGLES.EAGLIOSurface;
#endif

#if !TARGET_OS_WATCH
// The video delegate uses GL wire values even for software frames presented via Metal.
// Catalyst has no EAGL context. Keep these local to the frontend.
namespace {
constexpr GLenum kVideoBGRA = 0x80E1;
constexpr GLenum kVideoRGB = 0x1907;
constexpr GLenum kVideoRGBA = 0x1908;
constexpr GLenum kVideoUnsignedByte = 0x1401;
constexpr GLenum kVideoRGB565 = 0x8363;
constexpr GLenum kVideoRGBA5551 = 0x8034;
constexpr GLenum kVideoRGBA8 = 0x8058;
}
#endif

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // EAGLContext on iOS 17+

// ---------------------------------------------------------------------------
// MARK: - Private EAGLContext SPI for IOSurface binding
// ---------------------------------------------------------------------------
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
@interface EAGLContext (ThinFrontendIOSurface)
- (BOOL)texImageIOSurface:(IOSurfaceRef)ioSurface
                   target:(NSUInteger)target
           internalFormat:(NSUInteger)internalFormat
                    width:(uint32_t)width
                   height:(uint32_t)height
                   format:(NSUInteger)format
                     type:(NSUInteger)type
                    plane:(uint32_t)plane;
@end
#endif

// ---------------------------------------------------------------------------
// MARK: - libretro function-pointer table
// ---------------------------------------------------------------------------

/// All `retro_*` function pointers resolved from the core dylib.
typedef struct PVThinLibretroSymbols {
    // Core lifecycle
    void     (*retro_init)(void);
    void     (*retro_deinit)(void);
    unsigned (*retro_api_version)(void);
    void     (*retro_get_system_info)(struct retro_system_info *info);
    void     (*retro_get_system_av_info)(struct retro_system_av_info *info);
    bool     (*retro_load_game)(const struct retro_game_info *game);
    void     (*retro_unload_game)(void);
    void     (*retro_run)(void);
    void     (*retro_reset)(void);

    // Callbacks
    void     (*retro_set_environment)(retro_environment_t cb);
    void     (*retro_set_video_refresh)(retro_video_refresh_t cb);
    void     (*retro_set_audio_sample)(retro_audio_sample_t cb);
    void     (*retro_set_audio_sample_batch)(retro_audio_sample_batch_t cb);
    void     (*retro_set_input_poll)(retro_input_poll_t cb);
    void     (*retro_set_input_state)(retro_input_state_t cb);

    // Controller port device type (e.g. mouse on port 1 for Mario Paint)
    void     (*retro_set_controller_port_device)(unsigned port, unsigned device);

    // State / cheats
    size_t   (*retro_serialize_size)(void);
    bool     (*retro_serialize)(void *data, size_t size);
    bool     (*retro_unserialize)(const void *data, size_t size);
    void     (*retro_cheat_reset)(void);
    void     (*retro_cheat_set)(unsigned index, bool enabled, const char *code);

    // Memory (SRAM / battery saves)
    void    *(*retro_get_memory_data)(unsigned id);
    size_t   (*retro_get_memory_size)(unsigned id);
} PVThinLibretroSymbols;

#define THIN_RESOLVE(sym, handle, name) \
    do { \
        (sym).name = (typeof((sym).name))dlsym((handle), #name); \
        if (!(sym).name) { WLOG(@"ThinFrontend: missing symbol %s", #name); } \
    } while (0)

// ---------------------------------------------------------------------------
// MARK: - Private interface
// ---------------------------------------------------------------------------

/// What the network side hands the emulation thread for the core's netpacket
/// callbacks. Delivered in arrival order so a peer's `connected` precedes its packets.
typedef NS_ENUM(uint8_t, PVThinNetpacketEventKind) {
    PVThinNetpacketEventStart,
    PVThinNetpacketEventStop,
    PVThinNetpacketEventConnected,
    PVThinNetpacketEventDisconnected,
    PVThinNetpacketEventPacket,
};

@interface PVThinNetpacketEvent : NSObject
@property (nonatomic) PVThinNetpacketEventKind kind;
@property (nonatomic) uint16_t clientID;
@property (nonatomic, nullable) NSData *data;
@end

@implementation PVThinNetpacketEvent
@end

/// Packets waiting for the core, in bytes, beyond which new ones are dropped.
/// Only reached when the emulation loop stops pumping (pause menu) while peers keep sending.
static const size_t kThinNetpacketQueueLimitBytes = 32 * 1024 * 1024;

@interface PVThinLibretroFrontend () {
    void *_dylibHandle;
    PVThinLibretroSymbols _sym;

#if HAVE_RCHEEVOS
    /// rcheevos runtime owned by this frontend. Created lazily in
    /// loadAchievementsForGameHash and reused across game changes.
    rc_client_t *_rcClient;
    /// Hardcore mode flag passed through to rc_client_set_hardcore_enabled.
    /// Read by Swift via the achievementsActive accessor; written by
    /// loadAchievementsForGameHash:hardcore:completion:.
    BOOL _rcHardcore;
    /// Flat<->bus memory map built by rc_libretro_memory_init at game-load so
    /// rc_client's FLAT reads resolve correctly for multi-region consoles
    /// (SNES/Genesis/Saturn/GBA). Replaces the hand-rolled bus-address walk.
    rc_libretro_memory_regions_t _rcLibretroRegions;
#endif
    /// Atomic guard read every frame inside tickAchievements. Set by the
    /// load-game completion path and cleared by unloadAchievements so the
    /// per-frame `rc_client_do_frame` call is gated on a confirmed session.
    std::atomic<bool> _rcAchievementsActive;
    /// True once _rcLibretroRegions is built; gates the rc_libretro read path
    /// (falls back to the legacy descriptor walk when false).
    std::atomic<bool> _rcMemoryRegionsReady;
    /// Queue of unlock notifications that fired before the Swift core wired
    /// `achievementTriggeredBlock`. Flushed in the custom setter so a player
    /// who unlocks early (e.g. first-frame trigger) still sees the toast.
    /// Cheevos audit Section F.1.
    NSMutableArray<NSDictionary *> *_pendingUnlocks;
    /// Guards `_achievementTriggeredBlock` and `_pendingUnlocks` ONLY. Deliberately
    /// NOT `@synchronized(self)`: the emulation loop holds that around every
    /// `executeFrame`, and the main thread wires the block while the emu thread
    /// can be parked inside `executeFrame` waiting on the main queue (e.g. a
    /// synchronous main-queue NSNotification observer). Held for a pointer
    /// copy / array swap only — never across a callback or any blocking call.
    os_unfair_lock _cheevosBlockLock;

    // AV info & system info
    struct retro_system_info _rawSystemInfo;
    struct retro_system_av_info _rawAVInfo;

    // Last actually-rendered frame dimensions (from video_refresh callback).
    // These may differ from _rawAVInfo.geometry when the core renders at a
    // resolution that doesn't match its reported base geometry.
    unsigned _lastRenderedWidth;
    unsigned _lastRenderedHeight;

    // Core options
    NSMutableDictionary<NSString *, NSString *> *_coreOptions;
    BOOL _coreOptionsDirty;
    /// A reset is waiting for the core to read changed options. Guarded by `_optionsLock`.
    BOOL _resetAfterOptionsApplied;
    /// Set to YES after `retro_run` throws an uncatchable C++ exception
    /// (typically `vk::DeviceLostError` from a libretro core's own Vulkan
    /// stack). Subsequent `runFrame` calls become no-ops so we don't keep
    /// re-entering a known-bad core every emulation tick.
    BOOL _coreDidThrow;
    os_unfair_lock _optionsLock;

    // Structured option metadata (for CoreOptional UI support)
    NSMutableArray<NSDictionary<NSString *, id> *> *_coreOptionDefinitions;
    NSMutableArray<NSDictionary<NSString *, id> *> *_coreOptionCategories;
    NSMutableDictionary<NSString *, NSNumber *> *_coreOptionVisibility;

    // Frame-time callback (RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK)
    struct retro_frame_time_callback _frameTimeCallback;
    BOOL _hasFrameTimeCallback;
    int64_t _lastFrameTimeUs;

    // Frame-pace diagnostics, emulation thread only: one `[PACE]` log line per
    // window (see `_thinRecordFramePace:`).
    double _paceWindowStart;
    uint32_t _paceFrames;
    uint32_t _paceOverBudget;
    double _paceRunTotal;
    double _paceRunMax;
    NSUInteger _paceAudioOverflowBytes;

    // Audio callback (RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK)
    struct retro_audio_callback _audioCallback;
    BOOL _hasAudioCallback;

    // Keyboard callback
    retro_keyboard_event_t _keyboardEventCb;

    // HW render state — @package so static C trampolines can access via ->
    @package
    struct retro_hw_render_callback _hwRenderCallback;
    BOOL _hwRenderRequested;
#if TARGET_OS_MACCATALYST
    PVCatalystPlayGL _playGL;
#endif

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    EAGLContext *_glContext;
    EAGLContext *_glShareContext;
    IOSurfaceRef _ioSurface;
    GLuint _emuFBO;
    GLuint _emuColorTex;
    GLuint _emuDepthRB;
    /// YES after startRenderingOnAlternateThread has been called on the render delegate.
    /// Used to avoid calling it more than once per session.
    BOOL _renderDelegateStarted;
    /// Current FBO dimensions — used to detect when a resize is needed.
    uint32_t _fboWidth;
    uint32_t _fboHeight;
    /// Set to YES when SET_SYSTEM_AV_INFO / SET_GEOMETRY fires with different dimensions
    /// while a HW FBO is already live. The FBO is rebuilt on the next runFrame call
    /// so that context_reset fires on the emulation thread.
    BOOL _hwFBONeedsRebuild;

    // --- Threaded-core (own render thread) GLES support ---
    //
    // Some libretro cores spawn their OWN render thread and call the HW-render
    // callbacks (get_current_framebuffer / get_proc_address) from THAT thread,
    // not from the emulation thread that drives retro_run. The motivating case
    // is PPSSPP on GLES, which hardcodes useEmuThread=true upstream
    // (libretro/libretro.cpp: `useEmuThread = ctx->GetGPUCore()==GPUCORE_GLES`)
    // and runs its GLRenderManager render step off-thread; other GLES cores may
    // do the same. EAGL "current context" is per-thread, so that foreign thread
    // has no current GL context and (because FBOs are NOT shared across contexts
    // in a sharegroup) no usable FBO unless we provision one lazily.
    //
    // We detect this purely by THREAD IDENTITY inside the callbacks — no per-core
    // hardcoding — so the working non-threaded cores (Mupen64, ParaLLEl-N64,
    // Beetle PSX HW-GL) are completely unaffected: their callbacks always run on
    // the emu thread and take the existing path.

    /// pthread of the emulation thread (the thread that ran setupHardwareContextFBO
    /// and drives retro_run). Captured at FBO-setup time. The HW callbacks compare
    /// against this to distinguish "called from the emu thread" (existing path) vs
    /// "called from the core's own render thread" (needs its own context + FBO).
    pthread_t _emuThreadHandle;
    BOOL _emuThreadHandleValid;

    /// Set YES once a HW callback fires from a thread that is NOT the emu thread.
    /// While set, runFrame STOPS re-currenting _glContext on the emu thread (the
    /// core's render thread now owns rendering into our shared color texture), so
    /// the same EAGLContext is never made current on two threads at once.
    /// Non-threaded cores never set this — their per-frame re-current is unchanged.
    BOOL _coreOwnsRenderThread;

    /// Dedicated GL context for the core's own render thread, created lazily in the
    /// HW callback on first foreign-thread invocation. Shares _glContext's sharegroup
    /// so it sees the same _emuColorTex / _emuDepthRB (textures & renderbuffers ARE
    /// shared across a sharegroup; FBOs are NOT, hence the separate FBO below).
    EAGLContext *_coreThreadGLContext;

    /// FBO owned by _coreThreadGLContext, wrapping the SHARED _emuColorTex /
    /// _emuDepthRB. Returned from get_current_framebuffer when called on the core's
    /// render thread. Rebuilt when the shared color texture id changes (resize).
    GLuint _coreThreadFBO;
    GLuint _coreThreadFBOColorTex; // _emuColorTex value the _coreThreadFBO was built against
#endif

    // Vulkan state (when using MoltenVK via dlopen)
#if HAVE_VULKAN
    void *_vulkanLibrary;
    VkInstance _vulkanInstance;
    VkDevice _vulkanDevice;
    VkQueue _vulkanQueue;
    VkPhysicalDevice _vulkanPhysicalDevice;
    struct retro_hw_render_interface_vulkan _vulkanRenderInterface;
    os_unfair_lock _vulkanQueueLock;
    BOOL _hwSharedContext;

    /// Vulkan context negotiation interface provided by the core via
    /// SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE. The core keeps this
    /// struct alive for the lifetime of the loaded game; we just store
    /// the pointer. NULL when the core didn't provide one.
    const struct retro_hw_render_context_negotiation_interface_vulkan *_vulkanNegotiationInterface;
    /// YES when the core's create_device callback created the VkDevice.
    /// In that case the frontend must NOT call vkDestroyDevice — the
    /// core owns the device and will tear it down in destroy_device.
    BOOL _vulkanCoreOwnsDevice;
    /// YES when Vulkan context creation has been deferred until after
    /// retro_load_game returns (to allow the negotiation interface to arrive).
    BOOL _vulkanContextDeferred;
    /// YES when finalizing the deferred Vulkan context failed during this load
    /// (e.g. MoltenVK could not be loaded, or no VkDevice could be created).
    /// finalizeVulkanContextDeferred clears `_vulkanContextDeferred` before it
    /// tries, and the negotiation env call still returns true, so without this flag
    /// startWithROMPath would report a successful load with no Vulkan device and no
    /// context_reset. Reset at the start of every load.
    BOOL _vulkanContextSetupFailed;
    /// YES while we are synchronously inside the (non-blocking) core's
    /// retro_load_game. The negotiation interface arrives during the core's
    /// graphics-context Init, which runs inside retro_load_game; firing
    /// context_reset then would be re-entrant before the core finished assigning
    /// its global graphics-context pointer (PPSSPP's free context_reset() derefs
    /// Libretro::ctx → null deref crash). So we defer instead while this is set.
    BOOL _inRetroLoadGame;
    /// Set when context_reset was deferred during the re-entrant negotiation path;
    /// fired by fireDeferredVulkanContextResetIfNeeded once retro_load_game returns.
    BOOL _vulkanContextResetPending;
    /// Queue family index reported by the core's create_device callback
    /// (or 0 when the frontend created the device).
    uint32_t _vulkanQueueFamilyIndex;

    /// Private throwaway CAMetalLayer + the VkSurfaceKHR created from it, handed to
    /// the core's create_device. The libretro Vulkan contract (and PPSSPP in
    /// particular) require a NON-null VkSurfaceKHR: PPSSPP's create_device →
    /// VulkanContext::ReinitSurface → ChooseQueue queries it with the UNWRAPPED
    /// vkGetPhysicalDeviceSurfaceFormatsKHR (its own vkCreate*SurfaceKHR is hooked to
    /// return this stored surface, but the format query hits MoltenVK directly) —
    /// VK_NULL_HANDLE → MoltenVK derefs a null MVKSurface → crash. We render offscreen
    /// (the core's "swapchain" is faked → set_image → our copy pool; it never
    /// presents), so this surface exists only to satisfy queue/format negotiation.
    /// Both must outlive create_device (the core's vkDestroySurfaceKHR is a no-op and
    /// it may ReinitSurface again on resolution change), so we hold them to teardown.
    /// The layer is never attached to a view — MoltenVK freely mutates it.
    CAMetalLayer *_vulkanSurfaceLayer;
    VkSurfaceKHR _vulkanCoreSurface;

    // Per-frame Vulkan state set by the core callbacks
    VkSemaphore _vulkanSignalSemaphore;        // set by thin_vulkan_set_signal_semaphore
    VkImage _vulkanCurrentVkImage;             // set by thin_vulkan_set_image (VkImage only; no pNext copy)
    BOOL _vulkanHasCurrentImage;
    // Wait semaphores stored from thin_vulkan_set_image, consumed in the next vkQueueSubmit
    VkSemaphore _vulkanWaitSemaphores[8];
    VkPipelineStageFlags _vulkanWaitDstStageMask[8];
    uint32_t _vulkanWaitSemaphoreCount;
    BOOL _vulkanExtMetalObjectsEnabled;        // YES if VK_EXT_metal_objects was enabled at device creation
    // Pending command buffers from thin_vulkan_set_command_buffers, submitted during video_refresh
    // per libretro_vulkan.h: buffers must not be submitted until retro_video_refresh_t is called.
    VkCommandBuffer _vulkanPendingCmdBufs[64];
    uint32_t _vulkanPendingCmdBufCount;

    // Vulkan function pointers loaded from MoltenVK
    PFN_vkVoidFunction (*_vkGetInstanceProcAddr)(VkInstance instance, const char *pName);
    PFN_vkVoidFunction (*_vkGetDeviceProcAddr)(VkDevice device, const char *pName);
    VkResult (*_vkCreateInstance)(const void *pCreateInfo, const void *pAllocator, VkInstance *pInstance);
    void (*_vkDestroyInstance)(VkInstance instance, const void *pAllocator);
    VkResult (*_vkEnumeratePhysicalDevices)(VkInstance instance, uint32_t *pPhysicalDeviceCount, VkPhysicalDevice *pPhysicalDevices);
    VkResult (*_vkCreateDevice)(VkPhysicalDevice physicalDevice, const void *pCreateInfo, const void *pAllocator, VkDevice *pDevice);
    void (*_vkDestroyDevice)(VkDevice device, const void *pAllocator);
    void (*_vkGetDeviceQueue)(VkDevice device, uint32_t queueFamilyIndex, uint32_t queueIndex, VkQueue *pQueue);

    // Additional Vulkan functions for command submission and Metal interop
    PFN_vkQueueSubmit _vkQueueSubmit;
    VkResult (*_vkQueueWaitIdle)(VkQueue queue);
    PFN_vkEnumerateDeviceExtensionProperties _vkEnumerateDeviceExtensionProperties;
    // MoltenVK Metal interop: vkGetMTLTextureMVK(image, &mtlTexture) — deprecated but universally available
    void (*_vkGetMTLTextureMVK)(VkImage image, void **pMTLTexture);
    // VK_EXT_metal_objects: vkExportMetalObjectsEXT(device, &info) — preferred in MoltenVK >= 1.2
    // Return type is VkResult per spec; pMetalObjectsInfo uses void* to avoid needing
    // VkExportMetalObjectsInfoEXT from the bundled vulkan.h (v17 predates this extension).
    /// vkExportMetalObjectsEXT returns void (not VkResult) per the Vulkan spec.
    void (*_vkExportMetalObjectsEXT)(VkDevice device, void *pMetalObjectsInfo);

    // Triple-buffer synchronisation via per-frame fences.
    // Replaces the vkQueueWaitIdle full-queue stall with narrower per-submission waits.
    // All fences are created SIGNALED so the first wait_sync_index is a no-op.
    // _vulkanFrameIndex cycles 0→1→2→0; get_sync_index_mask returns 7 (all 3 slots valid).
    // The extra slot enables zero-copy: the core can render into slot N+1 while our
    // Metal presenter is still reading slot N, because slot N-1 is always fully retired.
    VkFence  _vulkanFrameFences[THIN_VULKAN_SYNC_SLOTS];
    /// YES once a slot's fence has been handed to a vkQueueSubmit that SUCCEEDED
    /// since the fence was last reset, i.e. it is guaranteed to signal eventually.
    /// Cleared right before the fence is reset for a new submit, so a submit that
    /// fails leaves it NO: that fence is reset and nothing will ever signal it, and
    /// every wait skips it rather than blocking forever. (A fence freshly created
    /// SIGNALED is left NO too; skipping the wait on it is harmless.) Written only
    /// under `_vulkanQueueLock`.
    BOOL     _vulkanFrameFenceArmed[THIN_VULKAN_SYNC_SLOTS];
    uint32_t _vulkanFrameIndex;
    // Fence lifecycle functions (use PFN_ typedefs for full type safety)
    PFN_vkCreateFence  _vkCreateFence;
    PFN_vkDestroyFence _vkDestroyFence;
    PFN_vkWaitForFences _vkWaitForFences;
    PFN_vkResetFences  _vkResetFences;
#endif

    @private
    // Serialization quirks bitmask
    uint64_t _serializationQuirks;

    // Disk control (v1 and v2)
    struct retro_disk_control_callback _diskControl;
    struct retro_disk_control_ext_callback _diskControlExt;
    BOOL _hasDiskControl;
    BOOL _midiInterfaceRequested;
    BOOL _hasDiskControlExt;

    // Pixel format
    enum retro_pixel_format _retroPixelFormat;

    // Geometry override
    struct retro_game_geometry _pendingGeometry;
    BOOL _hasPendingGeometry;

    // Message interface version supported
    unsigned _messageInterfaceVersion;

    // Rumble
    struct retro_rumble_interface _rumbleInterface;

    // Stable C-string pointer for RETRO_ENVIRONMENT_GET_USERNAME; retained for
    // the core's lifetime so the pointer remains valid after the callback returns.
    NSString *_usernameString;

    // Controller port info from RETRO_ENVIRONMENT_SET_CONTROLLER_INFO
    NSArray<NSArray<NSDictionary<NSString *, id> *> *> *_controllerPortInfo;
    // Current device type selected per port (default RETRO_DEVICE_JOYPAD = 1)
    unsigned _portDeviceTypes[THIN_MAX_PLAYERS];
    // One bit per (port, base device class) already named by the [INPUT-DIAG] poll log
    // (zeroed with the instance; one frontend serves one core instance).
    uint64_t _inputDiagLoggedDevices;

    // Core capability flags set via environment callbacks
    bool _coreSupportsNoGame;
    bool _coreSupportsAchievements;

    // Input descriptors from RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS
    NSArray<NSDictionary<NSString *, id> *> *_inputDescriptors;

    // Subsystem info from RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO
    NSArray<NSDictionary<NSString *, id> *> *_subsystemInfo;

    // Content info overrides from RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE
    NSArray<NSDictionary<NSString *, id> *> *_contentInfoOverrides;

    // Memory map descriptors from RETRO_ENVIRONMENT_SET_MEMORY_MAPS (env 36).
    // Stored as a deep copy so cheats/rcheevos can resolve emulated addresses.
    struct retro_memory_descriptor *_memoryMapDescriptors;
    unsigned _memoryMapCount;

    // Stable C-string storage for directory paths returned via environment callbacks.
    // Cores may cache the returned pointer, so we must keep the backing char* alive
    // for the entire core lifetime. Using strdup + free rather than NSString.UTF8String
    // which is tied to an autorelease pool.
    char *_systemDirCString;
    char *_saveDirCString;
    char *_coreAssetsDirCString;
    char *_libretroPathCString;

    // Software video buffer (used in ObjCBridgedCoreBridge / PVEmulatorCore mode)
    uint8_t *_videoBufferData;
    NSUInteger _videoBufferBytesPerRow;

    // Input state — joypad bitmask per player (bit N = RETRO_DEVICE_ID_JOYPAD_N)
    uint16_t _joypadState[THIN_MAX_PLAYERS];

    // Analog axis state per player: [player][index*2 + axis]
    // index 0 = left stick, 1 = right stick; axis 0 = X, 1 = Y
    int16_t _analogState[THIN_MAX_PLAYERS][THIN_MAX_ANALOG_AXES];

    // Keyboard state — indexed by retro_key enum (RETROK_*), max 512 keys
    bool _keyState[512];

    // Mouse state — relative deltas (cleared after read) and button bitmask
    int16_t _mouseRelX;
    int16_t _mouseRelY;
    uint32_t _mouseButtons; // bit N = RETRO_DEVICE_ID_MOUSE_* button N
    // Presses kept visible until the core has read them once: a touch tap sends
    // down+up in the same instant, which a once-per-frame reader would never see.
    uint32_t _mouseButtonsLatched;
    uint32_t _mouseButtonsReported; // latched bits read since the last poll

    // Pointer (touch) state — normalized coordinates and pressed flag
    int16_t _pointerX;
    int16_t _pointerY;
    bool _pointerPressed;

    // Light gun state — libretro screen-space coordinates and button flags (separate bools)
    // Coordinate range: -0x7FFF (top/left) .. +0x7FFF (bottom/right)
    int16_t _lightgunX;
    int16_t _lightgunY;
    bool _lightgunIsOffscreen;
    bool _lightgunTrigger;
    bool _lightgunReload;
    bool _lightgunAuxA;
    bool _lightgunAuxB;
    bool _lightgunStart;
    bool _lightgunSelect;

    // Pause flag — when YES, audio callbacks discard samples to prevent
    // stale audio from leaking through during the pause/resume transition.
    BOOL _audioPaused;

    // ---- Peripheral interfaces ----

    // Sensor (CoreMotion — accelerometer, gyroscope)
#if PV_HAS_COREMOTION
    CMMotionManager *_motionManager;
    BOOL _accelerometerActive;
    BOOL _gyroscopeActive;
#endif
    // Cached sensor readings (always present so get_sensor_input returns 0 on unsupported platforms)
    float _sensorAccelX, _sensorAccelY, _sensorAccelZ;
    float _sensorGyroX, _sensorGyroY, _sensorGyroZ;
    float _sensorIlluminance;

    // Camera (AVCaptureSession-backed)
    // @package visibility so static C callback functions can access via ->
    @package
    struct retro_camera_callback _cameraCallback;
    BOOL _hasCameraCallback;
#if PV_HAS_AVFOUNDATION
    AVCaptureSession *_cameraCaptureSession;
    AVCaptureVideoDataOutput *_cameraVideoOutput;
    uint32_t *_cameraFrameBuffer;   // XRGB8888 frame buffer for the core
    size_t _cameraBufferWidth;
    size_t _cameraBufferHeight;
    BOOL _cameraSessionRunning;
    dispatch_queue_t _cameraQueue;
#endif
    @private

    // Microphone (AudioUnit-backed)
    struct retro_microphone_interface _microphoneInterface;
    BOOL _hasMicrophoneInterface;

    // Location (CoreLocation)
#if PV_HAS_CORELOCATION
    CLLocationManager *_locationManager;
    BOOL _locationActive;
    double _lastLatitude, _lastLongitude;
    double _lastHorizAccuracy, _lastVertAccuracy;
    BOOL _locationUpdatedSinceLastRead;
#endif

    // LED (GameController light bar)
    // No persistent state needed — set_led_state maps directly to GCController.current

    // ---- Blocking-core thread support ----
    // Some cores (e.g. prboom) run their own game loop inside retro_load_game and
    // never return. We run them on a dedicated thread and use two semaphores to
    // hand-shake with runFrame: the core signals _blockingFrameReady after each
    // video_refresh call, then waits on _blockingCoreTick before advancing.
    // @package visibility so the static thin_video_refresh callback can access via ->
    @package
    BOOL _isBlockingCore;
    dispatch_semaphore_t _blockingFrameReady;  // core → frontend: frame available
    dispatch_semaphore_t _blockingCoreTick;    // frontend → core: run next tick
    /// Path handed to `retro_load_game`: the ROM, or the file extracted from it
    /// when it is an archive the core can't read. Held so `gameInfo.path` stays
    /// valid for cores that keep the pointer. `_romPath` stays the library file,
    /// which names the `.srm`.
    NSString *_contentPath;
    /// dylib path from `loadCoreAtPath:`, so a sibling `.info` can supply
    /// `supported_extensions` when the core reports an empty list.
    NSString *_loadedCorePath;
    @private
    struct retro_game_info _blockingGameInfo;  // persisted for core thread lifetime
    NSData *_blockingROMData;                  // keeps ROM data bytes alive on heap
    NSString *_blockingROMPath;                // keeps romPath NSString alive so .path ptr is valid
    NSThread *_blockingCoreThread;             // retained reference to blocking core thread
    /// YES between `-runFrame` signalling `_blockingCoreTick` and it observing
    /// the resulting `_blockingFrameReady`. The wait is bounded (see
    /// `kThinBlockingFrameWait`), so a slow frame makes `-runFrame` return and
    /// come back later; without this flag each retry would signal the tick
    /// again, banking counts that let the core run further and further ahead of
    /// the frames we actually consume. Emulation thread only.
    BOOL _blockingTickOutstanding;
    /// Set once `_blockingCoreThread` is observed finished, so the "core stopped
    /// producing frames" diagnostic is logged exactly once instead of per frame.
    BOOL _blockingCoreExitLogged;

    // Guard against double retro_deinit (dealloc can re-enter stopEmulation)
    BOOL _coreDeinited;

    // ---- Core-call serialization and off-main teardown (see -stopEmulation) ----
    /// Every call into the core (frame, save/load state, reset, SRAM flush,
    /// teardown) runs inside this gate, so no two run at once and none starts
    /// after teardown has begun.
    PVThinCoreCallGate *_coreCallGate;
    // Boot runs outside the frame gate. A resolved serialize symbol does not
    // imply that retro_load_game has created the console it dereferences.
    std::atomic<bool> _stateCallsReady;
    /// Signalled once by the teardown thread when it is done (cleanly or not).
    /// Created on the MAIN THREAD by -stopEmulation; nil until then.
    dispatch_semaphore_t _teardownDone;
    /// YES once -stopEmulation has handed the teardown to its thread. Main
    /// thread only (-stopEmulation and -startEmulation are @MainActor in Swift).
    BOOL _teardownStarted;
    /// Written by the teardown thread before it signals `_teardownDone`, read
    /// after the wait: YES when the core really was deinitialised. NO when the
    /// emulation loop never exited, in which case nothing was torn down.
    std::atomic<bool> _teardownCompletedCleanly;
    /// Set first thing in -dealloc: `self` can no longer be handed to another
    /// thread, so -stopEmulation tears down inline.
    BOOL _deallocating;
    /// The dylib being torn down, captured on main when the teardown starts.
    NSString *_teardownCorePath;
    /// Handoff state between the teardown thread and the main thread's wait,
    /// all guarded by `s_thinWedgedCoreLock`:
    /// - `_teardownThreadFinished`: the thread is done, so a main-thread
    ///   timeout and the thread agree on whether the dylib is left wedged.
    /// - `_coreTornDown`: `retro_deinit` has returned; our HW context (Vulkan
    ///   device/instance/MoltenVK, GL FBO) may be released.
    /// - `_mainGaveUpWaiting`: main timed out, so the thread releases the HW
    ///   context itself once the core is down.
    /// - `_hardwareReleaseClaimed`: whichever side runs that release claims it,
    ///   so it runs exactly once.
    BOOL _teardownThreadFinished;
    BOOL _coreTornDown;
    BOOL _mainGaveUpWaiting;
    BOOL _hardwareReleaseClaimed;

    // ---- Asynchronous boot (see -startEmulation) ----
    /// Retained for its lifetime so the boot thread object isn't collected while
    /// `startWithROMPath:` is still executing on it.
    NSThread *_bootThread;
    /// YES between `-startEmulation` spawning `_bootThread` and the boot
    /// completion running on the main thread. Read/written on the MAIN THREAD
    /// ONLY (`-startEmulation` and `-stopEmulation` are both `@MainActor` in
    /// Swift, and the completion hops to main before touching it), so it needs
    /// no lock.
    BOOL _bootInFlight;
    /// Set by `-stopEmulation` when teardown is requested while `_bootInFlight`.
    /// The boot completion performs the teardown instead — calling `retro_deinit`
    /// concurrently with an in-flight `retro_load_game` would crash inside the
    /// core. Main-thread only, same as `_bootInFlight`.
    BOOL _startAborted;

    // ---- Netpacket interface (env 78) ----
    struct retro_netpacket_callback *_netpacketCallback;
    /// A session is up on the Swift side. Written from any thread.
    std::atomic<bool> _netpacketSessionActive;
    /// The core has had `start` and not yet `stop`. Emulation thread only, or
    /// after the emulation loop has stopped.
    BOOL _netpacketCoreStarted;
    /// Clients the core's `connected` refused; their `disconnected` is not
    /// passed on, since the core never accepted them. Emulation thread only.
    NSMutableSet<NSNumber *> *_netpacketRefusedClients;
    /// Lifecycle events and packets for the core, guarded by `_netpacketQueueLock`.
    NSMutableArray<PVThinNetpacketEvent *> *_netpacketEvents;
    size_t _netpacketQueuedBytes;
    BOOL _netpacketOverflowLogged;
    os_unfair_lock _netpacketQueueLock;
}

/// Internal callback methods invoked by the static C trampolines.
- (void)_thinVideoRefresh:(const void *)data width:(unsigned)w height:(unsigned)h pitch:(size_t)pitch;
- (void)_thinAudioSample:(int16_t)left right:(int16_t)right;
- (size_t)_thinAudioSampleBatch:(const int16_t *)data frames:(size_t)frames;
- (void)_thinWriteAudio:(const void *)data bytes:(NSUInteger)bytes;
- (void)_thinRecordFramePace:(double)runSeconds;
- (void)_thinInputPoll;
- (int16_t)_thinInputStatePort:(unsigned)port device:(unsigned)dev index:(unsigned)idx id:(unsigned)bid;
- (void)_thinNetpacketSendWithFlags:(int)flags buf:(const void *)buf len:(size_t)len clientID:(uint16_t)clientID;
- (void)_thinNetpacketDeliverEvents;
- (void)_thinNetpacketRunFrame;
- (void)_thinNetpacketTeardown;
- (BOOL)handleEnvironmentCommand:(unsigned)cmd data:(void *)data;
- (void)_parseV1OptionDefinition:(const struct retro_core_option_definition *)def;
- (void)_parseCoreOptionsV2:(const struct retro_core_options_v2 *)opts;
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
- (uintptr_t)currentEmuFBO;
/// Returns the framebuffer the core should render into, resolving by calling
/// thread: emu thread → _emuFBO; the core's own render thread → a lazily-created
/// per-thread FBO wrapping the shared color texture. See implementation.
- (uintptr_t)hwFramebufferForCallingThread;
/// If the calling thread is NOT the emu thread and has no current EAGLContext,
/// lazily creates+makes-current a sharegroup context for it. No-op otherwise.
- (void)ensureGLContextCurrentOnCallingThread;
#endif

// Peripheral interface helpers
- (BOOL)_sensorSetState:(enum retro_sensor_action)action rate:(unsigned)rate port:(unsigned)port;
- (float)_sensorGetInput:(unsigned)sensorId port:(unsigned)port;
- (BOOL)_locationStart;
- (void)_locationStop;
- (BOOL)_locationGetPositionLat:(double *)lat lon:(double *)lon horizAccuracy:(double *)ha vertAccuracy:(double *)va;

// rcheevos session-state setter — declared here so the static rc_client
// load-callback (defined later in this translation unit) can dispatch to it
// without an "instance may not respond to selector" warning.
- (void)_pvthin_setAchievementsActive:(BOOL)active;

// rcheevos memory-read helper. Resolves a rcheevos virtual address through the
// libretro memory-map descriptors (env 36) when published, falling back to a
// flat read against `RETRO_MEMORY_SYSTEM_RAM` for cores that omit the map.
// Returns the number of bytes actually serviced from a real region. If 0,
// the trampoline must report failure to rcheevos so it doesn't evaluate
// achievements against junk memory (cheevos audit Section B.1).
- (uint32_t)_pvthin_readMemoryAt:(uint32_t)address
                            into:(uint8_t *)buffer
                          length:(uint32_t)length;
/// Builds the flat<->bus rc_libretro memory map for the loaded console.
- (void)_pvthin_buildRcheevosMemoryRegionsForConsole:(uint32_t)consoleID;

// Deliver an unlock to achievementTriggeredBlock, or — when it isn't wired yet —
// enqueue it for the custom setter to drain (cheevos audit Section F.1).
- (void)_pvthin_deliverOrEnqueueUnlockWithID:(uint32_t)achievementID
                                     title:(NSString *)title
                                      desc:(NSString *)desc
                                    points:(uint32_t)points
                                  badgeURL:(nullable NSURL *)badgeURL
                                  hardcore:(BOOL)hardcore;

@end

// ---------------------------------------------------------------------------
// MARK: - Core-call gate and teardown budgets
// ---------------------------------------------------------------------------

/// How long the emulation thread waits for the core-call gate before skipping
/// the frame. The gate is only contended while a save/load state or a reset
/// runs on another thread; skipping keeps the loop from parking inside
/// `@synchronized(self)` (which the main thread can need) for that whole call.
static const NSTimeInterval kThinCoreGateFrameWait = 0.008;
/// Gate budget for a save/load state or reset issued from the MAIN thread. The
/// emulation thread holds the gate for one frame, and a frame can wait on main,
/// so this must be short; the call fails rather than wedging main.
static const NSTimeInterval kThinCoreGateMainThreadWait = 0.5;
/// Gate budget for the same calls from any other thread (the save-state
/// completion handlers run on a global queue).
static const NSTimeInterval kThinCoreGateOffMainThreadWait = 5.0;

/// Longest the MAIN thread waits in `-stopEmulation` for the teardown thread
/// while the app is active (plain quit / Save & Quit from the pause menu).
/// Past this, the core is leaked rather than letting a core that hangs in
/// `retro_deinit` (flycast, waiting on its own mutex) get the app killed.
static const NSTimeInterval kThinTeardownMainWaitForeground = 3.0;
/// The same wait when the app is not active — chiefly `willTerminate`, where
/// FrontBoard allows 5 s for EVERYTHING before 0x8BADF00D ("Failed to
/// terminate gracefully after 5.0s").
static const NSTimeInterval kThinTeardownMainWaitBackground = 1.5;
/// How long the teardown thread waits for the emulation loop to finish its
/// last frame. Off main, so generous. If the loop never exits the core is
/// left alone: tearing it down under a live `retro_run` would crash.
static const NSTimeInterval kThinTeardownLoopJoinWait = 10.0;
/// Boot and teardown can enter deep core and graphics-driver call stacks.
static const NSUInteger kThinLifecycleThreadStackSize = 2 * 1024 * 1024;

/// `NSError` code for a core dylib whose previous session is still tearing down.
static const NSInteger kThinErrorCodeCoreStillTearingDown = 20;

/// Gate budget for the calling thread (see the two constants above).
static inline NSTimeInterval thin_core_gate_wait_for_calling_thread(void) {
    return NSThread.isMainThread ? kThinCoreGateMainThreadWait : kThinCoreGateOffMainThreadWait;
}

/// Core dylib paths whose teardown did not finish: the main thread gave up
/// waiting, or the emulation loop never exited. `dlopen` returns the same image
/// for the same path, so loading one of these again would re-enter a core that
/// is still (or forever) inside its own teardown. Guarded by
/// `s_thinWedgedCoreLock`; a path leaves the set when its teardown finishes.
static os_unfair_lock s_thinWedgedCoreLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *s_thinWedgedCorePaths;

static BOOL thin_core_path_is_wedged(NSString *path) {
    if (path.length == 0) return NO;
    os_unfair_lock_lock(&s_thinWedgedCoreLock);
    const BOOL wedged = [s_thinWedgedCorePaths containsObject:path];
    os_unfair_lock_unlock(&s_thinWedgedCoreLock);
    return wedged;
}

/// Must be called with `s_thinWedgedCoreLock` held.
static void thin_set_core_path_wedged_locked(NSString *path, BOOL wedged) {
    if (path.length == 0) return;
    if (wedged) {
        if (!s_thinWedgedCorePaths) {
            s_thinWedgedCorePaths = [NSMutableSet set];
        }
        [s_thinWedgedCorePaths addObject:path];
    } else {
        [s_thinWedgedCorePaths removeObject:path];
    }
}

// ---------------------------------------------------------------------------
// MARK: - Thread-local current-instance pointer (for static C callbacks)
// ---------------------------------------------------------------------------

/// Thread-local reference to the currently-executing ThinFrontend instance.
/// Using __thread avoids the need for locks around C callback dispatch since
/// each emulation thread has exactly one frontend.
/// Note: __thread TLS cannot use __weak (non-trivial ownership), so we use
/// __unsafe_unretained. This is safe because the frontend instance outlives
/// its emulation thread — the instance is retained by the view controller.
static __thread __unsafe_unretained PVThinLibretroFrontend *_thinCurrentTLS = nil;

/// Non-thread-local fallback to the active frontend instance.
///
/// `_thinCurrentTLS` is `__thread`, so it is only non-nil on the emulation
/// thread that set it. Cores that spawn their OWN render thread (e.g. PPSSPP on
/// GLES) call the HW-render callbacks from that foreign thread, where
/// `_thinCurrentTLS` is nil — the callbacks would otherwise no-op and the core
/// would get framebuffer 0 / NULL proc addresses → black screen or boot hang.
///
/// Set alongside `_thinCurrentTLS = self` when emulation starts and cleared on
/// teardown. Only ONE core ever runs at a time in this process, so a single
/// global is sufficient and unambiguous. The HW callbacks resolve the instance
/// as `_thinCurrentTLS ?: s_thinHWActive` — TLS still wins on the emu thread (so
/// nothing about the existing path changes), and the global rescues foreign
/// render threads.
static __unsafe_unretained PVThinLibretroFrontend *s_thinHWActive = nil;

// ---------------------------------------------------------------------------
// MARK: - Static C callbacks (bridge → ObjC instance)
// ---------------------------------------------------------------------------

static void thin_video_refresh(const void *data, unsigned width, unsigned height, size_t pitch) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    [self _thinVideoRefresh:data width:width height:height pitch:pitch];
    // Blocking-core hand-shake: signal frame ready, then stall until frontend
    // says to advance. This yields the core thread back to runFrame.
    if (self->_isBlockingCore) {
        dispatch_semaphore_signal(self->_blockingFrameReady);
        dispatch_semaphore_wait(self->_blockingCoreTick, DISPATCH_TIME_FOREVER);
    }
}

static void thin_audio_sample(int16_t left, int16_t right) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    [self _thinAudioSample:left right:right];
}

static size_t thin_audio_sample_batch(const int16_t *data, size_t frames) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return 0;
    return [self _thinAudioSampleBatch:data frames:frames];
}

static void thin_input_poll(void) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    [self _thinInputPoll];
}

static int16_t thin_input_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return 0;
    return [self _thinInputStatePort:port device:device index:index id:id];
}

// ---------------------------------------------------------------------------
// MARK: - Netpacket static C callbacks (env 78)
// ---------------------------------------------------------------------------

/// Called by the core to send a packet to a peer or broadcast.
/// Forwards to the Swift transport via the netpacketSendBlock.
static void thin_netpacket_send(int flags, const void *buf, size_t len, uint16_t client_id) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    [self _thinNetpacketSendWithFlags:flags buf:buf len:len clientID:client_id];
}

/// Called by the core, mid-frame, to take packets now rather than at the next
/// frame. Delivers everything queued, which may include `stop`.
static void thin_netpacket_poll_receive(void) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    [self _thinNetpacketDeliverEvents];
}

/// Most recent core error line that hints at a missing system/BIOS file.
/// Cleared on each load attempt, captured by `thin_core_log` so
/// `startWithROMPath:error:` can include the hint in its NSError when
/// `retro_load_game` returns false.
static char s_lastBiosHint[512] = {0};

/// Most recent core error line of ANY kind. `s_lastBiosHint` only matches the
/// BIOS/system-file heuristic, so failures that name a different cause — e.g.
/// mame2003-plus's "Game driver not found for <name>!" or "Content path is not
/// valid", the only error exits in its `retro_load_game` — were logged but never
/// surfaced, leaving the user with a bare "retro_load_game failed". Keep this as
/// the fallback so every core-reported failure reaches the dialog.
static char s_lastCoreError[512] = {0};

/// Copy `msg` into `dst`, NUL-terminating and trimming trailing newlines so the
/// text is fit for display in an alert.
static void thin_capture_core_error(char *dst, size_t dstSize, const char *msg) {
    strncpy(dst, msg, dstSize - 1);
    dst[dstSize - 1] = '\0';
    size_t len = strlen(dst);
    while (len > 0 && (dst[len - 1] == '\n' || dst[len - 1] == '\r')) {
        dst[--len] = '\0';
    }
}

/// libretro logging bridge.
static void thin_core_log(enum retro_log_level level, const char *fmt, ...) {
    // Throttle repeated error messages (e.g. Z_Malloc failure loops)
    static char s_lastErrorMsg[256] = {0};
    static int  s_lastErrorRepeat = 0;
    static uint64_t s_lastErrorTime = 0;

    va_list args;
    va_start(args, fmt);
    char buf[2048];
    vsnprintf(buf, sizeof(buf), fmt, args);
    va_end(args);

    if (level == RETRO_LOG_ERROR) {
        // Capture BEFORE the throttle below, which early-returns on a repeat
        // within 2s — a core that emits its fatal line twice would otherwise
        // never have it recorded.
        thin_capture_core_error(s_lastCoreError, sizeof(s_lastCoreError), buf);

        uint64_t now = (uint64_t)(CACurrentMediaTime() * 1000); // ms
        if (strncmp(buf, s_lastErrorMsg, sizeof(s_lastErrorMsg) - 1) == 0
            && (now - s_lastErrorTime) < 2000) {
            s_lastErrorRepeat++;
            if (s_lastErrorRepeat == 5) {
                ELOG(@"[Core] (repeated %d times, suppressing further)", s_lastErrorRepeat);
            }
            s_lastErrorTime = now;
            return; // Suppress repeated identical errors within 2s
        }
        // New error or enough time passed — reset counter
        if (s_lastErrorRepeat > 5) {
            ELOG(@"[Core] (previous error repeated %d total times)", s_lastErrorRepeat);
        }
        strncpy(s_lastErrorMsg, buf, sizeof(s_lastErrorMsg) - 1);
        s_lastErrorRepeat = 1;
        s_lastErrorTime = now;

        // Capture the most recent BIOS / system-file hint so
        // startWithROMPath:error: can include it in the surfaced NSError.
        // Trim trailing newline for cleaner display.
        if (strstr(buf, "BIOS") || strstr(buf, "bios")
            || strstr(buf, "Cannot open") || strstr(buf, "system file")) {
            thin_capture_core_error(s_lastBiosHint, sizeof(s_lastBiosHint), buf);
        }
    }

    NSString *msg = [NSString stringWithUTF8String:buf];
    switch (level) {
        case RETRO_LOG_DEBUG: DLOG(@"[Core] %@", msg); break;
        case RETRO_LOG_INFO:  ILOG(@"[Core] %@", msg); break;
        case RETRO_LOG_WARN:  WLOG(@"[Core] %@", msg); break;
        case RETRO_LOG_ERROR: ELOG(@"[Core] %@", msg); break;
        default: ILOG(@"[Core] %@", msg); break;
    }
}

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
/// hw_get_current_framebuffer — called from the core to get the FBO to render into.
///
/// May be invoked from the emulation thread (non-threaded cores: TLS hit) OR from
/// the core's own render thread (threaded cores: TLS is nil, rescued by the global
/// fallback). The ObjC helper -hwFramebufferForCallingThread handles both: on the
/// emu thread it returns the existing _emuFBO; on a foreign thread it lazily makes
/// a sharegroup context current and returns a per-thread FBO wrapping the shared
/// color texture.
static uintptr_t thin_hw_get_current_framebuffer(void) {
    PVThinLibretroFrontend *self = _thinCurrentTLS ?: s_thinHWActive;
    if (!self) return 0;
    return [self hwFramebufferForCallingThread];
}
#endif

/// hw_get_proc_address — called from the core to resolve GL/Vulkan symbols.
/// Uses the global fallback so threaded cores (whose render thread has no TLS)
/// still resolve symbols. For the GLES path we ALSO ensure the calling thread has
/// a current GL context before resolving, so a core that resolves+calls GL on its
/// own render thread sees a valid context.
static retro_proc_address_t thin_hw_get_proc_address(const char *sym) {
    PVThinLibretroFrontend *self = _thinCurrentTLS ?: s_thinHWActive;
#if HAVE_VULKAN
    if (self && self->_hwRenderCallback.context_type == RETRO_HW_CONTEXT_VULKAN) {
        // For Vulkan cores, resolve through the Vulkan function pointers
        if (self->_vkGetDeviceProcAddr && self->_vulkanDevice) {
            PFN_vkVoidFunction fn = self->_vkGetDeviceProcAddr(self->_vulkanDevice, sym);
            if (fn) return (retro_proc_address_t)fn;
        }
        if (self->_vkGetInstanceProcAddr && self->_vulkanInstance) {
            PFN_vkVoidFunction fn = self->_vkGetInstanceProcAddr(self->_vulkanInstance, sym);
            if (fn) return (retro_proc_address_t)fn;
        }
        if (self->_vkGetInstanceProcAddr) {
            PFN_vkVoidFunction fn = self->_vkGetInstanceProcAddr(NULL, sym);
            if (fn) return (retro_proc_address_t)fn;
        }
        DLOG(@"ThinFrontend: Vulkan symbol not found: %s", sym);
        return NULL;
    }
#endif
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    // GLES path: a core may resolve a symbol on its own render thread and call it
    // immediately. Ensure that thread has a current sharegroup context first, so
    // the resolved GL function operates on a valid context. No-op on the emu thread
    // (it already holds _glContext) and for non-GL cores (no _hwRenderRequested).
    if (self) {
        [self ensureGLContextCurrentOnCallingThread];
    }
#endif
    (void)self;
    return (retro_proc_address_t)dlsym(RTLD_DEFAULT, sym);
}

// ---------------------------------------------------------------------------
// MARK: - Vulkan callback stubs (thin frontend)
// ---------------------------------------------------------------------------

#if HAVE_VULKAN

static PVThinLibretroFrontend *thin_vulkan_bridge(void *handle) {
    return (__bridge PVThinLibretroFrontend *)handle;
}

static void thin_vulkan_set_image(void *handle, const struct retro_vulkan_image *image,
                                  uint32_t num_semaphores, const VkSemaphore *semaphores,
                                  uint32_t src_queue_family) {
    (void)src_queue_family;
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    if (!bridge || !image) return;
    // Serialize writes with submitVulkanCommandBuffers, which reads/clears these
    // fields under _vulkanQueueLock. Without the lock here, concurrent reads in the
    // submit path can race against these writes (data race).
    os_unfair_lock_lock(&bridge->_vulkanQueueLock);
    // Store only the VkImage handle — copying retro_vulkan_image by value is unsafe
    // because the pNext chain cannot be deep-copied and the pointer is only valid
    // until retro_video_refresh_t returns.
    bridge->_vulkanCurrentVkImage = image->create_info.image;
    bridge->_vulkanHasCurrentImage = YES;
    // First-3-frames-only breadcrumb: record the VkImage extent the core
    // is handing us. If iPad/flycast hands us an extent that exceeds the
    // bridge's IOSurface-backed CAMetalLayer drawable, the next
    // vkQueueSubmit can page-fault on the implicit copy/blit. Frequent
    // enough at boot to capture in Console.app, gated past frame 3 so it
    // doesn't drown the running log.
    static uint32_t _vkSetImageCount = 0;
    if (_vkSetImageCount++ < 3) {
        // Note: `image->create_info` is `VkImageViewCreateInfo`, NOT
        // `VkImageCreateInfo` — it carries the view's format / viewType /
        // subresourceRange, not the underlying image's extent. Log what
        // we have; for actual extent we'd need MoltenVK's getMTLTexture
        // path (which `notifyRenderDelegateOfVulkanFrame` already logs).
        ILOG(@"ThinFrontend: thin_vulkan_set_image #%u VkImage=%p view_format=%d viewType=%d "
             @"aspect=0x%x baseMip=%u mipCount=%u baseLayer=%u layerCount=%u "
             @"layout=%d wait_sems=%u src_qfam=%u",
             _vkSetImageCount,
             (void *)image->create_info.image,
             (int)image->create_info.format,
             (int)image->create_info.viewType,
             image->create_info.subresourceRange.aspectMask,
             image->create_info.subresourceRange.baseMipLevel,
             image->create_info.subresourceRange.levelCount,
             image->create_info.subresourceRange.baseArrayLayer,
             image->create_info.subresourceRange.layerCount,
             (int)image->image_layout,
             num_semaphores,
             src_queue_family);
    }
    // Store wait semaphores for use as pWaitSemaphores in async-compute path.
    // Cap at 8; the libretro Vulkan interface rarely provides more than 1.
    // Note: these are NOT used in set_command_buffers mode (libretro_vulkan.h spec).
    bridge->_vulkanWaitSemaphoreCount = 0;
    uint32_t storableCount = (num_semaphores < 8) ? num_semaphores : 8;
    for (uint32_t i = 0; i < storableCount; i++) {
        bridge->_vulkanWaitSemaphores[i]   = semaphores[i];
        bridge->_vulkanWaitDstStageMask[i] = VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
    }
    bridge->_vulkanWaitSemaphoreCount = storableCount;
    os_unfair_lock_unlock(&bridge->_vulkanQueueLock);
    // Do NOT notify the render delegate here — some cores call set_image before
    // set_command_buffers, so the VkImage may not yet have been rendered into.
    // Notification is deferred to submitVulkanCommandBuffers (after vkQueueSubmit).
}

static uint32_t thin_vulkan_get_sync_index(void *handle) {
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    // Return the current frame slot so the core knows which buffer to write into.
    // _vulkanFrameIndex cycles 0→1→2→0 each frame (triple-buffer).
    return bridge ? bridge->_vulkanFrameIndex : 0;
}

static uint32_t thin_vulkan_get_sync_index_mask(void *handle) {
    (void)handle;
    // Bitmask of valid sync indices: 7 = 0b111 → slots 0, 1, 2 (triple-buffer).
    return (1u << THIN_VULKAN_SYNC_SLOTS) - 1;
}

static void thin_vulkan_set_command_buffers(void *handle, uint32_t num_cmd,
                                            const VkCommandBuffer *cmd) {
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    if (!bridge || !cmd || num_cmd == 0) return;
    // Per libretro_vulkan.h, command buffers must not be submitted until
    // retro_video_refresh_t is called. Store them for deferred submission.
    // Protect with _vulkanQueueLock: the Vulkan interface allows callbacks from
    // any thread, and _thinVideoRefresh reads these fields on the emu thread.
    uint32_t count = (num_cmd < 64) ? num_cmd : 64;
    os_unfair_lock_lock(&bridge->_vulkanQueueLock);
    memcpy(bridge->_vulkanPendingCmdBufs, cmd, count * sizeof(VkCommandBuffer));
    bridge->_vulkanPendingCmdBufCount = count;
    os_unfair_lock_unlock(&bridge->_vulkanQueueLock);
    static uint32_t _vkSetCmdBufCount = 0;
    if (_vkSetCmdBufCount++ < 5) {
        ILOG(@"[VK] set_command_buffers #%u num_cmd=%u (stored=%u) thread=%@",
             _vkSetCmdBufCount, num_cmd, count,
             [NSThread isMainThread] ? @"MAIN(!)" : @"other");
    }
}

/// Bounded wait on one per-slot frame fence, capped at kThinVulkanFenceTimeoutNs so
/// it can never block forever, even when the caller holds `_vulkanQueueLock` (the
/// post-submit waits do; wait_sync_index does not). vkWaitForFences needs no
/// external synchronization; only vkResetFences does, and the submit paths reset
/// under the lock. Returns YES only if the fence signaled. On timeout or error it
/// logs and returns NO, so the caller moves on instead of wedging its thread.
static BOOL thin_vulkan_wait_frame_fence(VkDevice device, PFN_vkWaitForFences waitForFences,
                                         VkFence fence, uint32_t slot, const char *site) {
    VkResult result = waitForFences(device, 1, &fence, VK_TRUE, kThinVulkanFenceTimeoutNs);
    if (result == VK_SUCCESS) {
        return YES;
    }
    if (result == VK_TIMEOUT) {
        ELOG(@"ThinFrontend: %s: frame fence (slot %u) still unsignaled after %.1fs — "
             @"GPU hung or device lost; continuing without it",
             site, slot, (double)kThinVulkanFenceTimeoutNs / NSEC_PER_SEC);
    } else {
        ELOG(@"ThinFrontend: %s: vkWaitForFences (slot %u) failed (result=%d)",
             site, slot, (int)result);
    }
    return NO;
}

/// Returns the fence to attach to this slot's vkQueueSubmit, reset and ready, or
/// VK_NULL_HANDLE if the submit must go without one. Must be called with
/// `_vulkanQueueLock` held, right before the submit, which must then set
/// `_vulkanFrameFenceArmed[slot]` only if it succeeds.
///
/// `*outSlotBusy` is set to YES when fences exist but this slot's previous
/// submission is still in flight (its earlier bounded wait timed out). Resetting a
/// fence that pending work still owns is invalid, so it stays armed for that work
/// and this frame's submit goes without a fence. The caller must then neither wait
/// on the queue nor present the frame.
static VkFence thin_vulkan_prepare_frame_fence_locked(PVThinLibretroFrontend *bridge,
                                                      uint32_t slot, BOOL *outSlotBusy) {
    *outSlotBusy = NO;
    VkDevice device = bridge->_vulkanDevice;
    if (!bridge->_vulkanFrameFences[0] || !bridge->_vkResetFences ||
        !bridge->_vkWaitForFences || !device) {
        return VK_NULL_HANDLE;
    }
    VkFence fence = bridge->_vulkanFrameFences[slot];
    if (bridge->_vulkanFrameFenceArmed[slot]) {
        // Non-blocking status query: safe to issue under the lock.
        VkResult status = bridge->_vkWaitForFences(device, 1, &fence, VK_TRUE,
                                                   kThinVulkanFencePollTimeoutNs);
        if (status == VK_TIMEOUT) {
            ELOG(@"ThinFrontend: frame fence (slot %u) still in flight from an earlier "
                 @"timed-out submit — submitting this frame without a fence and dropping it",
                 slot);
            *outSlotBusy = YES;
            return VK_NULL_HANDLE;
        }
    }
    bridge->_vulkanFrameFenceArmed[slot] = NO;
    bridge->_vkResetFences(device, 1, &fence);
    return fence;
}

static void thin_vulkan_wait_sync_index(void *handle) {
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    if (!bridge) return;
    // Wait for the previous submission on this slot to complete so the core can safely
    // reuse its per-frame resources (command pools, descriptor sets, etc.).
    // Prefer the per-frame fence (narrower than vkQueueWaitIdle which stalls the entire queue).
    //
    // Snapshot the slot under the lock but wait OUTSIDE it. PPSSPP calls this from its
    // hooked vkAcquireNextImageKHR, and its hooked vkQueueSubmit/vkQueueWaitIdle take
    // lock_queue (this same lock), so holding it across a GPU wait stalls the core's
    // own submissions — permanently, if the fence never signals.
    os_unfair_lock_lock(&bridge->_vulkanQueueLock);
    const uint32_t slot = bridge->_vulkanFrameIndex;
    VkFence fence = bridge->_vulkanFrameFences[slot];
    VkDevice device = bridge->_vulkanDevice;
    PFN_vkWaitForFences waitForFences = bridge->_vkWaitForFences;
    if (!fence || !waitForFences || !device) {
        // Fallback: full-queue stall when fences are unavailable. The queue needs
        // external synchronization, so this one stays under the lock.
        if (bridge->_vkQueueWaitIdle && bridge->_vulkanQueue) {
            bridge->_vkQueueWaitIdle(bridge->_vulkanQueue);
        }
        os_unfair_lock_unlock(&bridge->_vulkanQueueLock);
        return;
    }
    const BOOL armed = bridge->_vulkanFrameFenceArmed[slot];
    os_unfair_lock_unlock(&bridge->_vulkanQueueLock);

    // Not armed = no successful submit since the fence was last reset (it was created
    // signaled, or its submit failed and left it reset). Nothing will ever signal a
    // reset fence, so waiting on it would hang forever.
    if (!armed) return;
    thin_vulkan_wait_frame_fence(device, waitForFences, fence, slot, "wait_sync_index");
}

static void thin_vulkan_lock_queue(void *handle) {
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    if (!bridge) return;
    os_unfair_lock_lock(&bridge->_vulkanQueueLock);
}

static void thin_vulkan_unlock_queue(void *handle) {
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    if (!bridge) return;
    os_unfair_lock_unlock(&bridge->_vulkanQueueLock);
}

static void thin_vulkan_set_signal_semaphore(void *handle, VkSemaphore semaphore) {
    PVThinLibretroFrontend *bridge = thin_vulkan_bridge(handle);
    if (!bridge) return;
    // Serialize with submitVulkanCommandBuffers which reads/clears _vulkanSignalSemaphore
    // under _vulkanQueueLock.
    os_unfair_lock_lock(&bridge->_vulkanQueueLock);
    bridge->_vulkanSignalSemaphore = semaphore;
    os_unfair_lock_unlock(&bridge->_vulkanQueueLock);
}

/// Logging wrapper around vkGetDeviceProcAddr so we can see which function
/// the core resolves to NULL (causing a crash when called).
static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL
thin_vulkan_get_device_proc_addr(VkDevice device, const char *pName) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self || !self->_vkGetDeviceProcAddr) return NULL;
    PFN_vkVoidFunction fn = self->_vkGetDeviceProcAddr(device, pName);
    if (!fn) {
        WLOG(@"ThinFrontend: vkGetDeviceProcAddr(\"%s\") → NULL", pName);
    }
    return fn;
}

/// Logging wrapper around vkGetInstanceProcAddr.
static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL
thin_vulkan_get_instance_proc_addr(VkInstance instance, const char *pName) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self || !self->_vkGetInstanceProcAddr) return NULL;
    PFN_vkVoidFunction fn = self->_vkGetInstanceProcAddr(instance, pName);
    if (!fn) {
        WLOG(@"ThinFrontend: vkGetInstanceProcAddr(\"%s\") → NULL", pName);
    }
    return fn;
}

#endif // HAVE_VULKAN

// ---------------------------------------------------------------------------
// MARK: - Camera capture delegate (AVCaptureVideoDataOutputSampleBufferDelegate)
// ---------------------------------------------------------------------------

#if PV_HAS_AVFOUNDATION
@interface PVThinCameraDelegate : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (assign) uint32_t *frameBuffer;
@property (assign) size_t targetWidth;
@property (assign) size_t targetHeight;
@end

@implementation PVThinCameraDelegate

- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    @autoreleasepool {
        if (!self.frameBuffer || self.targetWidth == 0 || self.targetHeight == 0)
            return;

        CVImageBufferRef imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
        if (!imageBuffer) return;

        CVPixelBufferLockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);

        size_t sourceWidth = CVPixelBufferGetWidth(imageBuffer);
        size_t sourceHeight = CVPixelBufferGetHeight(imageBuffer);
        void *baseAddr = CVPixelBufferGetBaseAddress(imageBuffer);
        size_t srcBytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer);

        if (!baseAddr || sourceWidth == 0 || sourceHeight == 0) {
            CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
            return;
        }

#if PV_HAS_ACCELERATE
        // Source is BGRA, convert to XRGB8888 (ARGB) and scale to target size.
        // vImage_Buffer field order is data, height, width, rowBytes (C++ requires consistent init order).
        vImage_Buffer srcBuf = {};
        srcBuf.data = baseAddr;
        srcBuf.height = (vImagePixelCount)sourceHeight;
        srcBuf.width = (vImagePixelCount)sourceWidth;
        srcBuf.rowBytes = srcBytesPerRow;

        // Allocate a temporary buffer for BGRA->ARGB permuted full-size image
        size_t intermediateRowBytes = sourceWidth * 4;
        void *intermediateData = malloc(intermediateRowBytes * sourceHeight);
        if (!intermediateData) {
            CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
            return;
        }

        vImage_Buffer intermediateBuf = {};
        intermediateBuf.data = intermediateData;
        intermediateBuf.height = (vImagePixelCount)sourceHeight;
        intermediateBuf.width = (vImagePixelCount)sourceWidth;
        intermediateBuf.rowBytes = intermediateRowBytes;

        // BGRA -> ARGB (which is XRGB8888 in libretro convention: xx RR GG BB)
        uint8_t permuteMap[4] = {3, 2, 1, 0}; // BGRA -> ARGB
        vImage_Error err = vImagePermuteChannels_ARGB8888(&srcBuf, &intermediateBuf, permuteMap, kvImageNoFlags);
        if (err != kvImageNoError) {
            free(intermediateData);
            CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
            return;
        }

        // Scale to target dimensions
        vImage_Buffer dstBuf = {};
        dstBuf.data = self.frameBuffer;
        dstBuf.height = (vImagePixelCount)self.targetHeight;
        dstBuf.width = (vImagePixelCount)self.targetWidth;
        dstBuf.rowBytes = (size_t)self.targetWidth * 4;

        err = vImageScale_ARGB8888(&intermediateBuf, &dstBuf, NULL, kvImageHighQualityResampling);
        free(intermediateData);
#else
        // Without Accelerate, do a simple nearest-neighbor copy with BGRA->XRGB conversion
        uint8_t *src = (uint8_t *)baseAddr;
        uint32_t *dst = self.frameBuffer;
        for (size_t y = 0; y < self.targetHeight && y < sourceHeight; y++) {
            uint8_t *srcRow = src + y * srcBytesPerRow;
            for (size_t x = 0; x < self.targetWidth && x < sourceWidth; x++) {
                uint8_t b = srcRow[x * 4 + 0];
                uint8_t g = srcRow[x * 4 + 1];
                uint8_t r = srcRow[x * 4 + 2];
                dst[y * self.targetWidth + x] = (0xFF << 24) | (r << 16) | (g << 8) | b;
            }
        }
#endif

        CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
    }
}

@end

static PVThinCameraDelegate *s_cameraDelegate = nil;
#endif

// ---------------------------------------------------------------------------
// MARK: - Peripheral interface C callbacks (sensor, camera, location, LED)
// ---------------------------------------------------------------------------

#pragma mark Sensor interface

static bool thin_sensor_set_state(unsigned port, enum retro_sensor_action action, unsigned rate) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return false;
    return [self _sensorSetState:action rate:rate port:port];
}

static float thin_sensor_get_input(unsigned port, unsigned sensor_id) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return 0.0f;
    return [self _sensorGetInput:sensor_id port:port];
}

#pragma mark Camera interface (AVFoundation)

static bool thin_camera_start(void) {
#if PV_HAS_AVFOUNDATION
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return false;

    if (self->_cameraSessionRunning) return true;

    if (!self->_cameraCaptureSession) {
        // Set up AVCaptureSession
        self->_cameraCaptureSession = [[AVCaptureSession alloc] init];
        self->_cameraQueue = dispatch_queue_create("com.provenance.thinCamera", DISPATCH_QUEUE_SERIAL);

        // Select camera device (prefer front camera for Game Boy Camera etc.)
        AVCaptureDevice *device = nil;
#if TARGET_OS_IOS
        AVCaptureDeviceDiscoverySession *discovery = [AVCaptureDeviceDiscoverySession
            discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
            mediaType:AVMediaTypeVideo
            position:AVCaptureDevicePositionFront];
        device = discovery.devices.firstObject;
        if (!device) {
            // Fallback to rear camera
            discovery = [AVCaptureDeviceDiscoverySession
                discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
                mediaType:AVMediaTypeVideo
                position:AVCaptureDevicePositionBack];
            device = discovery.devices.firstObject;
        }
#else
        // macOS / other: use default video device
        device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
#endif
        if (!device) {
            ELOG(@"ThinFrontend: no camera device found");
            self->_cameraCaptureSession = nil;
            return false;
        }

        NSError *error = nil;
        AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
        if (!input || error) {
            ELOG(@"ThinFrontend: camera input error: %@", error.localizedDescription);
            self->_cameraCaptureSession = nil;
            return false;
        }

        if ([self->_cameraCaptureSession canAddInput:input]) {
            [self->_cameraCaptureSession addInput:input];
        }

        self->_cameraVideoOutput = [[AVCaptureVideoDataOutput alloc] init];
        self->_cameraVideoOutput.videoSettings = @{
            (NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)
        };
        self->_cameraVideoOutput.alwaysDiscardsLateVideoFrames = YES;

        if (!s_cameraDelegate) {
            s_cameraDelegate = [[PVThinCameraDelegate alloc] init];
        }
        [self->_cameraVideoOutput setSampleBufferDelegate:s_cameraDelegate queue:self->_cameraQueue];

        if ([self->_cameraCaptureSession canAddOutput:self->_cameraVideoOutput]) {
            [self->_cameraCaptureSession addOutput:self->_cameraVideoOutput];
        }

        // Allocate frame buffer at the resolution the core requested
        unsigned w = self->_cameraCallback.width ?: 160;
        unsigned h = self->_cameraCallback.height ?: 120;
        self->_cameraBufferWidth = w;
        self->_cameraBufferHeight = h;
        self->_cameraFrameBuffer = (uint32_t *)calloc(w * h, sizeof(uint32_t));
        if (!self->_cameraFrameBuffer) {
            ELOG(@"ThinFrontend: failed to allocate camera frame buffer");
            self->_cameraCaptureSession = nil;
            return false;
        }

        s_cameraDelegate.frameBuffer = self->_cameraFrameBuffer;
        s_cameraDelegate.targetWidth = w;
        s_cameraDelegate.targetHeight = h;
    }

    // Start the capture session on a background queue
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [self->_cameraCaptureSession startRunning];
    });
    self->_cameraSessionRunning = YES;
    ILOG(@"ThinFrontend: camera started (%zux%zu)", self->_cameraBufferWidth, self->_cameraBufferHeight);
    return true;
#else
    DLOG(@"ThinFrontend: camera start requested but AVFoundation unavailable");
    return false;
#endif
}

static void thin_camera_stop(void) {
#if PV_HAS_AVFOUNDATION
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    if (self->_cameraCaptureSession && self->_cameraSessionRunning) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            [self->_cameraCaptureSession stopRunning];
        });
        self->_cameraSessionRunning = NO;
        ILOG(@"ThinFrontend: camera stopped");
    }
#else
    DLOG(@"ThinFrontend: camera stop requested (no AVFoundation)");
#endif
}

#pragma mark Location interface

static bool thin_location_start(void) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return false;
    return [self _locationStart];
}

static void thin_location_stop(void) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return;
    [self _locationStop];
}

static bool thin_location_get_position(double *lat, double *lon,
                                        double *horiz_accuracy, double *vert_accuracy) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) return false;
    return [self _locationGetPositionLat:lat lon:lon horizAccuracy:horiz_accuracy vertAccuracy:vert_accuracy];
}

static void thin_location_set_interval(unsigned interval_ms, unsigned interval_distance) {
    DLOG(@"ThinFrontend: location set_interval ms=%u dist=%u (noted)", interval_ms, interval_distance);
    // The CLLocationManager uses its own accuracy/distance filter;
    // we could map interval_distance to distanceFilter here if needed.
}

#pragma mark LED interface

static void thin_led_set_state(int led, int state) {
    // Map LED state to DualSense/DualShock4 light bar via GameController framework.
    // led index 0 = primary light. state: 0 = off, 1 = on.
    // We use a simple color mapping: off = dim, on = bright green (activity indicator).
    if (@available(iOS 14.0, tvOS 14.0, macOS 11.0, *)) {
        GCController *controller = [GCController current];
        if (!controller) return;
        GCDeviceLight *light = controller.light;
        if (!light) return;
        if (state) {
            // LED on — bright green to indicate activity (e.g. disk access)
            light.color = [[GCColor alloc] initWithRed:0.0 green:1.0 blue:0.0];
        } else {
            // LED off — dim blue (default DualShock color)
            light.color = [[GCColor alloc] initWithRed:0.0 green:0.0 blue:0.25];
        }
    }
}

// ---------------------------------------------------------------------------
// MARK: - VFS interface (v3, POSIX/stdio)
// ---------------------------------------------------------------------------

/// Opaque file handle wrapping either an mmap'd view or stdio FILE*.
struct retro_vfs_file_handle {
    FILE *fp;               ///< stdio path; NULL when `mapped` is set
    int fd;                 ///< descriptor backing an mmap; -1 when unused
    char *path;
    /// True when the core opened this file with RETRO_VFS_FILE_ACCESS_HINT_FREQUENT_ACCESS.
    bool frequentAccess;
    /// Cached file size (populated on open / first size() call, invalidated by writes/truncate).
    /// Avoids the seek-to-end + seek-back round-trip that flushes the stdio buffer on
    /// every size() call — critical for CHD files where the core queries size frequently.
    int64_t cachedSize;
    /// True once cachedSize has been populated.
    bool sizeKnown;
    /// mmap'd file bytes (RetroArch FREQUENT_ACCESS path). NULL for stdio handles.
    uint8_t *mapped;
    size_t mapSize;
    int64_t mapPos;
};

/// Opaque directory handle wrapping POSIX DIR*.
struct retro_vfs_dir_handle {
    DIR *dirp;
    struct dirent *entry;  // last entry read by readdir
    char *dir_path;
    bool include_hidden;
};

static const char *thin_vfs_get_path(struct retro_vfs_file_handle *stream) {
    return stream ? stream->path : NULL;
}

/// `archive.zip#entry` is RetroArch's virtual path for one member of an archive.
/// Materialize it into the content cache (reused while the archive is unchanged)
/// so a core that opens files through the VFS does not need the whole archive
/// unpacked first. The returned string is only valid while the autoreleased
/// result is retained by the caller.
static NSString *thin_vfs_materialize_archive_path(const char *path) {
    if (!path || !strchr(path, '#')) return nil;
    NSString *root = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
                      stringByAppendingPathComponent:@"ThinLibretroContent"];
    if (root.length == 0) return nil;
    return [PVThinContentArchiveResolver materializeVirtualPath:[NSString stringWithUTF8String:path]
                                                  extractionRoot:root];
}

/// Size of the stdio buffer applied to aggressively-cached files when mmap is unavailable.
/// CHD hunks are typically 2–64 KB; a 256 KB buffer keeps several hunks in the
/// stdio layer so consecutive hunk reads rarely hit the kernel.
static const size_t kVFSFrequentAccessBufSize = 256 * 1024;

/// Cap for `MADV_WILLNEED` after mmap. Larger CHDs stay demand-paged to avoid
/// reclaim pressure on tvOS (Apple TV) while still benefiting from the mapping.
static const int64_t kVFSWillNeedMaxBytes = 512LL * 1024 * 1024;

/// Apply Darwin kernel readahead / UBC flags used for disk-image access.
static void thin_vfs_apply_darwin_readahead(int fd) {
#ifdef __APPLE__
    if (fd < 0) return;
    // F_RDAHEAD tells the kernel to aggressively read-ahead for this fd,
    // reducing latency on sequential CHD/disk-image access patterns.
    fcntl(fd, F_RDAHEAD, 1);
    // Ensure the UBC (Unified Buffer Cache) is active — F_NOCACHE = 0
    // is the default, but an explicit call guards against inherited flags.
    fcntl(fd, F_NOCACHE, 0);
#else
    (void)fd;
#endif
}

/// Try to open `path` as a read-only mmap'd handle (RetroArch FREQUENT_ACCESS path).
/// Returns a populated handle on success, NULL when mapping is unavailable.
static struct retro_vfs_file_handle *thin_vfs_open_mapped(const char *path, int64_t size, unsigned hints, bool frequent) {
    if (!path || size <= 0) return NULL;
    // mmap takes size_t; refuse files that would truncate on narrower hosts.
    if ((uint64_t)size > (uint64_t)SIZE_MAX) return NULL;

    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;

    void *map = mmap(NULL, (size_t)size, PROT_READ, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) {
        close(fd);
        return NULL;
    }

    thin_vfs_apply_darwin_readahead(fd);
    if (size <= kVFSWillNeedMaxBytes) {
        // Kick asynchronous page-in so MAME's first CHD hunk reads hit warm pages.
        madvise(map, (size_t)size, MADV_WILLNEED);
    }

    struct retro_vfs_file_handle *handle = (struct retro_vfs_file_handle *)calloc(1, sizeof(*handle));
    if (!handle) {
        munmap(map, (size_t)size);
        close(fd);
        return NULL;
    }
    handle->fp = NULL;
    handle->fd = fd;
    handle->path = strdup(path);
    handle->frequentAccess = frequent;
    handle->cachedSize = size;
    handle->sizeKnown = true;
    handle->mapped = (uint8_t *)map;
    handle->mapSize = (size_t)size;
    handle->mapPos = 0;

    if (size >= (int64_t)100 * 1024) {
        ILOG(@"[VFS-DIAG] open OK path=%s mode=rb stat_size=%lld fp=<mmap> hints=0x%x%s [MMAP]",
             path, (long long)size, hints,
             frequent ? " [FREQUENT_ACCESS]" : " [DISK_IMAGE]");
    }
    return handle;
}

static struct retro_vfs_file_handle *thin_vfs_open(const char *path, unsigned mode, unsigned hints) {
    if (!path) return NULL;
    const char *fmode;
    bool update = (mode & RETRO_VFS_FILE_ACCESS_UPDATE_EXISTING) != 0;
    if ((mode & RETRO_VFS_FILE_ACCESS_READ_WRITE) == RETRO_VFS_FILE_ACCESS_READ_WRITE) {
        fmode = update ? "r+b" : "w+b";
    } else if (mode & RETRO_VFS_FILE_ACCESS_WRITE) {
        fmode = update ? "r+b" : "wb";
    } else {
        fmode = "rb";
    }

    // Read-only opens of `archive.zip#entry` go through the content cache.
    // Writes stay on the real filesystem; a virtual member is not a place to
    // create a file.
    NSString *materialized = nil;
    const char *openPath = path;
    if (strchr(path, '#') && !(mode & RETRO_VFS_FILE_ACCESS_WRITE)
        && (mode & RETRO_VFS_FILE_ACCESS_READ_WRITE) != RETRO_VFS_FILE_ACCESS_READ_WRITE) {
        materialized = thin_vfs_materialize_archive_path(path);
        if (materialized.length > 0) openPath = materialized.UTF8String;
    }

    bool frequent = (hints & RETRO_VFS_FILE_ACCESS_HINT_FREQUENT_ACCESS) != 0;
    struct stat st;
    bool haveStat = (stat(openPath, &st) == 0);
    int64_t fileSize = haveStat ? (int64_t)st.st_size : (int64_t)-1;
    // MAME opens CHD files with HINT_NONE (libretro_vfs.cpp). Memory-map those
    // read-only disk images anyway — RetroArch's VFS does the same for FREQUENT_ACCESS,
    // and stdio + a 256 KB buffer cannot absorb random CHD hunk I/O.
    bool wantMap = haveStat
        && pv_thin_vfs_should_memory_map(openPath, (uint32_t)mode, (uint32_t)hints, fileSize);

    if (wantMap) {
        struct retro_vfs_file_handle *mapped = thin_vfs_open_mapped(openPath, fileSize, hints, frequent);
        if (mapped) return mapped;
        WLOG(@"[VFS-DIAG] mmap failed path=%s size=%lld — falling back to stdio",
             openPath, (long long)fileSize);
    }

    FILE *fp = fopen(openPath, fmode);
    if (!fp) {
        ILOG(@"[VFS-DIAG] open FAIL path=%s mode=%s errno=%d (%s)", openPath, fmode, errno, strerror(errno));
        return NULL;
    }

    // Aggressive stdio caching for FREQUENT_ACCESS or disk images when mmap failed.
    bool aggressive = frequent || wantMap;
    if (aggressive) {
        // Enlarge the stdio buffer so sequential CHD hunk reads stay in userspace.
        // _IOFBF = fully buffered; the buffer is heap-allocated and stdio owns it.
        setvbuf(fp, NULL, _IOFBF, kVFSFrequentAccessBufSize);
        thin_vfs_apply_darwin_readahead(fileno(fp));
    }

    struct retro_vfs_file_handle *handle = (struct retro_vfs_file_handle *)calloc(1, sizeof(*handle));
    handle->fp = fp;
    handle->fd = -1;
    handle->path = strdup(openPath);
    handle->frequentAccess = frequent;
    handle->sizeKnown = false;
    handle->cachedSize = -1;
    handle->mapped = NULL;
    handle->mapSize = 0;
    handle->mapPos = 0;
    // Log open of files >100 KB (skip tiny config/lang files which spam logs).
    // Pre-cache the file size for read-only opens to avoid the first size() call
    // needing a seek-to-end round-trip that flushes the stdio buffer.
    if (haveStat) {
        if (st.st_size >= (off_t)100*1024) {
            ILOG(@"[VFS-DIAG] open OK path=%s mode=%s stat_size=%lld fp=%p hints=0x%x%s",
                 openPath, fmode, (long long)st.st_size, fp, hints,
                 frequent ? " [FREQUENT_ACCESS]" : (aggressive ? " [DISK_IMAGE]" : ""));
        }
        if (!(mode & RETRO_VFS_FILE_ACCESS_WRITE)) {
            handle->cachedSize = (int64_t)st.st_size;
            handle->sizeKnown = true;
        }
    }
    return handle;
}

static int thin_vfs_close(struct retro_vfs_file_handle *stream) {
    if (!stream) return -1;
    int ret = 0;
    if (stream->mapped) {
        if (munmap(stream->mapped, stream->mapSize) != 0) ret = -1;
        if (stream->fd >= 0 && close(stream->fd) != 0) ret = -1;
    } else if (stream->fp) {
        if (fclose(stream->fp) != 0) ret = -1;
    }
    free(stream->path);
    free(stream);
    return ret;
}

static int64_t thin_vfs_size(struct retro_vfs_file_handle *stream) {
    if (!stream) return -1;
    // Return cached value when available — avoids the seek-to-end + seek-back
    // round-trip that flushes the stdio read buffer on each call.  CHD-based
    // cores (MAME) query size() frequently; the seek pair was evicting the 256 KB
    // stdio cache, forcing a kernel read on the next hunk access.
    // Use the cache for every handle (not only FREQUENT_ACCESS): MAME opens CHD
    // files with HINT_NONE, so a frequent-only gate never helped those games.
    if (stream->sizeKnown) return stream->cachedSize;
    if (stream->mapped) {
        stream->cachedSize = (int64_t)stream->mapSize;
        stream->sizeKnown = true;
        return stream->cachedSize;
    }
    if (!stream->fp) return -1;

    off_t cur = ftello(stream->fp);
    if (fseeko(stream->fp, 0, SEEK_END) != 0) {
        ILOG(@"[VFS-DIAG] size: fseeko END FAIL path=%s errno=%d", stream->path ?: "?", errno);
        return -1;
    }
    off_t sz = ftello(stream->fp);
    fseeko(stream->fp, cur, SEEK_SET);
    ILOG(@"[VFS-DIAG] size() path=%s fp=%p cur=%lld sz=%lld errno=%d",
         stream->path ?: "?", stream->fp, (long long)cur, (long long)sz, errno);
    if (sz < 0) return -1;
    stream->cachedSize = (int64_t)sz;
    stream->sizeKnown = true;
    return stream->cachedSize;
}

static int64_t thin_vfs_tell(struct retro_vfs_file_handle *stream) {
    if (!stream) return -1;
    if (stream->mapped) return stream->mapPos;
    if (!stream->fp) return -1;
    off_t pos = ftello(stream->fp);
    return (int64_t)pos;
}

static int64_t thin_vfs_seek(struct retro_vfs_file_handle *stream, int64_t offset, int seek_position) {
    if (!stream) return -1;
    if (stream->mapped) {
        int64_t newPos;
        switch (seek_position) {
            case RETRO_VFS_SEEK_POSITION_START:   newPos = offset; break;
            case RETRO_VFS_SEEK_POSITION_CURRENT: newPos = stream->mapPos + offset; break;
            case RETRO_VFS_SEEK_POSITION_END:     newPos = (int64_t)stream->mapSize + offset; break;
            default: return -1;
        }
        if (newPos < 0) return -1;
        stream->mapPos = newPos;
        return 0;
    }
    if (!stream->fp) return -1;
    int whence;
    switch (seek_position) {
        case RETRO_VFS_SEEK_POSITION_START:   whence = SEEK_SET; break;
        case RETRO_VFS_SEEK_POSITION_CURRENT: whence = SEEK_CUR; break;
        case RETRO_VFS_SEEK_POSITION_END:     whence = SEEK_END; break;
        default: return -1;
    }
    // fseeko takes off_t (64-bit) explicitly; previous code used fseek with
    // a (long)offset cast which silently truncates on 32-bit `long` ABIs.
    // arm64 Darwin has 64-bit long so it was fine in practice, but switching
    // to fseeko removes the ambiguity.
    if (fseeko(stream->fp, (off_t)offset, whence) != 0) {
        ILOG(@"[VFS-DIAG] seek FAIL path=%s offset=%lld whence=%d errno=%d",
             stream->path ?: "?", (long long)offset, whence, errno);
        return -1;
    }
    if (whence == SEEK_END && offset == 0) {
        ILOG(@"[VFS-DIAG] seek END ok (pos=%lld) path=%s", (long long)ftello(stream->fp), stream->path ?: "?");
    }
    // libretro VFS contract: seek returns 0 on SUCCESS, -1 on error — NOT the new
    // position (RetroArch's reference impl returns `fseeko(...)`). Returning the
    // position (non-zero) made PPSSPP's File::GetFileSize treat the seek as a
    // failure (`if (Fseek(...) != 0) return 0;`) → filesize_=0 → "ReadAt from
    // 0-sized file" → boot-from-empty crash. This also affects any other fullpath
    // core that sizes content via seek (PrBoom, ECWolf, MAME, …).
    return 0;
}

static int64_t thin_vfs_read(struct retro_vfs_file_handle *stream, void *s, uint64_t len) {
    if (!stream || !s) return -1;
    if (len > (uint64_t)INT64_MAX) return -1;
    if (stream->mapped) {
        if (stream->mapPos > (int64_t)stream->mapSize) return -1;
        if (stream->mapPos == (int64_t)stream->mapSize) return 0;
        uint64_t remaining = (uint64_t)stream->mapSize - (uint64_t)stream->mapPos;
        if (len > remaining) len = remaining;
        memcpy(s, stream->mapped + stream->mapPos, (size_t)len);
        stream->mapPos += (int64_t)len;
        return (int64_t)len;
    }
    if (!stream->fp) return -1;
    int64_t n = (int64_t)fread(s, 1, (size_t)len, stream->fp);
    if (n == 0 && len > 0) {
        ILOG(@"[VFS-DIAG] read() ZERO path=%s fp=%p len=%llu pos=%lld feof=%d ferror=%d",
             stream->path ?: "?", stream->fp, (unsigned long long)len,
             (long long)ftello(stream->fp), feof(stream->fp), ferror(stream->fp));
    }
    return n;
}

static int64_t thin_vfs_write(struct retro_vfs_file_handle *stream, const void *s, uint64_t len) {
    if (!stream || !s) return -1;
    if (stream->mapped) return -1;
    if (!stream->fp) return -1;
    stream->sizeKnown = false;
    return (int64_t)fwrite(s, 1, (size_t)len, stream->fp);
}

static int thin_vfs_flush(struct retro_vfs_file_handle *stream) {
    if (!stream) return -1;
    if (stream->mapped) return 0;
    if (!stream->fp) return -1;
    return fflush(stream->fp) == 0 ? 0 : -1;
}

static int thin_vfs_remove(const char *path) {
    if (!path) return -1;
    return ::remove(path) == 0 ? 0 : -1;
}

static int thin_vfs_rename(const char *old_path, const char *new_path) {
    if (!old_path || !new_path) return -1;
    return ::rename(old_path, new_path) == 0 ? 0 : -1;
}

static int64_t thin_vfs_truncate(struct retro_vfs_file_handle *stream, int64_t length) {
    if (!stream) return -1;
    if (stream->mapped) return -1;
    if (!stream->fp) return -1;
    stream->sizeKnown = false;
    fflush(stream->fp);
    int fd = fileno(stream->fp);
    return ftruncate(fd, (off_t)length) == 0 ? 0 : -1;
}

static int thin_vfs_stat(const char *path, int32_t *size) {
    if (!path) return 0;
    NSString *materialized = thin_vfs_materialize_archive_path(path);
    const char *statPath = materialized.length > 0 ? materialized.UTF8String : path;
    struct stat st;
    if (stat(statPath, &st) != 0) {
        ILOG(@"[VFS-DIAG] stat FAIL path=%s errno=%d (%s)", path, errno, strerror(errno));
        return 0;
    }
    int flags = RETRO_VFS_STAT_IS_VALID;
    if (S_ISDIR(st.st_mode)) flags |= RETRO_VFS_STAT_IS_DIRECTORY;
    if (S_ISCHR(st.st_mode)) flags |= RETRO_VFS_STAT_IS_CHARACTER_SPECIAL;
    // libretro VFS spec passes size as int32_t — files >2GB will truncate.
    // Log the underlying off_t before truncating so we can spot overflow.
    if (st.st_size >= (off_t)100*1024) {
        if (st.st_size > (off_t)INT32_MAX) {
            WLOG(@"[VFS-DIAG] stat path=%s size=%lld TRUNCATED to int32_t (libretro VFS limit) — core may misread file size",
                 path, (long long)st.st_size);
        } else {
            ILOG(@"[VFS-DIAG] stat path=%s size=%lld flags=0x%x", path, (long long)st.st_size, flags);
        }
    }
    if (size) *size = (int32_t)st.st_size;
    return flags;
}

static int thin_vfs_mkdir(const char *dir) {
    if (!dir) return -1;
    if (mkdir(dir, 0755) == 0) return 0;
    if (errno == EEXIST) return -2;
    return -1;
}

static struct retro_vfs_dir_handle *thin_vfs_opendir(const char *dir, bool include_hidden) {
    if (!dir) return NULL;
    DIR *dirp = opendir(dir);
    if (!dirp) return NULL;
    struct retro_vfs_dir_handle *handle = (struct retro_vfs_dir_handle *)calloc(1, sizeof(*handle));
    handle->dirp = dirp;
    handle->entry = NULL;
    handle->dir_path = strdup(dir);
    handle->include_hidden = include_hidden;
    return handle;
}

static bool thin_vfs_readdir(struct retro_vfs_dir_handle *dirstream) {
    if (!dirstream) return false;
    while (true) {
        dirstream->entry = readdir(dirstream->dirp);
        if (!dirstream->entry) return false;
        // Skip hidden entries (dot-prefixed) unless include_hidden is set
        if (!dirstream->include_hidden && dirstream->entry->d_name[0] == '.') continue;
        return true;
    }
}

static const char *thin_vfs_dirent_get_name(struct retro_vfs_dir_handle *dirstream) {
    if (!dirstream || !dirstream->entry) return NULL;
    return dirstream->entry->d_name;
}

static bool thin_vfs_dirent_is_dir(struct retro_vfs_dir_handle *dirstream) {
    if (!dirstream || !dirstream->entry) return false;
    // d_type is available on macOS/iOS; use it for efficiency
    if (dirstream->entry->d_type == DT_DIR) return true;
    if (dirstream->entry->d_type != DT_UNKNOWN) return false;
    // Fallback to stat for DT_UNKNOWN
    char fullpath[PATH_MAX];
    snprintf(fullpath, sizeof(fullpath), "%s/%s", dirstream->dir_path, dirstream->entry->d_name);
    struct stat st;
    if (stat(fullpath, &st) != 0) return false;
    return S_ISDIR(st.st_mode);
}

static int thin_vfs_closedir(struct retro_vfs_dir_handle *dirstream) {
    if (!dirstream) return -1;
    int ret = closedir(dirstream->dirp) == 0 ? 0 : -1;
    free(dirstream->dir_path);
    free(dirstream);
    return ret;
}

/// Static VFS interface struct — returned to cores via GET_VFS_INTERFACE.
static struct retro_vfs_interface s_thinVFSInterface = {
    /* v1 */
    thin_vfs_get_path,
    thin_vfs_open,
    thin_vfs_close,
    thin_vfs_size,
    thin_vfs_tell,
    thin_vfs_seek,
    thin_vfs_read,
    thin_vfs_write,
    thin_vfs_flush,
    thin_vfs_remove,
    thin_vfs_rename,
    /* v2 */
    thin_vfs_truncate,
    /* v3 */
    thin_vfs_stat,
    thin_vfs_mkdir,
    thin_vfs_opendir,
    thin_vfs_readdir,
    thin_vfs_dirent_get_name,
    thin_vfs_dirent_is_dir,
    thin_vfs_closedir,
};

#define PV_THIN_VFS_INTERFACE_VERSION 3

// ---------------------------------------------------------------------------
// MARK: - MIDI interface (CoreMIDI)
// ---------------------------------------------------------------------------

#if PV_HAS_COREMIDI

/// Write a single byte into the read ring buffer.
/// Protected by s_midiRingLock so the byte write always precedes the index
/// advance, eliminating the TOCTOU window present in a plain CAS approach.
/// Both the CoreMIDI callback and pv_libretro_midi_inject_byte use this helper
/// so the write protocol is defined in exactly one place.
/// Returns false (and drops the byte) when the buffer is full.
///
/// NOTE on locking in the CoreMIDI callback: CoreMIDI delivers packets on a
/// background thread, not a real-time audio thread, so taking os_unfair_lock
/// (held for < 1 µs) is acceptable here.  A true lock-free scheme would add
/// significant complexity for negligible practical benefit.
static bool thin_midi_ring_write_byte(uint8_t byte) {
    if (!atomic_load_explicit(&s_midiEnabled, memory_order_relaxed)) return false;
    os_unfair_lock_lock(&s_midiRingLock);
    size_t writePos = atomic_load_explicit(&s_midiState.readWritePos, memory_order_relaxed);
    size_t readPos  = atomic_load_explicit(&s_midiState.readReadPos,  memory_order_relaxed);
    size_t next     = (writePos + 1) % PV_MIDI_READ_BUFFER_SIZE;
    if (next == readPos) {
        os_unfair_lock_unlock(&s_midiRingLock);
        return false; // buffer full — drop byte
    }
    s_midiState.readBuffer[writePos] = byte;
    atomic_store_explicit(&s_midiState.readWritePos, next, memory_order_release);
    os_unfair_lock_unlock(&s_midiRingLock);
    return true;
}

/// CoreMIDI read callback -- pushes incoming bytes into our ring buffer.
static void thin_midi_read_callback(const MIDIPacketList *pktlist, void *readProcRefCon, void *srcConnRefCon) {
    (void)readProcRefCon;
    (void)srcConnRefCon;
    const MIDIPacket *packet = &pktlist->packet[0];
    for (UInt32 i = 0; i < pktlist->numPackets; i++) {
        for (UInt16 j = 0; j < packet->length; j++) {
            thin_midi_ring_write_byte(packet->data[j]);
        }
        packet = MIDIPacketNext(packet);
    }
}

/// Lazily initialize CoreMIDI client and connect to first available source/destination.
static bool thin_midi_ensure_initialized(void) {
    if (s_midiState.initialized) return true;

    OSStatus err = MIDIClientCreate(CFSTR("Provenance MIDI"), NULL, NULL, &s_midiState.client);
    if (err != noErr) {
        ELOG(@"ThinFrontend MIDI: MIDIClientCreate failed: %d", (int)err);
        return false;
    }

    // Create input port and connect to first available source
    if (MIDIGetNumberOfSources() > 0) {
        err = MIDIInputPortCreate(s_midiState.client, CFSTR("Provenance MIDI In"),
                                  thin_midi_read_callback, NULL, &s_midiState.inputPort);
        if (err == noErr) {
            MIDIEndpointRef src = MIDIGetSource(0);
            err = MIDIPortConnectSource(s_midiState.inputPort, src, NULL);
            if (err == noErr) {
                s_midiState.inputEndpoint = src;
                ILOG(@"ThinFrontend MIDI: connected to input source");
            }
        }
    }

    // Create output port unconditionally. Destination selection is controlled at
    // runtime via +setMIDIOutputEndpoints: (driven by MIDIDeviceManager). We do
    // NOT cache MIDIGetDestination(0) here — that hardcodes the first device
    // regardless of the user's picker selection. Creating the port unconditionally
    // ensures hot-plug destinations work even when none exist at init time.
    err = MIDIOutputPortCreate(s_midiState.client, CFSTR("Provenance MIDI Out"),
                               &s_midiState.outputPort);
    if (err == noErr) {
        ILOG(@"ThinFrontend MIDI: output port created (%lu destination(s) available)",
             (unsigned long)MIDIGetNumberOfDestinations());
    } else {
        ELOG(@"ThinFrontend MIDI: MIDIOutputPortCreate failed: %d", (int)err);
    }

    // Ring-buffer indices are already zero: s_midiState has static storage
    // duration (zero-initialized at start) and thin_midi_shutdown() memsets
    // the whole struct to 0.  Do NOT reset them here — callbacks can fire
    // immediately after MIDIPortConnectSource above and a reset would lose
    // any bytes they already deposited.
    s_midiState.initialized = true;
    ILOG(@"ThinFrontend MIDI: initialized (inputs=%lu, outputs=%lu)",
         (unsigned long)MIDIGetNumberOfSources(),
         (unsigned long)MIDIGetNumberOfDestinations());
    return true;
}

static void thin_midi_shutdown(void) {
    if (!s_midiState.initialized) return;
    if (s_midiState.inputPort) {
        if (s_midiState.inputEndpoint)
            MIDIPortDisconnectSource(s_midiState.inputPort, s_midiState.inputEndpoint);
        MIDIPortDispose(s_midiState.inputPort);
    }
    if (s_midiState.outputPort)
        MIDIPortDispose(s_midiState.outputPort);
    if (s_midiState.client)
        MIDIClientDispose(s_midiState.client);
    // Hold the ring lock while zeroing state so concurrent thin_midi_read calls
    // (driven by the libretro core) cannot observe partially-cleared indices.
    os_unfair_lock_lock(&s_midiRingLock);
    memset(&s_midiState, 0, sizeof(s_midiState));
    os_unfair_lock_unlock(&s_midiRingLock);
}

static bool thin_midi_input_enabled(void) {
    if (!atomic_load_explicit(&s_midiEnabled, memory_order_relaxed)) return false;
    thin_midi_ensure_initialized();
    return s_midiState.inputPort != 0 && s_midiState.inputEndpoint != 0;
}

static bool thin_midi_output_enabled(void) {
    if (!atomic_load_explicit(&s_midiEnabled, memory_order_relaxed)) return false;
    thin_midi_ensure_initialized();
    if (!s_midiState.outputPort) return false;
    os_unfair_lock_lock(&s_midiDestCacheLock);
    int count = s_midiCachedDestCount;
    os_unfair_lock_unlock(&s_midiDestCacheLock);
    // -1 means the user has never made an explicit selection — fall back to legacy behaviour
    // (MIDIGetDestination(0)) for cores that don't wire the MIDIDeviceManager observer.
    if (count < 0) return MIDIGetNumberOfDestinations() > 0;
    return count > 0;
}

static bool thin_midi_read(uint8_t *byte) {
    if (!byte || !atomic_load_explicit(&s_midiEnabled, memory_order_relaxed)) return false;
    os_unfair_lock_lock(&s_midiRingLock);
    size_t rp = atomic_load_explicit(&s_midiState.readReadPos,  memory_order_relaxed);
    size_t wp = atomic_load_explicit(&s_midiState.readWritePos, memory_order_acquire);
    if (rp == wp) {
        os_unfair_lock_unlock(&s_midiRingLock);
        return false; // empty
    }
    *byte = s_midiState.readBuffer[rp];
    atomic_store_explicit(&s_midiState.readReadPos, (rp + 1) % PV_MIDI_READ_BUFFER_SIZE, memory_order_release);
    os_unfair_lock_unlock(&s_midiRingLock);
    return true;
}

static bool thin_midi_write(uint8_t byte, uint32_t delta_time) {
    (void)delta_time;
    if (!atomic_load_explicit(&s_midiEnabled, memory_order_relaxed)) return false;
    if (!s_midiState.outputPort) return false;

    // Snapshot the current user-selected destinations (thread-safe).
    os_unfair_lock_lock(&s_midiDestCacheLock);
    int destCount = s_midiCachedDestCount;
    MIDIEndpointRef dests[16];
    if (destCount > 0) {
        memcpy(dests, s_midiCachedDests, (size_t)destCount * sizeof(MIDIEndpointRef));
    }
    os_unfair_lock_unlock(&s_midiDestCacheLock);

    // -1 means the user has never made an explicit selection (e.g. PVLibRetroCore which does
    // not wire the MIDIDeviceManager observer). Fall back to the first available destination
    // to preserve pre-PR behaviour for those cores.
    // Cache the result: MIDIGetDestination(0) is called at byte granularity, so hitting
    // CoreMIDI enumeration APIs on every send would be a performance regression.
    // Benign init race: two threads may both see s_fallbackDest == 0 simultaneously and
    // both call MIDIGetDestination(0); they receive the same value and the final store is
    // idempotent — no lock needed here.
    if (destCount < 0) {
        static MIDIEndpointRef s_fallbackDest = (MIDIEndpointRef)0;
        if (!s_fallbackDest) {
            if (MIDIGetNumberOfDestinations() <= 0) return false;
            MIDIEndpointRef ep = MIDIGetDestination(0);
            if (!ep) return false;
            s_fallbackDest = ep;
        }
        if (!s_fallbackDest) return false;
        dests[0] = s_fallbackDest;
        destCount = 1;
    }

    // No destination selected (user explicitly chose "None") — be a no-op.
    if (destCount == 0) return false;

    // Build a single-byte MIDIPacketList. Use alignas to satisfy MIDIPacketList's
    // alignment requirement — a plain char[] may be under-aligned on some archs.
    alignas(MIDIPacketList) char buf[sizeof(MIDIPacketList) + sizeof(MIDIPacket)];
    MIDIPacketList *pktList = (MIDIPacketList *)buf;
    MIDIPacket *pkt = MIDIPacketListInit(pktList);
    pkt = MIDIPacketListAdd(pktList, sizeof(buf), pkt, 0, 1, &byte);
    if (!pkt) return false;

    // Broadcast to all selected destinations.
    bool sent = false;
    for (int i = 0; i < destCount; i++) {
        if (dests[i] && MIDISend(s_midiState.outputPort, dests[i], pktList) == noErr) {
            sent = true;
        }
    }
    return sent;
}

static bool thin_midi_flush(void) {
    // CoreMIDI sends immediately; nothing to flush
    return true;
}

#else // !PV_HAS_COREMIDI

static bool thin_midi_input_enabled(void) { return false; }
static bool thin_midi_output_enabled(void) { return false; }
static bool thin_midi_read(uint8_t *byte) { (void)byte; return false; }
static bool thin_midi_write(uint8_t byte, uint32_t delta_time) { (void)byte; (void)delta_time; return false; }
static bool thin_midi_flush(void) { return false; }

#endif // PV_HAS_COREMIDI

static struct retro_midi_interface s_thinMIDIInterface = {
    thin_midi_input_enabled,
    thin_midi_output_enabled,
    thin_midi_read,
    thin_midi_write,
    thin_midi_flush,
};

/// C-linkage accessor so `PVLibRetroCore.m` (ObjC, no C++ headers) can wire
/// the same CoreMIDI-backed interface without duplicating code.
/// Returns NULL when CoreMIDI is unavailable (tvOS / no-CoreMIDI builds) so
/// callers treat a null interface as "not supported" rather than receiving stubs.
extern "C" struct retro_midi_interface *pv_libretro_midi_interface(void) {
#if PV_HAS_COREMIDI
    return &s_thinMIDIInterface;
#else
    return NULL;
#endif
}

/// Initialise only the ring buffer bookkeeping, without creating any CoreMIDI
/// client or input port.  Safe to call multiple times (one-time via atomic
/// flag).  This is intentionally decoupled from `thin_midi_ensure_initialized`
/// so that callers that only need the ring buffer (e.g. `MIDIResponder`
/// injection) do not implicitly open a CoreMIDI port or connect to source 0,
/// which would bypass the user's device selection in `MIDIDeviceManager`.
#if PV_HAS_COREMIDI
static void thin_midi_ensure_ring_buffer_initialized(void) {
    static atomic_bool s_ringBufferInitialized = ATOMIC_VAR_INIT(false);
    bool expected = false;
    if (atomic_compare_exchange_strong(&s_ringBufferInitialized, &expected, true)) {
        // NOTE: We intentionally do *not* reset the ring buffer indices here.
        // `s_midiState` has static storage duration and is zero-initialized,
        // so `readWritePos` / `readReadPos` already start at 0. Resetting them
        // on first injection can corrupt state if the CoreMIDI path has
        // already begun using the buffer.
    }
}
#endif

/// Inject a single raw MIDI byte into the libretro MIDI input ring buffer.
///
/// Called by `MIDIResponder` protocol implementations (e.g. `PVHatariCore`) to
/// forward decoded MIDI events from `MIDIDeviceManager` into the
/// `retro_midi_interface` read path so the emulated core receives them.
///
/// This function does NOT create a CoreMIDI port or connect to any source —
/// it only ensures the ring buffer state is ready, preserving the device
/// selection made via `MIDIDeviceManager`.
///
/// Thread-safe: writes are serialized via `s_midiRingLock` inside
/// `thin_midi_ring_write_byte`, and the ring indices remain atomic to
/// coordinate readers and writers.  Bytes are silently dropped when the
/// buffer is full.
extern "C" void pv_libretro_midi_inject_byte(uint8_t byte) {
#if PV_HAS_COREMIDI
    // Ensure ring buffer indices are initialised without opening a CoreMIDI port.
    thin_midi_ensure_ring_buffer_initialized();
    // Delegate to the shared write helper which holds s_midiRingLock so the
    // byte write always precedes the index advance (no TOCTOU window).
    thin_midi_ring_write_byte(byte);
#else
    (void)byte;
#endif
}

// ---------------------------------------------------------------------------
// MARK: - Microphone interface (AudioUnit)
// ---------------------------------------------------------------------------

#if PV_HAS_AUDIOTOOLBOX

/// AudioUnit input callback -- captures PCM samples into the ring buffer.
static OSStatus thin_mic_input_callback(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData)
{
    struct retro_microphone *mic = (struct retro_microphone *)inRefCon;
    if (!mic || !mic->ringBuffer) return kAudio_ParamError;

    size_t bufferSize = inNumberFrames * mic->format.mBytesPerFrame;
    void *tempBuffer = malloc(bufferSize);
    if (!tempBuffer) return kAudio_MemFullError;

    AudioBufferList bufferList;
    bufferList.mNumberBuffers = 1;
    bufferList.mBuffers[0].mDataByteSize = (UInt32)bufferSize;
    bufferList.mBuffers[0].mData = tempBuffer;

    OSStatus status = AudioUnitRender(mic->audioUnit, ioActionFlags,
                                       inTimeStamp, inBusNumber,
                                       inNumberFrames, &bufferList);
    if (status == noErr) {
        pv_mic_ring_write(mic->ringBuffer,
                          (const int16_t *)bufferList.mBuffers[0].mData,
                          bufferList.mBuffers[0].mDataByteSize / sizeof(int16_t));
    }

    free(tempBuffer);
    return status;
}

static retro_microphone_t *thin_open_mic(const retro_microphone_params_t *params) {
    struct retro_microphone *mic = (struct retro_microphone *)calloc(1, sizeof(*mic));
    if (!mic) return NULL;

    unsigned rate = (params && params->rate) ? params->rate : 44100;
    mic->sampleRate = rate;

#if TARGET_OS_IOS
    // Configure audio session for simultaneous playback + recording (iOS only, not tvOS)
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    [session setCategory:AVAudioSessionCategoryPlayAndRecord
             withOptions:AVAudioSessionCategoryOptionDefaultToSpeaker |
                         AVAudioSessionCategoryOptionAllowBluetooth
                   error:&error];
    if (error) {
        ELOG(@"ThinFrontend mic: failed to set audio session category: %@", error.localizedDescription);
    }
    [session setPreferredSampleRate:rate error:nil];
    [session setActive:YES error:nil];
    rate = (unsigned)[session sampleRate];
    mic->sampleRate = rate;
#endif

    // Configure audio format: mono 16-bit PCM
    mic->format.mSampleRate = rate;
    mic->format.mFormatID = kAudioFormatLinearPCM;
    mic->format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    mic->format.mFramesPerPacket = 1;
    mic->format.mChannelsPerFrame = 1;
    mic->format.mBitsPerChannel = 16;
    mic->format.mBytesPerFrame = 2;
    mic->format.mBytesPerPacket = 2;

    // Create ring buffer (~250ms of audio at the given rate)
    size_t ringCapacity = (rate / 4);
    mic->ringBuffer = pv_mic_ring_create(ringCapacity);
    if (!mic->ringBuffer) {
        free(mic);
        return NULL;
    }

    // Set up AudioUnit (RemoteIO on iOS, HALOutput on macOS)
    AudioComponentDescription desc = {
        .componentType = kAudioUnitType_Output,
#if TARGET_OS_IPHONE
        .componentSubType = kAudioUnitSubType_RemoteIO,
#else
        .componentSubType = kAudioUnitSubType_HALOutput,
#endif
        .componentManufacturer = kAudioUnitManufacturer_Apple,
        .componentFlags = 0,
        .componentFlagsMask = 0
    };

    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) {
        ELOG(@"ThinFrontend mic: no audio component found");
        pv_mic_ring_free(mic->ringBuffer);
        free(mic);
        return NULL;
    }

    OSStatus status = AudioComponentInstanceNew(comp, &mic->audioUnit);
    if (status != noErr) {
        ELOG(@"ThinFrontend mic: AudioComponentInstanceNew failed: %d", (int)status);
        pv_mic_ring_free(mic->ringBuffer);
        free(mic);
        return NULL;
    }

    // Enable input on bus 1
    UInt32 enableInput = 1;
    status = AudioUnitSetProperty(mic->audioUnit,
                                   kAudioOutputUnitProperty_EnableIO,
                                   kAudioUnitScope_Input,
                                   1, &enableInput, sizeof(enableInput));
    if (status != noErr) {
        ELOG(@"ThinFrontend mic: failed to enable input: %d", (int)status);
        AudioComponentInstanceDispose(mic->audioUnit);
        pv_mic_ring_free(mic->ringBuffer);
        free(mic);
        return NULL;
    }

#if !TARGET_OS_IPHONE
    // On macOS, disable output on bus 0 (we only want input)
    UInt32 disableOutput = 0;
    AudioUnitSetProperty(mic->audioUnit,
                         kAudioOutputUnitProperty_EnableIO,
                         kAudioUnitScope_Output,
                         0, &disableOutput, sizeof(disableOutput));
#endif

    // Set stream format on the output scope of the input bus
    status = AudioUnitSetProperty(mic->audioUnit,
                                   kAudioUnitProperty_StreamFormat,
                                   kAudioUnitScope_Output,
                                   1, &mic->format, sizeof(mic->format));
    if (status != noErr) {
        ELOG(@"ThinFrontend mic: failed to set stream format: %d", (int)status);
        AudioComponentInstanceDispose(mic->audioUnit);
        pv_mic_ring_free(mic->ringBuffer);
        free(mic);
        return NULL;
    }

    // Set input callback
    AURenderCallbackStruct callbackStruct = { thin_mic_input_callback, mic };
    status = AudioUnitSetProperty(mic->audioUnit,
                                   kAudioOutputUnitProperty_SetInputCallback,
                                   kAudioUnitScope_Global,
                                   1, &callbackStruct, sizeof(callbackStruct));
    if (status != noErr) {
        ELOG(@"ThinFrontend mic: failed to set input callback: %d", (int)status);
        AudioComponentInstanceDispose(mic->audioUnit);
        pv_mic_ring_free(mic->ringBuffer);
        free(mic);
        return NULL;
    }

    // Initialize the audio unit
    status = AudioUnitInitialize(mic->audioUnit);
    if (status != noErr) {
        ELOG(@"ThinFrontend mic: AudioUnitInitialize failed: %d", (int)status);
        AudioComponentInstanceDispose(mic->audioUnit);
        pv_mic_ring_free(mic->ringBuffer);
        free(mic);
        return NULL;
    }

    ILOG(@"ThinFrontend mic: opened at %u Hz (mono 16-bit)", mic->sampleRate);
    return mic;
}

static void thin_close_mic(retro_microphone_t *microphone) {
    if (!microphone) return;
    if (microphone->isRunning) {
        AudioOutputUnitStop(microphone->audioUnit);
        microphone->isRunning = false;
    }
    AudioUnitUninitialize(microphone->audioUnit);
    AudioComponentInstanceDispose(microphone->audioUnit);
    pv_mic_ring_free(microphone->ringBuffer);
    ILOG(@"ThinFrontend mic: closed");
    free(microphone);
}

static bool thin_get_mic_params(const retro_microphone_t *microphone, retro_microphone_params_t *params) {
    if (!microphone || !params) return false;
    params->rate = microphone->sampleRate;
    return true;
}

static bool thin_set_mic_state(retro_microphone_t *microphone, bool state) {
    if (!microphone) return false;
    if (state && !microphone->isRunning) {
#if TARGET_OS_IOS
        // Request microphone permission (if not already granted) — iOS only, not tvOS
        AVAudioSession *session = [AVAudioSession sharedInstance];
        if ([session recordPermission] != AVAudioSessionRecordPermissionGranted) {
            dispatch_semaphore_t sema = dispatch_semaphore_create(0);
            [session requestRecordPermission:^(BOOL granted) {
                dispatch_semaphore_signal(sema);
            }];
            dispatch_semaphore_wait(sema, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
            if ([session recordPermission] != AVAudioSessionRecordPermissionGranted) {
                ELOG(@"ThinFrontend mic: microphone permission denied");
                return false;
            }
        }
#endif
        OSStatus status = AudioOutputUnitStart(microphone->audioUnit);
        if (status != noErr) {
            ELOG(@"ThinFrontend mic: start failed: %d", (int)status);
            return false;
        }
        microphone->isRunning = true;
        ILOG(@"ThinFrontend mic: started capture");
    } else if (!state && microphone->isRunning) {
        AudioOutputUnitStop(microphone->audioUnit);
        microphone->isRunning = false;
        ILOG(@"ThinFrontend mic: stopped capture");
    }
    return true;
}

static bool thin_get_mic_state(const retro_microphone_t *microphone) {
    return microphone && microphone->isRunning;
}

static int thin_read_mic(retro_microphone_t *microphone, int16_t *samples, size_t num_samples) {
    if (!microphone || !samples || !microphone->ringBuffer) return -1;
    size_t readCount = pv_mic_ring_read(microphone->ringBuffer, samples, num_samples);
    return (int)readCount;
}

#else // !PV_HAS_AUDIOTOOLBOX

static retro_microphone_t *thin_open_mic(const retro_microphone_params_t *params) {
    (void)params;
    DLOG(@"ThinFrontend: microphone requested but AudioToolbox unavailable");
    return NULL;
}
static void thin_close_mic(retro_microphone_t *mic) { (void)mic; }
static bool thin_get_mic_params(const retro_microphone_t *mic, retro_microphone_params_t *params) {
    (void)mic; (void)params; return false;
}
static bool thin_set_mic_state(retro_microphone_t *mic, bool state) { (void)mic; (void)state; return false; }
static bool thin_get_mic_state(const retro_microphone_t *mic) { (void)mic; return false; }
static int thin_read_mic(retro_microphone_t *mic, int16_t *samples, size_t num_samples) {
    (void)mic; (void)samples; (void)num_samples; return -1;
}

#endif // PV_HAS_AUDIOTOOLBOX

// ---------------------------------------------------------------------------
// MARK: - Environment callback (large switch, libretro.h only)
// ---------------------------------------------------------------------------

static bool thin_environment(unsigned cmd, void *data) {
    PVThinLibretroFrontend *self = _thinCurrentTLS;
    if (!self) {
        ELOG(@"ThinFrontend: environ callback with no active instance (cmd=%u)", cmd);
        return false;
    }
    return [self handleEnvironmentCommand:cmd data:data];
}

// ---------------------------------------------------------------------------
// MARK: - Implementation
// ---------------------------------------------------------------------------

@implementation PVThinLibretroFrontend

@synthesize romPath = _romPath;
@synthesize biosPath = _biosPath;
@synthesize savePath = _savePath;
@synthesize frontendDelegate = _frontendDelegate;
// achievementTriggeredBlock has a custom getter/setter (below) that guard the ivar with
// `_cheevosBlockLock`, so the ivar must be named explicitly.
@synthesize achievementTriggeredBlock = _achievementTriggeredBlock;
// Note: controllerPortInfo is a readonly property with an explicit getter below; no @synthesize needed.

#if !TARGET_OS_WATCH
/// Required by `EmulatorCoreControllerDataSource` (`controller(forPlayer:)` in Swift).
- (GCController * _Nullable)controllerForPlayer:(NSUInteger)player {
    switch (player) {
        case 1: return self.controller1;
        case 2: return self.controller2;
        case 3: return self.controller3;
        case 4: return self.controller4;
        case 5: return self.controller5;
        case 6: return self.controller6;
        case 7: return self.controller7;
        case 8: return self.controller8;
        default: return nil;
    }
}
#endif

// MARK: - System directory helpers

/// Returns the system-specific path for this core (e.g. Documents/System/PSP for PPSSPP).
/// Falls back to BIOSPath if no system-specific directory is defined.
/// Also ensures the directory exists.
///
/// The short directory names come from `SystemIdentifier.systemDirectoryName` in
/// `PVPrimitives` — add new systems there; no changes needed here.
///
/// Base directory is derived from the already-correct `BIOSPath` (set by PVEmulatorCore before
/// core start) so that app-group containers and tvOS Documents→Caches substitution are handled
/// automatically. Falls back to `NSSearchPathForDirectoriesInDomains` (Caches on tvOS,
/// Documents on iOS/macOS) when BIOSPath is unavailable, which shouldn't happen in practice.
///
/// On tvOS the OS may purge Caches at any time; callers that place bundle-derived assets here
/// (e.g. PPSSPP fonts) must re-seed them on every core launch so the directory is always valid.
- (NSString *)_systemSpecificDirectory {
    // Delegate to the Swift SystemIdentifier enum — single source of truth.
    // PVSystemDirectoryHelper wraps SystemIdentifier.systemDirectoryName and is
    // exposed to ObjC via PVLibRetro-Swift.h.
    NSString *sysID = self.systemIdentifier;
    NSString *shortName = [PVSystemDirectoryHelper systemDirectoryNameForIdentifier:sysID];
    if (!shortName) {
        // No dedicated system dir for this system — fall back to BIOSPath
        return self.BIOSPath ?: _biosPath;
    }
    // Derive the base documents directory from BIOSPath.
    // BIOSPath is set by PVEmulatorCore to "<docs>/BIOS/<systemIdentifier>" (e.g.
    // ".../Documents/BIOS/com.provenance.psp"), so we strip two path components to
    // reach the documents root ("<docs>"), then append "System/<Name>".
    // This handles tvOS (BIOSPath is under Caches), app-group containers, and iCloud
    // Drive paths without any platform-specific branching here.
    NSString *biosPath = self.BIOSPath ?: _biosPath;
    // Strip "<systemIdentifier>" then "BIOS" to reach the documents root.
    NSString *baseDir = biosPath
        ? biosPath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent
        : nil;
    if (!baseDir || baseDir.length == 0 || [baseDir isEqualToString:@"/"]) {
        // BIOSPath unavailable (shouldn't happen in normal operation).
        // Use the platform-appropriate standard directory. Note: this does NOT account for
        // app-group containers, but BIOSPath should always be set in practice.
#if TARGET_OS_TV
        baseDir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
#else
        baseDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
#endif
    }
    NSString *systemDir = [baseDir stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"System/%@", shortName]];
    NSError *error = nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:systemDir
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:&error];
    if (error) {
        ELOG(@"ThinFrontend: could not create system dir %@: %@", systemDir, error.localizedDescription);
    }
    DLOG(@"ThinFrontend: system dir for %@ → %@", sysID, systemDir);
    return systemDir;
}

/// Copy BIOS files from the core's `BIOSPath` into the system-specific directory
/// so that libretro cores can find them. Runs before `retro_load_game`.
///
/// Skips the copy when the system directory IS the BIOS path (no dedicated
/// `systemDirectoryName` for this system — `_systemSpecificDirectory` already
/// returned `BIOSPath` directly). An existing destination file is replaced (atomically) only
/// when both are regular files and the `BIOSPath` copy is newer — otherwise a
/// stale copy (e.g. a hatari.cfg whose absolute TOS path predates a reinstall,
/// or a replaced BIOS dump) would shadow the source forever. Files the core
/// writes itself are newer than their source and are left alone.
- (void)_syncBIOSResources {
    NSString *biosDir = self.BIOSPath ?: _biosPath;
    if (!biosDir || biosDir.length == 0) {
        DLOG(@"ThinFrontend: _syncBIOSResources — no BIOSPath, skipping");
        return;
    }

    NSString *systemDir = [self _systemSpecificDirectory];
    if (!systemDir || systemDir.length == 0) {
        DLOG(@"ThinFrontend: _syncBIOSResources — no system dir, skipping");
        return;
    }

    // Resolve symlinks so the comparison is reliable.
    NSString *resolvedBIOS = biosDir.stringByResolvingSymlinksInPath;
    NSString *resolvedSys  = systemDir.stringByResolvingSymlinksInPath;
    BOOL nestedPS2BIOS = [self.coreIdentifier isEqualToString:@"pcsx2.libretro.framework"] ||
                         [self.coreIdentifier isEqualToString:@"armsx2.libretro.framework"];
    if (!nestedPS2BIOS && [resolvedBIOS isEqualToString:resolvedSys]) {
        DLOG(@"ThinFrontend: _syncBIOSResources — systemDir == BIOSPath, nothing to sync");
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:biosDir]) {
        DLOG(@"ThinFrontend: _syncBIOSResources — BIOSPath does not exist: %@", biosDir);
        return;
    }

    NSError *listError = nil;
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:biosDir error:&listError];
    if (listError || !files) {
        ELOG(@"ThinFrontend: _syncBIOSResources — could not list BIOSPath: %@",
             listError.localizedDescription);
        return;
    }

    // Destination list: the system dir itself, plus the subdirectory the core
    // actually scans when it declares one. flycast, for example, resolves its
    // BIOS with a single file_exists at "<system dir>/dc/<name>" (see
    // shell/libretro/oslib.cpp findNaomiBios + libretro.cpp game_dir), so a
    // copy landing only in the system-dir root is never found. Copying to both
    // is additive — cores that read from the root are unaffected.
    NSMutableArray<NSString *> *destDirs = [NSMutableArray arrayWithObject:systemDir];
    NSString *coreSubdir = [PVSystemDirectoryHelper
                            retroArchSystemDirectoryNameForIdentifier:self.systemIdentifier];
    if (nestedPS2BIOS) {
        // Both PCSX2 derivatives scan only <system>/pcsx2/bios, even when <system> is BIOSPath.
        coreSubdir = @"pcsx2/bios";
        [destDirs removeAllObjects];
    }
    if (coreSubdir.length > 0) {
        NSString *nested = [systemDir stringByAppendingPathComponent:coreSubdir];
        if (![nested.stringByResolvingSymlinksInPath isEqualToString:resolvedSys]) {
            NSError *mkdirError = nil;
            [fm createDirectoryAtPath:nested
          withIntermediateDirectories:YES
                           attributes:nil
                                error:&mkdirError];
            if (mkdirError) {
                WLOG(@"ThinFrontend: _syncBIOSResources — could not create core subdir %@: %@",
                     nested, mkdirError.localizedDescription);
            } else {
                [destDirs addObject:nested];
            }
        }
    }

    NSUInteger copied = 0;
    for (NSString *file in files) {
        NSString *src = [biosDir stringByAppendingPathComponent:file];
        if (nestedPS2BIOS) {
            NSNumber *regular = nil;
            [[NSURL fileURLWithPath:src] getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
            if (!regular.boolValue) continue;
        }
        for (NSString *destDir in destDirs) {
            NSString *dst = [destDir stringByAppendingPathComponent:file];
            BOOL replacing = [fm fileExistsAtPath:dst];
            if (replacing && ![self _isBIOSFile:src newerThan:dst]) {
                continue;
            }
            NSError *copyError = nil;
            BOOL ok = replacing
                ? [self _replaceBIOSFile:dst withCopyOf:src error:&copyError]
                : [fm copyItemAtPath:src toPath:dst error:&copyError];
            if (!ok) {
                WLOG(@"ThinFrontend: _syncBIOSResources — failed to copy %@ → %@: %@",
                     file, destDir.lastPathComponent, copyError.localizedDescription);
            } else {
                ILOG(@"ThinFrontend: _syncBIOSResources — copied %@ → %@", file, destDir.lastPathComponent);
                copied++;
            }
        }
    }
    if (copied > 0) {
        ILOG(@"ThinFrontend: _syncBIOSResources — synced %lu file(s) from BIOSPath → %@",
             (unsigned long)copied, systemDir.lastPathComponent);
    }
}

/// Copy *src* beside *dst*, then swap it in, so a failed copy leaves the old file in place.
/// The new file keeps *src*'s metadata (including its modification date), so the next
/// sync sees the two as current and doesn't copy again.
- (BOOL)_replaceBIOSFile:(NSString *)dst withCopyOf:(NSString *)src error:(NSError **)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpName = [NSString stringWithFormat:@".%@.%@.tmp", dst.lastPathComponent, NSUUID.UUID.UUIDString];
    NSString *tmp = [dst.stringByDeletingLastPathComponent stringByAppendingPathComponent:tmpName];
    if (![fm copyItemAtPath:src toPath:tmp error:error]) {
        // A failed copy can leave a partial file; don't let those pile up across launches.
        [fm removeItemAtPath:tmp error:nil];
        return NO;
    }
    if (![fm replaceItemAtURL:[NSURL fileURLWithPath:dst]
                withItemAtURL:[NSURL fileURLWithPath:tmp]
               backupItemName:nil
                      options:NSFileManagerItemReplacementUsingNewMetadataOnly
             resultingItemURL:nil
                        error:error]) {
        [fm removeItemAtPath:tmp error:nil];
        return NO;
    }
    return YES;
}

/// YES when both paths are regular files and *src* was modified after *dst*.
- (BOOL)_isBIOSFile:(NSString *)src newerThan:(NSString *)dst {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary<NSFileAttributeKey, id> *srcAttrs = [fm attributesOfItemAtPath:src error:nil];
    NSDictionary<NSFileAttributeKey, id> *dstAttrs = [fm attributesOfItemAtPath:dst error:nil];
    if (![srcAttrs.fileType isEqualToString:NSFileTypeRegular] ||
        ![dstAttrs.fileType isEqualToString:NSFileTypeRegular]) {
        return NO;
    }
    NSDate *srcDate = srcAttrs.fileModificationDate;
    NSDate *dstDate = dstAttrs.fileModificationDate;
    return srcDate && dstDate && [srcDate compare:dstDate] == NSOrderedDescending;
}

// MARK: - MIDI routing (class-level, called from Swift MIDIDeviceManager observation)

/// Update the cached list of MIDI output destination endpoint refs.
/// Called from `PVThinLibretroCore+MIDI.swift` whenever `MIDIDeviceManager.selectedDestinationIDs`
/// or `destinations` changes. Thread-safe; may be called from any thread.
///
/// @param endpointRefs  Array of NSNumber wrapping MIDIEndpointRef (UInt32) values.
///                      Pass an empty array when the user selects "None".
+ (void)setMIDIOutputEndpoints:(NSArray<NSNumber *> *)endpointRefs {
#if PV_HAS_COREMIDI
    int n = (int)MIN((NSInteger)endpointRefs.count, (NSInteger)16);
    os_unfair_lock_lock(&s_midiDestCacheLock);
    for (int i = 0; i < n; i++) {
        s_midiCachedDests[i] = (MIDIEndpointRef)[endpointRefs[(NSUInteger)i] unsignedIntValue];
    }
    s_midiCachedDestCount = n;
    os_unfair_lock_unlock(&s_midiDestCacheLock);
    ILOG(@"ThinFrontend MIDI: output destinations updated (count=%d)", n);
#else
    (void)endpointRefs; // suppress unused-parameter warning on non-CoreMIDI builds
#endif
}

/// Turn all MIDI I/O on or off (the pause-menu "MIDI" toggle). Thread-safe.
/// Turning it off also discards any buffered input so stale bytes are not delivered
/// when MIDI is switched back on.
+ (void)setMIDIEnabled:(BOOL)enabled {
#if PV_HAS_COREMIDI
    atomic_store_explicit(&s_midiEnabled, enabled, memory_order_relaxed);
    if (!enabled) {
        os_unfair_lock_lock(&s_midiRingLock);
        atomic_store_explicit(&s_midiState.readReadPos, 0, memory_order_relaxed);
        atomic_store_explicit(&s_midiState.readWritePos, 0, memory_order_relaxed);
        os_unfair_lock_unlock(&s_midiRingLock);
    }
    ILOG(@"ThinFrontend MIDI: %@", enabled ? @"enabled" : @"disabled");
#else
    (void)enabled;
#endif
}

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
- (uintptr_t)currentEmuFBO {
    return (uintptr_t)_emuFBO;
}

/// Is the calling thread the emulation thread that built the FBO / drives retro_run?
/// Returns YES if we have not yet captured the emu thread (the safe default — keeps
/// the existing single-threaded path for cores that call the callbacks before the
/// first FBO setup) or if the current pthread equals the captured emu thread.
- (BOOL)callingThreadIsEmuThread {
    if (!_emuThreadHandleValid) {
        return YES;
    }
    return pthread_equal(pthread_self(), _emuThreadHandle) != 0;
}

/// Lazily provision a GL context for the core's OWN render thread.
///
/// EAGL current-context is per-thread. When the core spawns its own render thread
/// and calls the HW callbacks from it, that thread has no current context, so all
/// its GL calls silently no-op. Here we detect "foreign thread, no current context"
/// and make a dedicated sharegroup context current on it. We DON'T reuse _glContext:
/// a single EAGLContext can be current on only one thread at a time, and the emu
/// thread may still hold _glContext — so the foreign thread gets its own context in
/// the same sharegroup (textures/renderbuffers, incl. our IOSurface-backed color
/// texture, are shared; FBOs are not — handled in -hwFramebufferForCallingThread).
- (void)ensureGLContextCurrentOnCallingThread {
    if (!_hwRenderRequested || !_glContext) {
        return; // not a GLES HW core, or context not set up yet
    }
    if ([self callingThreadIsEmuThread]) {
        return; // emu thread already manages _glContext via runFrame
    }
    if ([EAGLContext currentContext] != nil) {
        return; // this thread already has some context current; respect it
    }

    // First time we've seen the core drive GL from its own thread.
    if (!_coreOwnsRenderThread) {
        _coreOwnsRenderThread = YES;
        ILOG(@"[GLES] core render thread detected (tid=%p) — switching to per-thread GL context ownership; emu-thread re-current disabled",
             (void *)pthread_self());
    }

    if (!_coreThreadGLContext) {
        _coreThreadGLContext = [[EAGLContext alloc] initWithAPI:_glContext.API
                                                     sharegroup:_glContext.sharegroup];
        if (!_coreThreadGLContext) {
            ELOG(@"[GLES] failed to create per-render-thread sharegroup context (tid=%p)",
                 (void *)pthread_self());
            return;
        }
    }
    if (![EAGLContext setCurrentContext:_coreThreadGLContext]) {
        ELOG(@"[GLES] failed to make per-render-thread context current (tid=%p)",
             (void *)pthread_self());
        return;
    }
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    ILOG(@"[GLES] made per-render-thread GL context current (tid=%p ctx=%p)",
         (void *)pthread_self(), (__bridge void *)_coreThreadGLContext);
}

/// Framebuffer resolver, dispatched by thread identity (see thin_hw_get_current_framebuffer).
///
/// Emu thread (non-threaded cores — the working path): return _emuFBO unchanged.
///
/// Core's own render thread (threaded cores): ensure that thread has a current
/// sharegroup context, then return a per-thread FBO that wraps the SAME shared
/// _emuColorTex / _emuDepthRB. FBOs are not shared across contexts in a sharegroup,
/// so we must create one against the foreign thread's context; but it attaches the
/// shared color texture, so the core renders into the same IOSurface the Metal
/// presenter blits — zero extra copy.
- (uintptr_t)hwFramebufferForCallingThread {
    if ([self callingThreadIsEmuThread]) {
        return (uintptr_t)_emuFBO;
    }

    // Foreign render thread.
    [self ensureGLContextCurrentOnCallingThread];
    if (!_coreThreadGLContext || [EAGLContext currentContext] != _coreThreadGLContext) {
        // Couldn't set up a per-thread context. Fall back to _emuFBO. NOTE: FBO
        // names are NOT shared across a sharegroup, so this name is only valid in
        // _glContext; it's meaningless in whatever foreign context is current here.
        // In practice this branch shouldn't trigger — per the libretro HW-render
        // contract the frontend owns the GL context, so the core doesn't bring its
        // own. Returning _emuFBO (vs 0) is the least-bad option if it ever does.
        WLOG(@"[GLES] hwFramebufferForCallingThread: no per-thread context (tid=%p) — returning emu FBO %u",
             (void *)pthread_self(), _emuFBO);
        return (uintptr_t)_emuFBO;
    }

    // Cross-thread IOSurface coherency: cores query the framebuffer once per frame
    // (libretro contract) BEFORE rendering the new frame, which means this call also
    // lands right AFTER the core finished issuing the previous frame's GL into our
    // shared color texture. Flush here — on the core's render thread, with its
    // context current — so those writes reach the IOSurface before the Metal
    // presenter (a different thread) samples it. Without a flush/fence, GL writes
    // from this thread aren't guaranteed visible to the presenter → tearing / stale
    // frames. glFlush (not glFinish) keeps it cheap; the presenter runs ~a frame
    // behind so a full sync isn't required.
    if (_coreThreadFBO != 0) {
        glFlush();
    }
    if (_emuColorTex == 0) {
        return (uintptr_t)0; // FBO setup hasn't produced a color texture yet
    }

    // (Re)build the per-thread FBO if missing or if the shared color texture changed
    // (resize tears down and recreates _emuColorTex).
    if (_coreThreadFBO == 0 || _coreThreadFBOColorTex != _emuColorTex) {
        if (_coreThreadFBO != 0) {
            glDeleteFramebuffers(1, &_coreThreadFBO);
            _coreThreadFBO = 0;
        }
        glGenFramebuffers(1, &_coreThreadFBO);
        glBindFramebuffer(GL_FRAMEBUFFER, _coreThreadFBO);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                               GL_TEXTURE_2D, _emuColorTex, 0);
        if (_emuDepthRB != 0) {
            GLenum attach = _hwRenderCallback.stencil ? GL_DEPTH_STENCIL_ATTACHMENT
                                                      : GL_DEPTH_ATTACHMENT;
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, attach, GL_RENDERBUFFER, _emuDepthRB);
        }
        GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
        if (status != GL_FRAMEBUFFER_COMPLETE) {
            ELOG(@"[GLES] per-thread FBO incomplete (status=0x%04x tid=%p) — returning emu FBO %u",
                 status, (void *)pthread_self(), _emuFBO);
            glDeleteFramebuffers(1, &_coreThreadFBO);
            _coreThreadFBO = 0;
            return (uintptr_t)_emuFBO;
        }
        _coreThreadFBOColorTex = _emuColorTex;
        glViewport(0, 0, (GLsizei)_fboWidth, (GLsizei)_fboHeight);
        ILOG(@"[GLES] built per-render-thread FBO %u wrapping shared color tex %u (%ux%u, tid=%p)",
             _coreThreadFBO, _emuColorTex, _fboWidth, _fboHeight, (void *)pthread_self());
    }
    return (uintptr_t)_coreThreadFBO;
}
#endif

- (instancetype)init {
    if ((self = [super init])) {
        _coreCallGate = [PVThinCoreCallGate new];
        _stateCallsReady.store(false);
        _teardownCompletedCleanly.store(false);
        // The app's generic pre-extraction (`handleArchives`) stays off: it runs
        // before the dylib is loaded, so it can't tell an arcade core that reads
        // its romset zip directly (MAME, FBNeo) from one that needs the ROM
        // pulled out. `startWithROMPath:` decides per core from
        // `valid_extensions` / `block_extract` instead — see
        // `ThinContentArchiveResolver`.
        self.extractArchive = NO;
        // Frames from this frontend are only ever presented through
        // PVMetalViewController.
        self.alwaysUseMetal = YES;
        _dylibHandle = NULL;
        memset(&_sym, 0, sizeof(_sym));
        memset(&_hwRenderCallback, 0, sizeof(_hwRenderCallback));
        _hwRenderRequested = NO;
        _retroPixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
        _coreOptions = [NSMutableDictionary dictionary];
        _coreOptionsDirty = NO;
        _optionsLock = OS_UNFAIR_LOCK_INIT;
        _cheevosBlockLock = OS_UNFAIR_LOCK_INIT;
        _coreOptionDefinitions = [NSMutableArray array];
        _coreOptionCategories = [NSMutableArray array];
        _coreOptionVisibility = [NSMutableDictionary dictionary];
        _controllerPortInfo = [NSMutableArray array];
        for (unsigned p = 0; p < THIN_MAX_PLAYERS; p++) {
            _portDeviceTypes[p] = RETRO_DEVICE_JOYPAD; // default
        }
        _serializationQuirks = 0;
        _hasDiskControl = NO;
        _hasDiskControlExt = NO;
        _hasPendingGeometry = NO;
        _messageInterfaceVersion = 0;
        _hasFrameTimeCallback = NO;
        _hasAudioCallback = NO;
        _keyboardEventCb = NULL;
        _speedMultiplier = 1.0;
        _videoBufferData = NULL;
        _videoBufferBytesPerRow = 0;
        memset(_joypadState, 0, sizeof(_joypadState));
        memset(_analogState, 0, sizeof(_analogState));
        memset(_keyState, 0, sizeof(_keyState));
        _mouseRelX = 0;
        _mouseRelY = 0;
        _mouseButtons = 0;
        _mouseButtonsLatched = 0;
        _mouseButtonsReported = 0;
        _pointerX = 0;
        _pointerY = 0;
        _pointerPressed = false;
        _audioPaused = NO;
        // Peripheral interfaces
#if PV_HAS_COREMOTION
        _motionManager = nil;
        _accelerometerActive = NO;
        _gyroscopeActive = NO;
#endif
        _sensorAccelX = _sensorAccelY = _sensorAccelZ = 0.0f;
        _sensorGyroX = _sensorGyroY = _sensorGyroZ = 0.0f;
        _sensorIlluminance = 0.0f;
        _hasCameraCallback = NO;
#if (TARGET_OS_IOS && !TARGET_OS_TV) || TARGET_OS_MACCATALYST
        // Enable battery monitoring once so env 77 (GET_DEVICE_POWER) can read
        // the current level without setting the flag on every callback invocation.
        UIDevice.currentDevice.batteryMonitoringEnabled = YES;
#endif
#if PV_HAS_CORELOCATION
        _locationManager = nil;
        _locationActive = NO;
        _lastLatitude = _lastLongitude = 0.0;
        _lastHorizAccuracy = _lastVertAccuracy = 0.0;
        _locationUpdatedSinceLastRead = NO;
#endif
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
        _glContext = nil;
        _glShareContext = nil;
        _ioSurface = NULL;
        _emuFBO = 0;
        _emuColorTex = 0;
        _emuDepthRB = 0;
#endif
#if HAVE_VULKAN
        _vulkanLibrary = NULL;
        _vulkanInstance = NULL;
        _vulkanDevice = NULL;
        _vulkanQueue = NULL;
        _vulkanPhysicalDevice = NULL;
        memset(&_vulkanRenderInterface, 0, sizeof(_vulkanRenderInterface));
        _vulkanQueueLock = OS_UNFAIR_LOCK_INIT;
        _hwSharedContext = NO;
        _vkGetInstanceProcAddr = NULL;
        _vkGetDeviceProcAddr = NULL;
        _vkCreateInstance = NULL;
        _vkDestroyInstance = NULL;
        _vkEnumeratePhysicalDevices = NULL;
        _vkCreateDevice = NULL;
        _vkDestroyDevice = NULL;
        _vkGetDeviceQueue = NULL;
        _vkQueueSubmit = NULL;
        _vkQueueWaitIdle = NULL;
        _vkGetMTLTextureMVK = NULL;
        _vkExportMetalObjectsEXT = NULL;
        _vulkanSignalSemaphore = VK_NULL_HANDLE;
        _vulkanPendingCmdBufCount = 0;
        _vulkanCurrentVkImage = VK_NULL_HANDLE;
        _vulkanHasCurrentImage = NO;
        _vulkanNegotiationInterface = NULL;
        _vulkanCoreOwnsDevice = NO;
        _vulkanContextDeferred = NO;
        _vulkanQueueFamilyIndex = 0;
        _vulkanWaitSemaphoreCount = 0;
        _vulkanExtMetalObjectsEnabled = NO;
#endif
    }
    return self;
}

- (void)dealloc {
    _deallocating = YES;
    [self stopEmulation];
    [self unloadCore];
#if HAVE_RCHEEVOS
    if (_rcClient) {
        rc_client_destroy(_rcClient);
        _rcClient = NULL;
    }
#endif
    if (_videoBufferData) { free(_videoBufferData); _videoBufferData = NULL; }
    if (_systemDirCString)    { free(_systemDirCString);    _systemDirCString = NULL; }
    if (_saveDirCString)      { free(_saveDirCString);      _saveDirCString = NULL; }
    if (_coreAssetsDirCString){ free(_coreAssetsDirCString);_coreAssetsDirCString = NULL; }
    if (_libretroPathCString) { free(_libretroPathCString); _libretroPathCString = NULL; }
    // Peripheral cleanup
#if PV_HAS_COREMOTION
    if (_motionManager) {
        [_motionManager stopAccelerometerUpdates];
        [_motionManager stopGyroUpdates];
        _motionManager = nil;
    }
#endif
#if PV_HAS_CORELOCATION
    if (_locationManager) {
        [_locationManager stopUpdatingLocation];
        _locationManager = nil;
    }
#endif
}

// ---------------------------------------------------------------------------
// MARK: - Core loading via dlopen
// ---------------------------------------------------------------------------

- (BOOL)loadCoreAtPath:(NSString *)corePath error:(NSError **)error {
    if (_dylibHandle) {
        [self unloadCore];
    }

    // `dlopen` of a path that is already loaded hands back the SAME image, so a
    // core whose previous session never finished tearing down (see
    // -stopEmulation) would be re-initialised over globals that are still in
    // use — or, for a core wedged on its own mutex, hang the new boot. Refuse
    // until that teardown finishes.
    if (thin_core_path_is_wedged(corePath)) {
        ELOG(@"ThinFrontend: refusing to load %@ — its previous session is still tearing down",
             corePath.lastPathComponent);
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:kThinErrorCodeCoreStillTearingDown
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         @"The previous game on this core is still shutting down. "
                                         @"Try again in a moment, or restart the app."}];
        }
        return NO;
    }

#if !TARGET_OS_MACCATALYST && (TARGET_OS_IOS || TARGET_OS_TV)
    if (@available(iOS 17.4, tvOS 17.4, *)) {
        // Supported by the mobile ARMSX2 binary.
    } else if ([self.coreIdentifier isEqualToString:@"armsx2.libretro.framework"]) {
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend" code:404
                                     userInfo:@{NSLocalizedDescriptionKey: @"ARMSX2 requires iOS or tvOS 17.4 or later."}];
        }
        return NO;
    }
#endif
    // These builds can allocate executable memory in static constructors, before retro_init.
    if (([self.coreIdentifier isEqualToString:@"armsx2.libretro.framework"] ||
         [self.coreIdentifier isEqualToString:@"pcsx2.libretro.framework"] ||
         [self.coreIdentifier isEqualToString:@"cemu.libretro.framework"] ||
         [self.coreIdentifier isEqualToString:@"rpcs3.libretro.framework"]) && !pvjit_acquired()) {
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend" code:403
                                     userInfo:@{NSLocalizedDescriptionKey: @"This core requires JIT. Enable JIT before launching a game."}];
        }
        return NO;
    }

    ILOG(@"ThinFrontend: loading core at %@", corePath);
    _loadedCorePath = [corePath copy];
    _dylibHandle = dlopen(corePath.UTF8String, RTLD_LOCAL | RTLD_LAZY);
    if (!_dylibHandle) {
        NSString *reason = [NSString stringWithUTF8String:(dlerror() ?: "unknown error")];
        ELOG(@"ThinFrontend: dlopen failed: %@", reason);
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: reason}];
        }
        return NO;
    }

    // Resolve required symbols
    THIN_RESOLVE(_sym, _dylibHandle, retro_init);
    THIN_RESOLVE(_sym, _dylibHandle, retro_deinit);
    THIN_RESOLVE(_sym, _dylibHandle, retro_api_version);
    THIN_RESOLVE(_sym, _dylibHandle, retro_get_system_info);
    THIN_RESOLVE(_sym, _dylibHandle, retro_get_system_av_info);
    THIN_RESOLVE(_sym, _dylibHandle, retro_load_game);
    THIN_RESOLVE(_sym, _dylibHandle, retro_unload_game);
    THIN_RESOLVE(_sym, _dylibHandle, retro_run);
    THIN_RESOLVE(_sym, _dylibHandle, retro_reset);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_environment);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_video_refresh);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_audio_sample);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_audio_sample_batch);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_input_poll);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_input_state);
    THIN_RESOLVE(_sym, _dylibHandle, retro_set_controller_port_device);
    THIN_RESOLVE(_sym, _dylibHandle, retro_serialize_size);
    THIN_RESOLVE(_sym, _dylibHandle, retro_serialize);
    THIN_RESOLVE(_sym, _dylibHandle, retro_unserialize);
    THIN_RESOLVE(_sym, _dylibHandle, retro_cheat_reset);
    THIN_RESOLVE(_sym, _dylibHandle, retro_cheat_set);
    THIN_RESOLVE(_sym, _dylibHandle, retro_get_memory_data);
    THIN_RESOLVE(_sym, _dylibHandle, retro_get_memory_size);

    // All symbols called unconditionally in startWithROMPath: must be present.
    // Checking only retro_init/retro_set_environment/retro_run is insufficient because
    // startWithROMPath: also calls all retro_set_* callback setters and retro_load_game.
    BOOL missingRequired = !_sym.retro_init
        || !_sym.retro_deinit
        || !_sym.retro_set_environment
        || !_sym.retro_set_video_refresh
        || !_sym.retro_set_audio_sample
        || !_sym.retro_set_audio_sample_batch
        || !_sym.retro_set_input_poll
        || !_sym.retro_set_input_state
        || !_sym.retro_load_game
        || !_sym.retro_unload_game
        || !_sym.retro_run;
    if (missingRequired) {
        NSString *reason = @"Core missing required retro_* symbols (init/deinit/load_game/run/set_* callbacks)";
        ELOG(@"ThinFrontend: %@", reason);
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: reason}];
        }
        [self unloadCore];
        return NO;
    }

    // Read system info immediately (does not require retro_init)
    if (_sym.retro_get_system_info) {
        _sym.retro_get_system_info(&_rawSystemInfo);
        ILOG(@"ThinFrontend: loaded core '%s' v%s ext=%s",
             _rawSystemInfo.library_name,
             _rawSystemInfo.library_version,
             _rawSystemInfo.valid_extensions ?: "");
    }

    return YES;
}

- (void)unloadCore {
    _loadedCorePath = nil;
    if (_dylibHandle) {
        ILOG(@"ThinFrontend: unloading core dylib");
        Dl_info coreImage;
        if (_sym.retro_init && dladdr((const void *)_sym.retro_init, &coreImage)) {
            pv_perf_unregister_image(coreImage.dli_fbase);
        }
        dlclose(_dylibHandle);
        _dylibHandle = NULL;
        memset(&_sym, 0, sizeof(_sym));
    }
}

// ---------------------------------------------------------------------------
// MARK: - Core lifecycle
// ---------------------------------------------------------------------------

/// Wall-clock budgets for the two blocking waits inside `startWithROMPath:`.
///
/// `startWithROMPath:` runs synchronously inside `-[PVThinLibretroFrontend
/// startEmulation]`, which `PVEmulatorCore.startEmulation()` (`@MainActor`)
/// invokes on the MAIN THREAD. Every wait in here therefore blocks the main
/// run loop, and FrontBoard kills the app with `0x8BADF00D` ("failed to
/// terminate gracefully after 5.0s") if a suspend/terminate request lands
/// while we are stuck. The waits used to be a flat 30 s (iCloud) and 10 s
/// (blocking core) — both are unconditional watchdog kills on main.
///
/// The budget is therefore chosen per calling thread: an off-main caller keeps
/// the generous timeout, a main-thread caller always answers the system well
/// inside the 5 s window and surfaces a retryable NSError instead. For the
/// iCloud case that is close to free — `PVEmulatorViewController.createEmulator()`
/// already rejects un-materialised iCloud placeholders before the core is ever
/// started, so this wait is a second line of defence, not the primary one.
static const NSTimeInterval kThinICloudWaitMainThread       = 2.0;
static const NSTimeInterval kThinICloudWaitOffMainThread    = 30.0;
static const NSTimeInterval kThinICloudWaitPollInterval     = 0.1;
static const NSTimeInterval kThinBlockingLoadWaitMainThread    = 4.0;
static const NSTimeInterval kThinBlockingLoadWaitOffMainThread = 10.0;

/// Per-frame budget for `-runFrame`'s wait on a blocking core's next frame.
///
/// This is NOT a "give the core longer to finish" timeout — it is the maximum
/// time the emulation thread may hold `@synchronized(self)` and the bridge's
/// frame-execution lock. `-[PVCoreObjCBridge setPauseEmulation:]` no longer takes
/// the monitor on main, but it still waits (bounded, 250 ms) for the in-flight
/// frame to end so a save state right after a pause can't overlap `retro_run`;
/// a wait of `DISPATCH_TIME_FOREVER` under it would make every pause eat that
/// full timeout, and any other main-side `@synchronized(self)` would hang the
/// app outright. Expiring costs nothing: no extra tick is banked (see
/// `_blockingTickOutstanding`), the lock is released so main can make progress,
/// and the next loop iteration resumes the wait — the frame is picked up
/// whenever it actually arrives.
static const NSTimeInterval kThinBlockingFrameWait = 0.010;

/// Caches subdirectory that zipped games are extracted into for cores that
/// can't read the archive (see `ThinContentArchiveResolver`).
static NSString * const kThinArchiveExtractionDirectory = @"ThinLibretroContent";

/// Tear down a core that has been `retro_init`ed but whose content load failed.
///
/// Every early exit in `startWithROMPath:` used to call `_sym.retro_deinit()`
/// directly WITHOUT setting `_coreDeinited`. The subsequent `-stopEmulation`
/// (from the view controller's teardown, or from `-dealloc`) then saw
/// `_coreDeinited == NO` and ran the FULL teardown a second time —
/// `context_destroy`, `retro_unload_game` and `retro_deinit` against a core
/// that is already deinitialised. For flycast that second pass executes inside
/// the dylib on the main thread, which is both a crash and a main-thread-wedge
/// hazard. Routing every abort through here makes the `_coreDeinited` guard in
/// `-stopEmulation` do its job.
///
/// @param unloadGame `YES` only when `retro_load_game` actually succeeded and we
///        are aborting afterwards (the Vulkan-context path). `NO` on every path
///        where no content is loaded, and on the blocking-core timeout where
///        `retro_load_game` is still executing on `_blockingCoreThread`.
- (void)_abortStartAfterRetroInitUnloadingGame:(BOOL)unloadGame {
    if (_coreDeinited) { return; }
    _audioPaused = YES;
    // Deliberately do NOT invoke `context_destroy` here, unlike -stopEmulation.
    // That teardown runs after a session where `context_reset` actually fired;
    // on an aborted load it may never have (see `_vulkanContextDeferred` and the
    // deferred-reset path below), and calling destroy without a prior reset is
    // out of libretro contract — for some cores a null deref inside the dylib.
    // Clearing the pointer keeps `teardownHardwareContext` (called below) from
    // calling it either: `retro_deinit` releases the core's resources, and
    // teardown then releases only OURS.
    _hwRenderCallback.context_destroy = NULL;
    if (unloadGame && _sym.retro_unload_game) {
        _sym.retro_unload_game();
    }
    if (_sym.retro_deinit) {
        _sym.retro_deinit();
    }
    _coreDeinited = YES;
    // Release anything the environment callbacks allocated during the failed
    // load. -stopEmulation normally frees these, but it now early-returns on
    // `_coreDeinited`, so they would leak for the lifetime of the process.
    if (_netpacketCallback) {
        free(_netpacketCallback);
        _netpacketCallback = NULL;
    }
    if (_memoryMapDescriptors) {
        free(_memoryMapDescriptors);
        _memoryMapDescriptors = NULL;
        _memoryMapCount = 0;
    }
    if (_videoBufferData) {
        free(_videoBufferData);
        _videoBufferData = NULL;
    }
    // `context_destroy` is already NULL, so this releases only OUR GL/Vulkan
    // objects and can no longer call back into the deinitialised core.
    [self teardownHardwareContext];
    _thinCurrentTLS = nil;
    if (s_thinHWActive == self) {
        s_thinHWActive = nil;
    }
    // Deliberately NOT done here: `saveBatterySaveData`. Flushing SRAM after a
    // failed load would overwrite a good save file with whatever the core left
    // in memory.
}

- (BOOL)startWithROMPath:(NSString *)romPath error:(NSError **)error {
    if (!_dylibHandle) {
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"No core loaded — call loadCoreAtPath:error: first"}];
        }
        return NO;
    }

    ILOG(@"ThinFrontend: startWithROMPath[%@] begin path=%@",
         self.coreIdentifier ?: @"?", romPath.lastPathComponent);

    if ([self.coreIdentifier isEqualToString:@"armsx2.libretro.framework"]) {
        // Keep user-provided resources intact. The packaged shaders and GameIndex are
        // required even when the BIOS is already in the core's nested directory.
        NSString *root = [[self _systemSpecificDirectory] stringByAppendingPathComponent:@"pcsx2"];
        NSString *destination = [root stringByAppendingPathComponent:@"resources"];
        NSFileManager *files = NSFileManager.defaultManager;
        if (!root || ![files createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        if (![files fileExistsAtPath:destination]) {
            NSString *framework = _loadedCorePath.stringByDeletingLastPathComponent;
#if TARGET_OS_MACCATALYST
            framework = [framework stringByAppendingPathComponent:@"Resources"];
#endif
            NSString *source = [framework stringByAppendingPathComponent:@"ARMSX2Resources"];
            if (![files copyItemAtPath:source toPath:destination error:error]) return NO;
        }
    }

    // A new session may call into the core again. Nothing can be inside the
    // gate here: the emulation loop is not running yet, and -startEmulation
    // refuses to boot while a previous teardown of this instance is in flight.
    _stateCallsReady.store(false);
    [_coreCallGate reopen];

    // Clear any hint / error captured from a previous load attempt so a fresh
    // failure surfaces only the current attempt's diagnostics (if any).
    s_lastBiosHint[0] = '\0';
    s_lastCoreError[0] = '\0';
#if HAVE_VULKAN
    _vulkanContextSetupFailed = NO;
#endif

    // Install TLS pointer for C callbacks
    _thinCurrentTLS = self;
    // Install the non-thread-local fallback so HW-render callbacks invoked from a
    // core's OWN render thread (where _thinCurrentTLS is nil) can still resolve us.
    s_thinHWActive = self;
    _romPath = [romPath copy];

    // Wire callbacks before retro_init
    _sym.retro_set_environment(thin_environment);
    _sym.retro_set_video_refresh(thin_video_refresh);
    _sym.retro_set_audio_sample(thin_audio_sample);
    _sym.retro_set_audio_sample_batch(thin_audio_sample_batch);
    _sym.retro_set_input_poll(thin_input_poll);
    _sym.retro_set_input_state(thin_input_state);

    const CFTimeInterval _tInit0 = CACurrentMediaTime();
    ILOG(@"ThinFrontend: calling retro_init");
    _sym.retro_init();
    ILOG(@"ThinFrontend: retro_init done (%.2fs)", CACurrentMediaTime() - _tInit0);
    _coreDeinited = NO;

    // Options are declared by now and unread until retro_load_game — see
    // `afterCoreInitBlock`.
    if (self.afterCoreInitBlock) {
        self.afterCoreInitBlock();
    }

    // NOTE: flycast's threaded renderer is a known hazard on iOS — its
    // VRAM signal handler can deadlock against the renderer thread's
    // std::mutex. We previously forced reicast_threaded_rendering=disabled
    // here, but the performance cost outweighed the safety win. The
    // exception trampoline + std::set_terminate handler will catch most
    // resulting throws; the rest are accepted as a known limitation.

    // NOTE: Do NOT call retro_get_system_av_info before retro_load_game.
    // The libretro API requires content to be loaded first; many cores
    // (e.g. mGBA) store per-game state in globals that are NULL until
    // retro_load_game, so calling retro_get_system_av_info early causes
    // a NULL-pointer dereference crash.

    // Sync BIOS files from the core's BIOSPath (where Provenance stores
    // user-imported BIOS files, e.g. <docs>/BIOS/com.provenance.saturn/)
    // into the system-specific directory (e.g. <docs>/System/Saturn/)
    // so that libretro cores can find them at runtime.
    [self _syncBIOSResources];

    // Ensure the save directory exists before retro_load_game. Saturn cores
    // (Beetle Saturn, yabasanshiro) write their backup/internal RAM file
    // straight into the save dir during load; if the directory is missing the
    // file create fails and the Saturn BIOS reports "system memory is not ready
    // for use". GET_SAVE_DIRECTORY also creates it, but some cores resolve the
    // path before content load or bypass the env call, so do it here too.
    NSString *saveDirToEnsure = self.batterySavesPath ?: _savePath;
    if (saveDirToEnsure.length > 0) {
        NSError *saveDirErr = nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:saveDirToEnsure
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&saveDirErr];
        if (saveDirErr) {
            WLOG(@"ThinFrontend: could not create save dir %@: %@",
                 saveDirToEnsure, saveDirErr.localizedDescription);
        }
    }

    // Native zip cores (valid_extensions / the .info file lists `zip`) get the
    // archive. A single small ROM is inflated into memory. Everything else is
    // unpacked into the cache and reused. See ThinContentArchiveResolver.
    NSString *extractionRoot = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
                                stringByAppendingPathComponent:kThinArchiveExtractionDirectory];
    NSString *infoExtensions = [PVThinContentArchiveResolver supportedExtensionsBesideDylib:_loadedCorePath];
    PVThinResolvedContent *resolved = [PVThinContentArchiveResolver resolveContentAtPath:romPath
                                                                        validExtensions:_rawSystemInfo.valid_extensions ? @(_rawSystemInfo.valid_extensions) : nil
                                                                         infoExtensions:infoExtensions
                                                                           blockExtract:_rawSystemInfo.block_extract
                                                                           needFullPath:_rawSystemInfo.need_fullpath
                                                                           forceExtract:NO
                                                                         extractionRoot:extractionRoot];
    _contentPath = resolved.path;
    NSString *contentPath = _contentPath;

    // Load content
    struct retro_game_info gameInfo = {0};
    NSData *romData = resolved.data;

    if (!_rawSystemInfo.need_fullpath) {
        if (!romData) {
            romData = [NSData dataWithContentsOfFile:contentPath];
        }
        if (!romData) {
            ELOG(@"ThinFrontend: could not read ROM at %@", contentPath);
            if (error) {
                *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                             code:4
                                         userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Cannot read ROM: %@", contentPath]}];
            }
            [self _abortStartAfterRetroInitUnloadingGame:NO];
            return NO;
        }
        gameInfo.data = romData.bytes;
        gameInfo.size = romData.length;
    }

    // For fullpath cores (e.g. PPSSPP) the core opens the file ITSELF by path, so
    // we never read it above — meaning an empty/unmaterialized file slips through and
    // the core boots nothing ("[BOOT] File is empty" → runaway CPU → crash). Validate
    // it here. The common cause is an iCloud-dataless placeholder (the ROM isn't
    // downloaded locally); memory-loaded cores avoid this because dataWithContentsOfFile
    // forces the download. So force materialization, then fail gracefully if still empty.
    if (_rawSystemInfo.need_fullpath) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSURL *romURL = [NSURL fileURLWithPath:contentPath];

        NSNumber *isUbiquitous = nil;
        [romURL getResourceValue:&isUbiquitous forKey:NSURLIsUbiquitousItemKey error:nil];
        NSString *dlStatus = nil;
        [romURL getResourceValue:&dlStatus forKey:NSURLUbiquitousItemDownloadingStatusKey error:nil];
        unsigned long long sz = [[fm attributesOfItemAtPath:contentPath error:nil][NSFileSize] unsignedLongLongValue];
        ILOG(@"ThinFrontend: fullpath content %@ — size=%llu ubiquitous=%@ dlStatus=%@",
             contentPath, sz, isUbiquitous, dlStatus);

        BOOL needsDownload = isUbiquitous.boolValue &&
            dlStatus && ![dlStatus isEqualToString:NSURLUbiquitousItemDownloadingStatusCurrent];
        if (needsDownload || sz == 0) {
            ILOG(@"ThinFrontend: content not materialized — requesting iCloud download for %@", contentPath);
            [fm startDownloadingUbiquitousItemAtURL:romURL error:nil];
            // Wait for materialization, but NEVER long enough on the main thread to
            // miss a suspend/terminate request (0x8BADF00D). The download keeps
            // running in the background after we bail, so a retry usually succeeds.
            const NSTimeInterval waitBudget = [NSThread isMainThread]
                ? kThinICloudWaitMainThread
                : kThinICloudWaitOffMainThread;
            CFTimeInterval t0 = CACurrentMediaTime();
            while (CACurrentMediaTime() - t0 < waitBudget) {
                [NSThread sleepForTimeInterval:kThinICloudWaitPollInterval];
                [romURL removeCachedResourceValueForKey:NSURLUbiquitousItemDownloadingStatusKey];
                dlStatus = nil;
                [romURL getResourceValue:&dlStatus forKey:NSURLUbiquitousItemDownloadingStatusKey error:nil];
                sz = [[fm attributesOfItemAtPath:contentPath error:nil][NSFileSize] unsignedLongLongValue];
                if (sz > 0 && (!dlStatus || [dlStatus isEqualToString:NSURLUbiquitousItemDownloadingStatusCurrent])) break;
            }
            ILOG(@"ThinFrontend: after download wait — size=%llu dlStatus=%@", sz, dlStatus);
        }

        if (sz == 0 || ![fm fileExistsAtPath:contentPath]) {
            ELOG(@"ThinFrontend: content file empty/unavailable at %@ — aborting load (avoids core boot-from-empty crash)", contentPath);
            if (error) {
                *error = [NSError errorWithDomain:@"PVThinLibretroFrontend" code:6
                    userInfo:@{NSLocalizedDescriptionKey:
                        @"Game file is empty or not downloaded. If it's in iCloud, make sure it's fully downloaded, then try again."}];
            }
            [self _abortStartAfterRetroInitUnloadingGame:NO];
            return NO;
        }
    }

    gameInfo.path = contentPath.UTF8String;

    // Detect blocking cores (those that run their own loop inside retro_load_game).
    // These cores never return from retro_load_game; instead they call video_refresh
    // internally. We run them on a background thread and use semaphores to sync.
    //
    // The list is EMPTY, and adding to it needs evidence from the core's own
    // `libretro.c` — not from the symptom. prboom was listed here from
    // 6550882ad3 on the premise that it "runs its own game loop inside
    // retro_load_game and never returns". It does not: upstream
    // libretro-prboom's `retro_load_game` ends with
    //
    //     // Run few cycles to finish init.
    //     for (i = 0; i < 3; i++)
    //       D_DoomLoop();
    //
    // and then RETURNS, and the core exports an ordinary per-frame `retro_run`
    // that calls `D_DoomLoop()` once. Those 3 init cycles each render a frame,
    // which is what made it look like a self-driving core.
    //
    // Treating it as blocking is what broke DOOM: the first init frame parked
    // the core inside `video_refresh` on `_blockingCoreTick`, the emulation loop
    // ticked out the remaining two, `retro_load_game` returned, the core thread
    // exited — and `-runFrame`'s blocking branch never calls `retro_run`, so the
    // game showed 3 frames of its opening and then could never advance. Worse,
    // the branch used to wait on `_blockingFrameReady` forever while holding
    // `@synchronized(self)`, so the next main-thread pause request hung the whole
    // app. A core with a real `retro_run` must use the ordinary path.
    static NSSet<NSString *> *blockingCoreLibNames = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        blockingCoreLibNames = [NSSet set];
    });
    NSString *dylibLastComponent = [[self.coreIdentifier componentsSeparatedByString:@"."] firstObject] ?: @"";
    _isBlockingCore = [blockingCoreLibNames containsObject:dylibLastComponent];

    bool loaded = NO;
    if (_isBlockingCore) {
        ILOG(@"ThinFrontend: blocking core detected (%@) — running on background thread", self.coreIdentifier);
        _blockingFrameReady = dispatch_semaphore_create(0);
        _blockingCoreTick   = dispatch_semaphore_create(0);
        // Fresh handshake ledger — this instance may be booting a second game.
        _blockingTickOutstanding = NO;
        _blockingCoreExitLogged  = NO;
        // Keep data/path alive for the core thread's entire lifetime.
        // _blockingROMPath retains the NSString so the UTF8String pointer in
        // _blockingGameInfo.path remains valid after startWithROMPath: returns.
        _blockingROMData = romData;
        _blockingROMPath = contentPath;
        _blockingGameInfo = gameInfo;

        _blockingCoreThread = [[NSThread alloc] initWithTarget:self
                                                     selector:@selector(_blockingCoreThread)
                                                       object:nil];
        _blockingCoreThread.name = @"PVThinLibretro-BlockingCore";
        _blockingCoreThread.stackSize = kThinLifecycleThreadStackSize;
        [_blockingCoreThread start];

        // Wait for the first video_refresh call (= first frame produced). On the
        // main thread the budget must stay inside the FrontBoard 5 s terminate
        // window — a 10 s block there is an unconditional 0x8BADF00D kill.
        const NSTimeInterval blockingBudget = [NSThread isMainThread]
            ? kThinBlockingLoadWaitMainThread
            : kThinBlockingLoadWaitOffMainThread;
        const long timeoutNs = (long)(blockingBudget * NSEC_PER_SEC);
        long waitResult = dispatch_semaphore_wait(_blockingFrameReady,
                                                   dispatch_time(DISPATCH_TIME_NOW, timeoutNs));
        if (waitResult != 0) {
            ELOG(@"ThinFrontend: blocking core timed out during retro_load_game");
            if (error) {
                *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                             code:5
                                         userInfo:@{NSLocalizedDescriptionKey: @"retro_load_game timed out (blocking core)"}];
            }
            // The core thread is NOT joined here: a core that timed out never
            // reached video_refresh, so it is still inside retro_load_game rather
            // than parked on _blockingCoreTick, and joining would add another
            // unbounded main-thread wait. It is also deliberately NOT signalled —
            // that would only bank a semaphore count that lets it run concurrently
            // with retro_deinit. (`-stopEmulation`'s 3 s join is skipped for this
            // instance now that `_coreDeinited` is set: the trade is no join, but
            // also no second retro_deinit on an already-deinitialised core.)
            [self _abortStartAfterRetroInitUnloadingGame:NO];
            return NO;
        }
        loaded = YES;  // if we got a frame, load succeeded
    } else {
        const CFTimeInterval _tLoad0 = CACurrentMediaTime();
        /// [PPSSPP-DIAG] Add a PSP-gated log so a tester running PPSSPP via
        /// the thin frontend can grep with the same prefix as the full RA
        /// path. The unconditional ILOGs below remain for all cores.
        BOOL diagThinIsPPSSPP = NO;
        if (_rawSystemInfo.library_name && _rawSystemInfo.library_name[0]) {
            NSString *libName = [NSString stringWithUTF8String:_rawSystemInfo.library_name];
            diagThinIsPPSSPP = [[libName lowercaseString] containsString:@"ppsspp"];
        }
        if (diagThinIsPPSSPP) {
            ILOG(@"[PPSSPP-DIAG] ThinFrontend: about to call retro_load_game library_name=%s need_fullpath=%d romSize=%zu",
                 _rawSystemInfo.library_name, _rawSystemInfo.need_fullpath, (size_t)romData.length);
        }
        ILOG(@"ThinFrontend: calling retro_load_game (need_fullpath=%d, romSize=%zu)",
             _rawSystemInfo.need_fullpath, (size_t)romData.length);
        // Mark the re-entrant window: any context_reset requested during this call
        // (via the Vulkan negotiation path) is deferred until load returns, because
        // the core hasn't assigned its global graphics-context pointer yet.
#if HAVE_VULKAN
        _inRetroLoadGame = YES;
#endif
        loaded = _sym.retro_load_game(&gameInfo);
#if HAVE_VULKAN
        _inRetroLoadGame = NO;
#endif
        ILOG(@"ThinFrontend: retro_load_game returned %d (%.2fs)",
             loaded, CACurrentMediaTime() - _tLoad0);
        if (diagThinIsPPSSPP) {
            ILOG(@"[PPSSPP-DIAG] ThinFrontend: retro_load_game returned %d (%.2fs)",
                 loaded, CACurrentMediaTime() - _tLoad0);
        }
    }

    // The archive was passed through (the core lists `zip`, or it never said
    // which extensions it accepts) and the core rejected it. Unpack and try
    // once. Arcade romsets are not retried; see ThinContentArchiveResolver.
    if (!loaded && resolved.retryUncompressedOnFailure && !_isBlockingCore) {
        ILOG(@"ThinFrontend: archive load failed; extracting and retrying once");
        PVThinResolvedContent *retry = [PVThinContentArchiveResolver resolveContentAtPath:romPath
                                                                          validExtensions:_rawSystemInfo.valid_extensions ? @(_rawSystemInfo.valid_extensions) : nil
                                                                           infoExtensions:infoExtensions
                                                                             blockExtract:_rawSystemInfo.block_extract
                                                                             needFullPath:_rawSystemInfo.need_fullpath
                                                                             forceExtract:YES
                                                                           extractionRoot:extractionRoot];
        // The in-memory path string matches the cache file written on retry, so
        // a path compare alone would skip the second load. A new path, or a
        // memory buffer replaced by a real file, is worth trying.
        BOOL pathChanged = ![retry.path isEqualToString:contentPath];
        BOOL memoryBecameFile = resolved.data != nil && retry.data == nil;
        if (retry.path.length > 0 && (pathChanged || memoryBecameFile)) {
            _contentPath = retry.path;
            contentPath = _contentPath;
            romData = retry.data;
            if (!romData && !_rawSystemInfo.need_fullpath) {
                romData = [NSData dataWithContentsOfFile:contentPath];
            }
            memset(&gameInfo, 0, sizeof(gameInfo));
            gameInfo.path = contentPath.UTF8String;
            if (!_rawSystemInfo.need_fullpath && romData) {
                gameInfo.data = romData.bytes;
                gameInfo.size = romData.length;
            }
            if (_rawSystemInfo.need_fullpath || romData) {
#if HAVE_VULKAN
                _inRetroLoadGame = YES;
#endif
                loaded = _sym.retro_load_game(&gameInfo);
#if HAVE_VULKAN
                _inRetroLoadGame = NO;
#endif
                ILOG(@"ThinFrontend: uncompressed retry returned %d (%@)",
                     loaded, contentPath.lastPathComponent);
            }
        }
    }

    if (!loaded) {
        ELOG(@"ThinFrontend: retro_load_game returned false");
        if (error) {
            // Prefer the BIOS/system-file hint (it names an actionable missing
            // file); otherwise fall back to whatever the core last reported, so
            // the dialog always carries the core's own reason instead of a bare
            // "retro_load_game failed".
            const char *reason = (s_lastBiosHint[0] != '\0') ? s_lastBiosHint
                               : (s_lastCoreError[0] != '\0') ? s_lastCoreError
                               : NULL;
            NSString *hint = reason ? [NSString stringWithUTF8String:reason] : nil;
            NSString *desc = hint
                ? [NSString stringWithFormat:@"retro_load_game failed: %@", hint]
                : @"retro_load_game failed";
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            info[NSLocalizedDescriptionKey] = desc;
            if (hint) {
                info[NSLocalizedFailureReasonErrorKey] = hint;
            }
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:5
                                     userInfo:info];
        }
        [self _abortStartAfterRetroInitUnloadingGame:NO];
        return NO;
    }

#if HAVE_VULKAN
    /// Fallback: if the core didn't set a negotiation interface (so the deferred
    /// context wasn't finalized inside SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE),
    /// finalize now using the frontend-created device.
    if (_vulkanContextDeferred) {
        [self finalizeVulkanContextDeferred];
    }
    // Covers both finalize sites: the fallback just above, and the one inside the
    // SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE env call during retro_load_game
    // (PPSSPP's path). That env call still returns true on failure and clears
    // `_vulkanContextDeferred`, so only this flag records that there is no Vulkan
    // device and no context_reset. Carrying on would let the core's first retro_run
    // reach its GPU init with no draw context (black screen, shutdown or crash).
    if (_vulkanContextSetupFailed) {
        ELOG(@"ThinFrontend: aborting load — the core requested a Vulkan HW context but "
             @"Vulkan setup via MoltenVK failed (see the preceding ThinFrontend log lines "
             @"for the failing step)");
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:6
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"Vulkan context setup failed",
                NSLocalizedFailureReasonErrorKey:
                    @"This core renders with Vulkan, but no Vulkan device could be created "
                    @"through MoltenVK.",
            }];
        }
        // retro_load_game succeeded on this path, so the content must be
        // unloaded before retro_deinit.
        [self _abortStartAfterRetroInitUnloadingGame:YES];
        return NO;
    }

    // retro_load_game has returned, so the core's global graphics-context pointer is
    // now assigned. Fire any context_reset we deferred during the re-entrant
    // negotiation path (PPSSPP). No-op for cores that fired it inline.
    [self fireDeferredVulkanContextResetIfNeeded];
#endif

    // Refresh AV info after load (core may change geometry)
    if (_sym.retro_get_system_av_info) {
        _sym.retro_get_system_av_info(&_rawAVInfo);
    }

    // Allocate the software video buffer now that we know the geometry.
    // Without this, _videoBufferData is NULL and the Metal renderer gets
    // no frames (videoBuffer returns NULL → "Missing video buffer").
    [self _allocateVideoBuffer];

    // Report save state support based on whether the core implements serialization
    self.supportsSaveStates = (_sym.retro_serialize_size != NULL && _sym.retro_serialize != NULL && _sym.retro_unserialize != NULL);

    // Load battery save (SRAM) if one exists from a previous session
    [self loadBatterySaveData];
    _stateCallsReady.store(true);

    ILOG(@"ThinFrontend: core started — %ux%u @ %.2f fps, audio %.0f Hz, saveStates: %@",
         _rawAVInfo.geometry.base_width,
         _rawAVInfo.geometry.base_height,
         _rawAVInfo.timing.fps,
         _rawAVInfo.timing.sample_rate,
         self.supportsSaveStates ? @"YES" : @"NO");

    return YES;
}

- (void)setControllerPortDevice:(unsigned)device forPort:(unsigned)port {
    if (_sym.retro_set_controller_port_device) {
        ILOG(@"ThinFrontend: set port %u device = %u", port, device);
        _sym.retro_set_controller_port_device(port, device);
        if (port < THIN_MAX_PLAYERS) {
            _portDeviceTypes[port] = device;
        }
    } else {
        // Core does not export retro_set_controller_port_device; ignore the request.
        ILOG(@"ThinFrontend: core does not support setting controller port devices; "
             "ignoring request for port %u device = %u", port, device);
    }
}

- (BOOL)supportsControllerPortDevice {
    return _sym.retro_set_controller_port_device != NULL;
}

+ (NSUInteger)maxPlayers {
    return THIN_MAX_PLAYERS;
}

- (NSArray<NSArray<NSDictionary<NSString *, id> *> *> *)controllerPortInfo {
    return _controllerPortInfo ?: @[];
}

- (unsigned)currentDeviceTypeForPort:(unsigned)port {
    if (port >= THIN_MAX_PLAYERS) return RETRO_DEVICE_JOYPAD;
    return _portDeviceTypes[port];
}

- (BOOL)coreSupportsNoGame {
    return _coreSupportsNoGame ? YES : NO;
}

- (BOOL)coreSupportsAchievements {
    return _coreSupportsAchievements ? YES : NO;
}

- (NSArray<NSDictionary<NSString *, id> *> *)inputDescriptors {
    return _inputDescriptors ?: @[];
}

- (NSArray<NSDictionary<NSString *, id> *> *)subsystemInfo {
    return _subsystemInfo ?: @[];
}

- (NSArray<NSDictionary<NSString *, id> *> *)contentInfoOverrides {
    return _contentInfoOverrides ?: @[];
}

- (unsigned)memoryMapCount {
    return _memoryMapCount;
}

- (NSArray<NSDictionary<NSString *, id> *> *)memoryMapDescriptors {
    if (!_memoryMapDescriptors || _memoryMapCount == 0) return @[];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:_memoryMapCount];
    for (unsigned i = 0; i < _memoryMapCount; i++) {
        const struct retro_memory_descriptor *d = &_memoryMapDescriptors[i];
        id ptrValue = d->ptr ? [NSValue valueWithPointer:d->ptr] : [NSNull null];
        [result addObject:@{
            @"flags": @(d->flags),
            @"ptr": ptrValue,
            @"offset": @((uint64_t)d->offset),
            @"start": @((uint64_t)d->start),
            @"select": @((uint64_t)d->select),
            @"disconnect": @((uint64_t)d->disconnect),
            @"len": @((uint64_t)d->len),
            @"addrspace": d->addrspace ? [NSString stringWithUTF8String:d->addrspace] : @""
        }];
    }
    return [result copy];
}

- (void *)memoryDataForID:(unsigned)memoryID size:(size_t *)outSize {
    if (outSize) *outSize = 0;
    if (!_sym.retro_get_memory_data || !_sym.retro_get_memory_size) {
        return NULL;
    }
    void *data = _sym.retro_get_memory_data(memoryID);
    size_t size = _sym.retro_get_memory_size(memoryID);
    if (!data || size == 0) {
        return NULL;
    }
    if (outSize) *outSize = size;
    return data;
}

- (void)resetEmulation {
    if (!_sym.retro_reset) {
        return;
    }
    // Re-entrant from the frame (pending reset after a core-option change runs
    // here on the emulation thread, which already holds the gate).
    const BOOL ran = [_coreCallGate performWithTimeout:thin_core_gate_wait_for_calling_thread() block:^{
        ILOG(@"ThinFrontend: retro_reset");
        self->_sym.retro_reset();
    }];
    if (!ran) {
        WLOG(@"ThinFrontend: retro_reset skipped — core is tearing down or busy");
    }
}

/// Stop the core: the emulation loop, then the libretro teardown
/// (`context_destroy`, `retro_unload_game`, `retro_deinit`, Vulkan/GL release).
///
/// The teardown runs on a dedicated thread, and the caller (the MAIN thread:
/// quit, Save & Quit, `willTerminate`) waits for it only up to
/// `kThinTeardownMainWait*`. It used to run entirely on main: flycast's
/// `retro_deinit` blocked on an internal mutex — held by its texture-loader
/// thread, which a save state on a GCD worker was queued behind as well — and
/// FrontBoard killed the app (0x8BADF00D, "Failed to terminate gracefully").
/// A core that hangs in teardown is now leaked instead: main moves on, the
/// dylib path is marked wedged so it is not re-entered, and the teardown
/// thread keeps `self` (and so the dylib, which only -dealloc closes) alive.
///
/// Ordering on the teardown thread:
///   1. join the emulation loop (bounded; if it never exits, touch nothing);
///   2. take the core-call gate, waiting out an in-flight save/load state;
///   3. SRAM flush, rcheevos and netpacket teardown, Vulkan idle, then
///      `context_destroy` with the core's GL context current, `retro_unload_game`,
///      `retro_deinit`.
/// Our own HW-context release follows on main after a successful wait, or on
/// the teardown thread once main has given up (see
/// -_runCoreTeardownOnCurrentThreadSignalling: for why).
/// The gate is latched before any of that, on main, so no save/load/reset can
/// start once the stop has been requested.
- (void)stopEmulation {
    // Guard: the boot thread may still be inside retro_load_game. Calling
    // retro_deinit / retro_unload_game against a core that is mid-load crashes
    // inside the dylib, and we must NOT block the main thread waiting for the
    // boot to finish (that is the exact wedge this whole path exists to avoid).
    // Flag it instead — `-_finishBootWithSuccess:error:` runs the teardown as
    // soon as the core is quiescent. `NSThread` retains its target, so the
    // instance is guaranteed to outlive the boot: `-dealloc` (which also calls
    // this method) cannot be reached while `_bootInFlight` is YES.
    if (_bootInFlight) {
        ILOG(@"ThinFrontend: stopEmulation during boot — deferring teardown to boot completion");
        _startAborted = YES;
        return;
    }
    // Guard: retro_deinit must only be called once. dealloc also calls stopEmulation,
    // which can re-enter after the core has already been torn down → crash.
    if (_coreDeinited) {
        return;
    }
    if (_deallocating) {
        // `self` cannot be retained by another thread from inside -dealloc.
        // The emulation loop's thread holds a strong reference while it runs,
        // so it has already exited and the join returns at once.
        [self _beginStopOnCallingThread];
        _teardownCorePath = [_loadedCorePath copy];
        [self _resetTeardownHandoff];
        [self _runCoreTeardownOnCurrentThreadSignalling:nil];
        if (_teardownCompletedCleanly.load()) {
            [super stopEmulation];
        }
        return;
    }
    if (_teardownStarted) {
        // A second stop (Save & Quit then willTerminate, or a stop that already
        // timed out once): never a second teardown, just the same bounded wait.
        // `_coreDeinited` (checked above) is already YES if that teardown
        // finished; the base class's run state was reset then.
        if ([self _awaitCoreTeardown]) {
            [super stopEmulation];
        }
        return;
    }

    _teardownStarted = YES;
    [self _beginStopOnCallingThread];

    _teardownDone = dispatch_semaphore_create(0);
    _teardownCompletedCleanly.store(false);
    _teardownCorePath = [_loadedCorePath copy];
    [self _resetTeardownHandoff];

    // The thread owns one reference to `self`, released on MAIN after it is
    // done. Not `-initWithTarget:` (whose retain is dropped on the teardown
    // thread itself): if main already gave up and released everything, that
    // drop would be the last one and -dealloc — UIKit-owning base class
    // included — would run on the teardown thread.
    dispatch_semaphore_t done = _teardownDone;
    void *retainedSelf = (__bridge_retained void *)self;
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        __unsafe_unretained PVThinLibretroFrontend *frontend = (__bridge PVThinLibretroFrontend *)retainedSelf;
        [frontend _runCoreTeardownOnCurrentThreadSignalling:done];
        dispatch_async(dispatch_get_main_queue(), ^{
            CFRelease(retainedSelf);
        });
    }];
    thread.name = @"PVThinLibretro-Teardown";
    thread.qualityOfService = NSQualityOfServiceUserInitiated;
    thread.stackSize = kThinLifecycleThreadStackSize;
    [thread start];

    if ([self _awaitCoreTeardown]) {
        // The loop is joined, so the base class's join returns at once; it
        // still resets its own run state (isRunning / isOn) as before.
        [super stopEmulation];
    }
}

/// Everything about a stop that belongs on the calling (main) thread: latch the
/// gate, stop the main-affine peripherals, and tell the emulation loop to exit
/// after its current iteration. Deliberately NOT `[super stopEmulation]` — its
/// join on `emulationLoopThreadLock` is unbounded, on this thread.
- (void)_beginStopOnCallingThread {
    [_coreCallGate beginTeardown];
    _stateCallsReady.store(false);
    _audioPaused = YES;
    // Stop peripheral interfaces
#if PV_HAS_COREMOTION
    if (_motionManager) {
        [_motionManager stopAccelerometerUpdates];
        [_motionManager stopGyroUpdates];
        _accelerometerActive = NO;
        _gyroscopeActive = NO;
    }
#endif
#if PV_HAS_CORELOCATION
    [self _locationStop];
#endif
#if PV_HAS_AVFOUNDATION
    // Stop camera capture
    if (_cameraCaptureSession) {
        [_cameraCaptureSession stopRunning];
        _cameraCaptureSession = nil;
        _cameraVideoOutput = nil;
        _cameraSessionRunning = NO;
    }
    if (_cameraFrameBuffer) {
        free(_cameraFrameBuffer);
        _cameraFrameBuffer = NULL;
    }
    s_cameraDelegate = nil;
#endif
#if PV_HAS_COREMIDI
    thin_midi_shutdown();
#endif
    // The non-blocking half of -[PVCoreObjCBridge stopEmulationWithMessage:]
    // (haptics are already stopped by PVEmulatorCore.stopEmulation()). With the
    // gate latched, the loop's last iteration skips its frame.
    self.shouldStop = YES;
    self.isFrontBufferReady = NO;
    [self.frontBufferCondition signal];
}

- (void)_resetTeardownHandoff {
    os_unfair_lock_lock(&s_thinWedgedCoreLock);
    _teardownThreadFinished = NO;
    _coreTornDown = NO;
    _mainGaveUpWaiting = NO;
    _hardwareReleaseClaimed = NO;
    os_unfair_lock_unlock(&s_thinWedgedCoreLock);
}

/// Teardown thread body (also run inline from -dealloc, with `done` nil).
///
/// `done` is signalled as soon as the CORE is down, before our own HW context
/// is released. That release (`-teardownHardwareContext`) destroys the Vulkan
/// swapchain, device and instance and unloads MoltenVK, and MoltenVK can
/// `dispatch_sync` to the main queue while doing so — which would stall for
/// main's whole budget while main sits waiting on `done`. So main runs the
/// release after its wait succeeds (the thread and order it always ran in);
/// only when main has already given up does this thread run it, and by then
/// main is free to service such a dispatch.
- (void)_runCoreTeardownOnCurrentThreadSignalling:(nullable dispatch_semaphore_t)done {
    const CFTimeInterval startTime = CACurrentMediaTime();
    BOOL clean = NO;
    @autoreleasepool {
        clean = [self _joinLoopAndTearDownCore];
    }
    _teardownCompletedCleanly.store(clean);

    BOOL releaseHardwareHere = NO;
    os_unfair_lock_lock(&s_thinWedgedCoreLock);
    if (clean) {
        _coreTornDown = YES;
        if ((done == nil || _mainGaveUpWaiting) && !_hardwareReleaseClaimed) {
            _hardwareReleaseClaimed = YES;
            releaseHardwareHere = YES;
        }
    }
    os_unfair_lock_unlock(&s_thinWedgedCoreLock);
    ILOG(@"ThinFrontend: core teardown took %.2f s (%@)", CACurrentMediaTime() - startTime,
         clean ? @"clean" : @"loop never exited — core left loaded");
    if (done) {
        dispatch_semaphore_signal(done);
    }
    if (releaseHardwareHere) {
        @autoreleasepool {
            [self _releaseHardwareContextAfterCoreTeardown];
        }
    }

    os_unfair_lock_lock(&s_thinWedgedCoreLock);
    _teardownThreadFinished = YES;
    // A loop that never exited means the core is still live: keep the dylib
    // marked so nothing re-enters it. Otherwise it is free again, even if main
    // stopped waiting long ago.
    thin_set_core_path_wedged_locked(_teardownCorePath, !clean);
    os_unfair_lock_unlock(&s_thinWedgedCoreLock);
}

/// Returns NO, having torn down nothing, if the emulation loop did not exit.
- (BOOL)_joinLoopAndTearDownCore {
    // Join the loop here, off main. NSLock must be unlocked by the thread that
    // locked it, so lock and unlock on this one thread.
    NSLock *loopLock = self.emulationLoopThreadLock;
    if (![loopLock lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:kThinTeardownLoopJoinWait]]) {
        ELOG(@"ThinFrontend: emulation loop still running %.0f s after stop — leaving the core loaded "
             @"(tearing it down under a live frame would crash)", kThinTeardownLoopJoinWait);
        return NO;
    }
    [loopLock unlock];

    // Wait out a save/load state in flight on another thread. Unbounded: this
    // thread is the one place allowed to park, and nobody waits on it unbounded.
    if (![_coreCallGate enterForTeardownWithTimeout:PVThinCoreCallGateWaitForever]) {
        return NO;
    }
    @try {
        [self _tearDownCoreHoldingCoreGate];
    } @finally {
        [_coreCallGate leaveTeardown];
    }
    return YES;
}

/// The libretro teardown proper. Runs with the emulation loop gone and the
/// core-call gate held, on the teardown thread (or inline from -dealloc).
- (void)_tearDownCoreHoldingCoreGate {
    // Core callbacks fired during unload/deinit resolve the frontend through
    // this TLS pointer, and a fresh thread has none.
    _thinCurrentTLS = self;

    // Flush battery save (SRAM) first, so it is on disk even if the core then
    // hangs in its teardown.
    [self saveBatterySaveData];
    // Unblock a blocking core thread so it doesn't deadlock waiting on _blockingCoreTick.
    if (_isBlockingCore && _blockingCoreTick) {
        dispatch_semaphore_signal(_blockingCoreTick);
        // Wait for the blocking core thread to finish before tearing down.
        // The thread sets _thinCurrentTLS = nil on exit; poll with a timeout
        // so we don't hang forever if the core is stuck.
        if (_blockingCoreThread && !_blockingCoreThread.isFinished) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
            while (!_blockingCoreThread.isFinished && [deadline timeIntervalSinceNow] > 0) {
                [NSThread sleepForTimeInterval:0.01];
            }
            if (!_blockingCoreThread.isFinished) {
                WLOG(@"ThinFrontend: blocking core thread did not exit within 3s, proceeding with teardown");
            }
        }
        _blockingCoreThread = nil;
    }
    // Tear down the rcheevos runtime before retro_unload_game. The per-frame
    // tick ran inside the gate on the (now exited) emulation loop, so it can
    // no longer race rc_client_destroy.
    [self unloadAchievements];

    [self clearAllInput];
    // The loop is gone, so nothing else can call into the netpacket callbacks.
    [self _thinNetpacketTeardown];

    // Notify the core to destroy its HW rendering resources BEFORE
    // retro_unload_game / retro_deinit. The libretro lifecycle requires
    // context_destroy while the core is still initialized and the
    // VkDevice is still live, so the core can release its VkImages,
    // pipelines, command pools, etc. Calling it after retro_deinit
    // invokes a callback into partially-torn-down core state → crash
    // on second game boot (dangling Vulkan handles in core globals).
    //
    // Lock order is gate → `_vulkanQueueLock`, never the reverse: nothing takes
    // the gate while holding the queue lock (a core's own threads take only the
    // queue lock, through the Vulkan interface callbacks).
#if HAVE_VULKAN
    if (_hwRenderCallback.context_type == RETRO_HW_CONTEXT_VULKAN) {
        os_unfair_lock_lock(&_vulkanQueueLock);
        if (_vkQueueWaitIdle && _vulkanQueue) {
            _vkQueueWaitIdle(_vulkanQueue);
        }
        os_unfair_lock_unlock(&_vulkanQueueLock);
    }
#endif
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    // A GL core releases its textures/FBOs in context_destroy and needs its
    // context current to do so. EAGL current-context is per thread; the
    // emulation thread that had `_glContext` current has exited (joined above),
    // so it is current nowhere else. (A core render thread, if any, uses its
    // own sharegroup context, never this one.)
    if (_glContext) {
        [EAGLContext setCurrentContext:_glContext];
    }
#endif
#if TARGET_OS_MACCATALYST
    if (_playGL.active()) _playGL.makeCurrent();
#endif
    if (_hwRenderCallback.context_destroy) {
        ILOG(@"ThinFrontend: calling context_destroy before retro_deinit");
        _hwRenderCallback.context_destroy();
        _hwRenderCallback.context_destroy = NULL;
    }

    if (_sym.retro_unload_game) {
        _sym.retro_unload_game();
    }
    if (_sym.retro_deinit) {
        _sym.retro_deinit();
    }
    _coreDeinited = YES;
    // Free netpacket callback
    if (_netpacketCallback) {
        free(_netpacketCallback);
        _netpacketCallback = NULL;
    }
    // Free memory map descriptors
    if (_memoryMapDescriptors) {
        free(_memoryMapDescriptors);
        _memoryMapDescriptors = NULL;
        _memoryMapCount = 0;
    }
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    // Release `_glContext` from this thread before anyone else (main, in
    // -teardownHardwareContext) makes it current; never hand a thread back
    // with a context current either.
    [EAGLContext setCurrentContext:nil];
#endif
    _thinCurrentTLS = nil;
    // Our own HW context is released next, by -_releaseHardwareContextAfterCoreTeardown.
}

/// Release OUR HW-render objects once the core is gone (`context_destroy` is
/// already NULL, so nothing calls back into the core). Runs exactly once, on
/// whichever thread claimed it (see -_runCoreTeardownOnCurrentThreadSignalling:).
- (void)_releaseHardwareContextAfterCoreTeardown {
    [self teardownHardwareContext];
    // Clear the non-thread-local fallback so a lingering core render thread can't
    // resolve a torn-down instance. Guarded so we never stomp a different frontend
    // that may have become active (defensive — only one runs at a time in practice).
    if (s_thinHWActive == self) {
        s_thinHWActive = nil;
    }
}

/// MAIN-thread side of the stop: wait, bounded, for the teardown thread.
/// Returns YES when the core was torn down cleanly, in which case the caller
/// finishes with `[super stopEmulation]` (whose loop join is then instant).
/// On NO the core is leaked and the caller must not call super: its join is
/// unbounded and the loop may still be running.
- (BOOL)_awaitCoreTeardown {
    dispatch_semaphore_t done = _teardownDone;
    if (!done) {
        return NO;
    }
    const NSTimeInterval budget = [self _teardownMainThreadWaitBudget];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(budget * NSEC_PER_SEC))) == 0) {
        // Leave it signalled for any later waiter (a second stop, a reboot check).
        dispatch_semaphore_signal(done);
    }
    // Decide, under the handoff lock, who releases our HW context. The core
    // may have finished just as the wait expired; then it is still ours.
    BOOL coreDown = NO;
    BOOL releaseHardwareHere = NO;
    os_unfair_lock_lock(&s_thinWedgedCoreLock);
    coreDown = _coreTornDown;
    if (coreDown) {
        if (!_hardwareReleaseClaimed) {
            _hardwareReleaseClaimed = YES;
            releaseHardwareHere = YES;
        }
    } else {
        _mainGaveUpWaiting = YES;
        if (!_teardownThreadFinished) {
            thin_set_core_path_wedged_locked(_teardownCorePath, YES);
        }
    }
    os_unfair_lock_unlock(&s_thinWedgedCoreLock);

    if (coreDown) {
        if (releaseHardwareHere) {
            [self _releaseHardwareContextAfterCoreTeardown];
        }
        // Freed only now, on main: the software presenter reads this buffer on
        // main, which could not interleave with the wait above.
        if (_videoBufferData) {
            free(_videoBufferData);
            _videoBufferData = NULL;
        }
        return YES;
    }
    // The core is stuck in its teardown (or its last frame never ended). Leak
    // it: the teardown thread keeps `self` and the dylib alive until it
    // finishes, and the path stays marked wedged so it is not dlopen'ed into a
    // new session meanwhile. Nothing here may touch core-visible state.
    ELOG(@"ThinFrontend: core teardown did not finish within %.1f s (%@) — leaving it to finish "
         @"in the background; this core is unavailable until it does",
         budget, _teardownCorePath.lastPathComponent ?: @"?");
    self.isOn = NO;
    return NO;
}

/// How long main may wait for the teardown. Shorter when the app is not active,
/// which covers `willTerminate` and its 5 s budget for everything.
- (NSTimeInterval)_teardownMainThreadWaitBudget {
#if TARGET_OS_IOS || TARGET_OS_TV
    if (NSThread.isMainThread &&
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        return kThinTeardownMainWaitBackground;
    }
#endif
    return kThinTeardownMainWaitForeground;
}

- (void)setPauseEmulation:(BOOL)flag {
    _audioPaused = flag;
    [super setPauseEmulation:flag];
}

- (void)_blockingCoreThread {
    _thinCurrentTLS = self;
    // retro_load_game never returns for blocking cores; it runs the game loop
    // internally and calls video_refresh each frame. thin_video_refresh will
    // signal _blockingFrameReady and then stall on _blockingCoreTick, giving
    // the frontend thread a chance to present each frame via runFrame.
    _sym.retro_load_game(&_blockingGameInfo);
    // If we get here the core exited its loop (e.g. user quit from menu).
    ILOG(@"ThinFrontend: blocking core thread exited");
    _thinCurrentTLS = nil;
}

- (void)runFrame {
    if (!_sym.retro_run && !_isBlockingCore) return;
    // Short-circuit if the core threw an uncatchable exception on a
    // previous frame. Reloading the core resets the flag.
    if (_coreDidThrow) return;

    if (_isBlockingCore) {
        // A blocking core's frames come from `_blockingCoreThread`, and the ONLY
        // signaller of `_blockingFrameReady` is `thin_video_refresh` running on
        // it. Once that thread finishes — `retro_load_game` returned, so the
        // core is done producing — nothing can ever signal again, and waiting
        // here would park the emulation thread forever WHILE IT HOLDS
        // `@synchronized(self)`. The main thread takes that same lock (pause,
        // achievement-block wiring), so that park is a whole-app hang, not just
        // a frozen picture. Stop pumping instead.
        if (!_blockingCoreThread || _blockingCoreThread.isFinished) {
            if (!_blockingCoreExitLogged) {
                _blockingCoreExitLogged = YES;
                ELOG(@"ThinFrontend: blocking core stopped producing frames "
                     @"(retro_load_game returned) — halting the frame pump");
            }
            return;
        }
        // At most one tick may be outstanding: a bounded wait that expires must
        // NOT re-signal, or the core banks counts and runs ahead of us.
        if (!_blockingTickOutstanding) {
            dispatch_semaphore_signal(_blockingCoreTick);
            _blockingTickOutstanding = YES;
        }
        // Bounded on purpose — see kThinBlockingFrameWait. Expiry just releases
        // the lock and retries next iteration; the tick stays outstanding.
        const long waitResult = dispatch_semaphore_wait(
            _blockingFrameReady,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kThinBlockingFrameWait * NSEC_PER_SEC)));
        if (waitResult == 0) {
            _blockingTickOutstanding = NO;
        }
        return;
    }

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    // Initial setup: if OpenGL ES HW render was requested, set up the FBO now.
    // Resize: if geometry changed at runtime (SET_SYSTEM_AV_INFO / SET_GEOMETRY),
    //   tear down the old FBO and rebuild it so context_reset re-fires with correct dims.
    // Both paths MUST run on the emulation thread so EAGLContext and context_reset share
    // the same GL context as subsequent retro_run calls.
    if (_hwRenderRequested && _glContext) {
        if (!_emuFBO) {
            uint32_t w = _rawAVInfo.geometry.max_width  ?: (_rawAVInfo.geometry.base_width  ?: 640);
            uint32_t h = _rawAVInfo.geometry.max_height ?: (_rawAVInfo.geometry.base_height ?: 480);
            ILOG(@"ThinFrontend: first frame — setting up HW render FBO %ux%u", w, h);
            [self setupHardwareContextFBOWidth:w height:h];
        } else if (_hwFBONeedsRebuild) {
            uint32_t w = _rawAVInfo.geometry.max_width  ?: (_rawAVInfo.geometry.base_width  ?: 640);
            uint32_t h = _rawAVInfo.geometry.max_height ?: (_rawAVInfo.geometry.base_height ?: 480);
            ILOG(@"ThinFrontend: geometry changed — rebuilding HW render FBO %ux%u", w, h);
            // Clear the flag immediately so a failed setup does not cause an
            // infinite teardown loop on every subsequent runFrame call.
            _hwFBONeedsRebuild = NO;
            // Make the core's GL context current BEFORE notifying it via context_destroy.
            // Cores commonly issue GL calls (e.g. glDeleteTextures) in context_destroy,
            // which require a valid current context; calling it without one can crash or leak.
            [EAGLContext setCurrentContext:_glContext];
            // Notify core that the context is being destroyed before teardown
            if (_hwRenderCallback.context_destroy) {
                _hwRenderCallback.context_destroy();
            }
            // Release GL objects only — keep EAGLContext and _hwRenderRequested intact
            if (_emuFBO)      { glDeleteFramebuffers(1,  &_emuFBO);    _emuFBO = 0; }
            if (_emuColorTex) { glDeleteTextures(1,      &_emuColorTex); _emuColorTex = 0; }
            if (_emuDepthRB)  { glDeleteRenderbuffers(1, &_emuDepthRB); _emuDepthRB = 0; }
            if (_ioSurface)   { CFRelease(_ioSurface);  _ioSurface = NULL; }
            // Reset so setupHardwareContextFBOWidth:height: re-calls startRenderingOnAlternateThread
            // to obtain a new IOSurface sized for the updated geometry. This is intentional:
            // the delegate must re-create its Metal texture at the new dimensions.
            _renderDelegateStarted = NO;
            [self setupHardwareContextFBOWidth:w height:h];
        }
    }
#endif

    // Drive the frame-time callback if the core registered one
    if (_hasFrameTimeCallback && _frameTimeCallback.callback) {
        int64_t nowUs = (int64_t)(CACurrentMediaTime() * 1000000.0);
        retro_usec_t delta = (_lastFrameTimeUs == 0) ? (retro_usec_t)(1000000.0 / _rawAVInfo.timing.fps) : (retro_usec_t)(nowUs - _lastFrameTimeUs);
        _lastFrameTimeUs = nowUs;
        _frameTimeCallback.callback(delta);
    }

    _thinCurrentTLS = self;

    // Netplay: lifecycle events, received packets, then the core's per-frame poll.
    [self _thinNetpacketRunFrame];

#if PV_HAS_AVFOUNDATION
    // Deliver camera frame to core if capture is active
    if (_hasCameraCallback && _cameraSessionRunning && _cameraFrameBuffer
        && _cameraCallback.frame_raw_framebuffer) {
        _cameraCallback.frame_raw_framebuffer(
            _cameraFrameBuffer,
            (unsigned)_cameraBufferWidth,
            (unsigned)_cameraBufferHeight,
            _cameraBufferWidth * sizeof(uint32_t));
    }
#endif

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    // Re-establish the GL state the core expects every frame.
    //
    // Previously this only happened inside the FBO setup/rebuild branch on
    // the assumption that the emulation thread holds `_glContext` current
    // forever. That assumption is fragile: AVCaptureSession, CoreMIDI,
    // CLLocationManager, and dispatched callbacks (NSURLSession, etc.) that
    // land on this thread can implicitly push/pop the current context. When
    // the core's next `retro_run` sees no current context every GL call
    // becomes a silent no-op, texture uploads never reach the GPU, and
    // GLideN64 renders polygons as solid color fills — the exact symptom
    // we see with Mupen64Plus via the thin wrapper.
    //
    // RetroArch's own `gl.c` video driver re-currents the context every
    // frame for the same reason.
    //
    // Also:
    //   • GL_UNPACK_ALIGNMENT defaults to 4. GLideN64 uploads textures whose
    //     row stride isn't a multiple of 4; without alignment=1 those
    //     uploads fail silently and the texture stays at its default solid
    //     fill. RetroArch's glsm wrapper sets this on every retro_run entry;
    //     we have to do it explicitly.
    //   • Bind our FBO and set the viewport so cores that don't call
    //     `hw_get_current_framebuffer()` every frame (or that rebind FBO 0
    //     mid-frame for a screen blit) end up rendering into our IOSurface
    //     instead of a stale framebuffer.
    //
    // EXCEPTION — threaded cores: once a HW callback has fired from the core's own
    // render thread (_coreOwnsRenderThread), that thread owns the GL context that
    // renders into our shared color texture. Re-currenting _glContext here on the
    // emu thread would (a) make the SAME context current on two threads if the core
    // ever reused it and (b) fight the core's own per-frame FBO binding. So skip the
    // re-current entirely for those cores — the core's thread sets up its own context
    // + FBO via the HW callbacks.
    if (_hwRenderRequested && _glContext && _emuFBO && !_coreOwnsRenderThread) {
        if ([EAGLContext currentContext] != _glContext) {
            [EAGLContext setCurrentContext:_glContext];
        }
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        glBindFramebuffer(GL_FRAMEBUFFER, _emuFBO);
        glViewport(0, 0, (GLsizei)_fboWidth, (GLsizei)_fboHeight);
    }
#endif

    // Wrap retro_run in a C++ try/catch so an unhandled exception thrown
    // from inside the dlopened core (most commonly flycast-jitless's own
    // `vk::DeviceLostError` from `vk::Device::waitForFences` on iPad when
    // its GPU work hits a budget limit) doesn't propagate up through
    // `__cxa_throw` → `_objc_terminate` → `abort`. iOS uses a single
    // system-shared `libc++abi.dylib`, so the catch crosses dylib
    // boundaries cleanly.
    //
    // When we catch, mark the core as dead, post a notification the
    // emulator VC can listen for to show "core crashed — return to
    // library" UI, and return without invoking the rest of the frame
    // pipeline. Without this, ONE bad frame inside the core terminates
    // the entire app.
    const double runStart = CACurrentMediaTime();
    @try {
        try {
#if TARGET_OS_MACCATALYST
            if (_playGL.active()) {
                if (!_playGL.framebuffer()) {
                    const auto &geometry = _rawAVInfo.geometry;
                    if (!_playGL.prepare(geometry.max_width ?: geometry.base_width, geometry.max_height ?: geometry.base_height)) {
                        _coreDidThrow = YES;
                        [self notifyCoreDeadWithReason:@"Could not create Play! framebuffer"];
                        return;
                    }
                    _hwRenderCallback.context_reset();
                } else if (!_playGL.makeCurrent()) {
                    _coreDidThrow = YES;
                    [self notifyCoreDeadWithReason:@"Could not activate Play! OpenGL context"];
                    return;
                }
            }
#endif
            _sym.retro_run();
        } catch (const std::exception &e) {
            WLOG(@"ThinFrontend: core threw std::exception in retro_run: %s — marking core dead",
                 e.what());
            _coreDidThrow = YES;
            [self notifyCoreDeadWithReason:[NSString stringWithUTF8String:e.what()]];
        } catch (...) {
            WLOG(@"ThinFrontend: core threw unknown C++ exception in retro_run — marking core dead");
            _coreDidThrow = YES;
            [self notifyCoreDeadWithReason:@"unknown C++ exception"];
        }
    } @catch (NSException *exc) {
        WLOG(@"ThinFrontend: core threw NSException in retro_run: %@ — marking core dead",
             exc);
        _coreDidThrow = YES;
        [self notifyCoreDeadWithReason:exc.reason ?: @"NSException"];
    }

    if (!_coreDidThrow) {
        [self _thinRecordFramePace:CACurrentMediaTime() - runStart];
        [self performPendingResetAfterCoreOptionsApplied];
    }
}

/// Called from runFrame's @catch / catch handlers when the core throws an
/// uncatchable exception. Posts a notification the emulator VC observes;
/// also flips an internal flag so subsequent runFrame calls become no-ops
/// until the core is reloaded.
- (void)notifyCoreDeadWithReason:(NSString *)reason {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *info = @{ @"reason": reason ?: @"" };
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter]
             postNotificationName:PVThinLibretroFrontendCoreDidThrowNotification
             object:self
             userInfo:info];
        });
    });
}

// Definition of the notification-name constant declared in
// PVThinLibretroFrontend.h. Centralized so consumers (Swift /
// PVEmulatorViewController, ObjC posters) reference one symbol
// instead of duplicating a magic string at every call site.
NSNotificationName const PVThinLibretroFrontendCoreDidThrowNotification =
    @"PVThinLibretroFrontendCoreDidThrow";

NSNotificationName const PVEmulatorCoreDidFailToStartNotification =
    @"PVEmulatorCoreDidFailToStart";

// ---------------------------------------------------------------------------
// MARK: - State / Cheats
// ---------------------------------------------------------------------------

- (nullable NSData *)saveState {
    // Called from a global queue by the completion-handler variant below, i.e.
    // concurrently with the emulation thread and with -stopEmulation. The gate
    // makes `retro_serialize_size` / `retro_serialize` wait out the frame in
    // flight, and refuses them once teardown has begun: flycast takes the same
    // internal mutex in serialize and in `retro_deinit`, and a save racing the
    // quit teardown was a watchdog kill.
    __block NSData *data = nil;
    const BOOL ran = [_coreCallGate performWithTimeout:thin_core_gate_wait_for_calling_thread() block:^{
        data = [self _saveStateHoldingCoreGate];
    }];
    if (!ran) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: save state refused — core is tearing down or busy");
    }
    return data;
}

- (nullable NSData *)_saveStateHoldingCoreGate {
    if (!_stateCallsReady.load()) {
        WLOG(@"ThinFrontend: state operation refused before game startup completed");
        return nil;
    }
    if (!_sym.retro_serialize_size || !_sym.retro_serialize) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: core lacks retro_serialize_size or retro_serialize symbol — core does not support save states");
        return nil;
    }
    size_t size = _sym.retro_serialize_size();
    ILOG(@"[SAVE-DIAG] ThinFrontend: retro_serialize_size() = %zu bytes", size);
    if (size == 0) {
        // Mupen64Plus-Next reports 0 mid-frame or before the first retro_run()
        // has landed; some cores also report 0 when serialization is disabled
        // via SERIALIZATION_QUIRKS. Either way, no save is possible.
        ELOG(@"[SAVE-DIAG] ThinFrontend: retro_serialize_size() returned 0 — no save state binary can be produced (core may need a frame to render first, or serialization quirks disabled it)");
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (!_sym.retro_serialize(data.mutableBytes, size)) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: retro_serialize(buffer=%p, size=%zu) returned false — core refused to serialize", data.mutableBytes, size);
        return nil;
    }
    ILOG(@"[SAVE-DIAG] ThinFrontend: retro_serialize SUCCESS, %zu bytes captured", size);
    return data;
}

- (BOOL)loadState:(NSData *)stateData {
    // Same gate as -saveState: retro_unserialize must not overlap retro_run or
    // the teardown, and must not start after it.
    __block BOOL loaded = NO;
    const BOOL ran = [_coreCallGate performWithTimeout:thin_core_gate_wait_for_calling_thread() block:^{
        loaded = [self _loadStateHoldingCoreGate:stateData];
    }];
    if (!ran) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: load state refused — core is tearing down or busy");
    }
    return loaded;
}

- (BOOL)_loadStateHoldingCoreGate:(NSData *)stateData {
    if (!_stateCallsReady.load()) {
        WLOG(@"ThinFrontend: state operation refused before game startup completed");
        return NO;
    }
    ILOG(@"[SAVE-DIAG] ThinFrontend: loadState ENTER size=%zu", (size_t)(stateData ? stateData.length : 0));
    if (!_sym.retro_unserialize) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: loadState FAIL — core lacks retro_unserialize symbol");
        return NO;
    }
    if (!stateData || stateData.length == 0) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: loadState FAIL — nil or empty stateData");
        return NO;
    }

    // States written by the full RetroArch runtime (Provenance 3.3.x) may be
    // rzip-compressed and/or wrapped in a RASTATE container. Unwrap to the
    // core's own bytes. A recognised file that fails to decode must not reach
    // the core: its container bytes would only fail or corrupt the load.
    PVRetroArchStateFormat stateFormat = PVRetroArchStateFormatRaw;
    NSError *decodeError = nil;
    NSData *coreData = [PVRetroArchStateDecoder coreDataFromStateData:stateData
                                                               format:&stateFormat
                                                                error:&decodeError];
    if (!coreData) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: loadState FAIL — %@ save state could not be decoded: %@",
             [PVRetroArchStateDecoder nameForFormat:stateFormat],
             decodeError.localizedFailureReason ?: decodeError.localizedDescription);
        return NO;
    }
    if (stateFormat != PVRetroArchStateFormatRaw) {
        ILOG(@"[SAVE-DIAG] ThinFrontend: decoded legacy RetroArch %@ save state: %zu file bytes -> %zu core bytes",
             [PVRetroArchStateDecoder nameForFormat:stateFormat], (size_t)stateData.length, (size_t)coreData.length);
    } else {
        ILOG(@"[SAVE-DIAG] ThinFrontend: save state format: raw core data");
    }
    stateData = coreData;

    // Validate size against what the core expects. A size mismatch usually means
    // the save state came from a different core version or a different build of the
    // core. Allow loading if sizes differ (some cores
    // handle version differences gracefully) but warn about it.
    if (_sym.retro_serialize_size) {
        size_t expectedSize = _sym.retro_serialize_size();
        ILOG(@"[SAVE-DIAG] ThinFrontend: retro_serialize_size() = %zu (file has %zu)", expectedSize, (size_t)stateData.length);
        if (expectedSize > 0 && stateData.length != expectedSize) {
            WLOG(@"[SAVE-DIAG] ThinFrontend: save state size mismatch — file: %zu, core expects: %zu (loading anyway, may fail or partially restore)",
                 (size_t)stateData.length, expectedSize);
        }
    }

    BOOL success = _sym.retro_unserialize(stateData.bytes, stateData.length);
    if (!success) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: retro_unserialize FAILED — save state may be from incompatible core version or corrupt");
        return NO;
    }
    ILOG(@"[SAVE-DIAG] ThinFrontend: retro_unserialize SUCCESS");

    // Flush rcheevos trigger history after a successful state load. Without
    // this, loading a save from frame 100 and playing forward can re-fire
    // achievements that already unlocked in the current session, posting
    // duplicate unlocks to the RA server (cheevos audit Section G.1).
    // RetroArch itself does this via `rcheevos_reset_game` → `rc_client_reset`
    // (cheevos.c:648); the thin wrapper owns its own rc_client lifecycle so
    // the call has to live here.
    if (_rcClient) {
        rc_client_reset(_rcClient);
        ILOG(@"[CHEEVOS-DIAG] ThinFrontend: rc_client_reset after state load");
    }

    return YES;
}

// MARK: - File-based save states (compatible with PVRetroArch save files)

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"

- (BOOL)saveStateToFileAtPath:(NSString *)fileName error:(NSError **)error {
    ILOG(@"[SAVE-DIAG] ThinFrontend: saveStateToFileAtPath ENTER path=%@", fileName);
    NSData *data = [self saveState];
    if (!data) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: saveState returned nil — see prior [SAVE-DIAG] log for cause");
        if (error) {
            *error = [NSError errorWithDomain:PVEmulatorCoreErrorDomain
                                         code:PVEmulatorCoreErrorCodeCouldNotSaveState
                                     userInfo:@{NSLocalizedDescriptionKey: @"Core serialization failed"}];
        }
        return NO;
    }
    // Defensive: ensure parent directory exists so atomic write won't fail on
    // a fresh per-game folder. NSData writeToFile:atomically: silently returns
    // NO if the parent dir is missing.
    NSString *parentDir = [fileName stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] fileExistsAtPath:parentDir]) {
        NSError *mkdirErr = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:parentDir
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&mkdirErr]) {
            ELOG(@"[SAVE-DIAG] ThinFrontend: createDirectory failed for %@: %@", parentDir, mkdirErr.localizedDescription);
        }
    }
    BOOL written = [data writeToFile:fileName atomically:YES];
    if (!written) {
        ELOG(@"[SAVE-DIAG] ThinFrontend: NSData writeToFile FAILED for %@ (size=%zu bytes)", fileName, (size_t)data.length);
        if (error) {
            *error = [NSError errorWithDomain:PVEmulatorCoreErrorDomain
                                         code:PVEmulatorCoreErrorCodeCouldNotSaveState
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to write save state file"}];
        }
    } else {
        ILOG(@"[SAVE-DIAG] ThinFrontend: wrote %zu bytes to %@", (size_t)data.length, fileName);
    }
    return written;
}

- (void)saveStateToFileAtPath:(NSString *)fileName completionHandler:(void (^)(NSError * _Nullable))block {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSError *error = nil;
        [self saveStateToFileAtPath:fileName error:&error];
        if (block) block(error);
    });
}

/// `EmulatorCoreSavesSerializer` / `ObjCBridgedCoreBridge` expect this selector; keep `loadStateFromFileAtPath:` as a legacy alias.
- (BOOL)loadStateToFileAtPath:(NSString *)fileName error:(NSError **)error {
    ILOG(@"[SAVE-DIAG] ThinFrontend: loadStateToFileAtPath ENTER path=%@", fileName);
    NSData *data = [NSData dataWithContentsOfFile:fileName];
    if (!data) {
        BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:fileName];
        ELOG(@"[SAVE-DIAG] ThinFrontend: NSData dataWithContentsOfFile returned nil for %@ (fileExists=%d)", fileName, exists);
        if (error) {
            *error = [NSError errorWithDomain:PVEmulatorCoreErrorDomain
                                         code:PVEmulatorCoreErrorCodeCouldNotLoadState
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"Cannot read save state: %@", fileName]}];
        }
        return NO;
    }
    ILOG(@"[SAVE-DIAG] ThinFrontend: read %zu bytes from %@", (size_t)data.length, fileName);
    BOOL success = [self loadState:data];
    if (!success && error) {
        *error = [NSError errorWithDomain:PVEmulatorCoreErrorDomain
                                     code:PVEmulatorCoreErrorCodeCouldNotLoadState
                                 userInfo:@{NSLocalizedDescriptionKey: @"Core deserialization failed"}];
    }
    return success;
}

- (BOOL)loadStateFromFileAtPath:(NSString *)fileName error:(NSError **)error {
    return [self loadStateToFileAtPath:fileName error:error];
}

- (void)loadStateFromFileAtPath:(NSString *)fileName completionHandler:(void (^)(NSError * _Nullable))block {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSError *error = nil;
        [self loadStateToFileAtPath:fileName error:&error];
        if (block) block(error);
    });
}

#pragma clang diagnostic pop

// MARK: - Battery saves (SRAM)

- (BOOL)saveBatterySaveData {
    // Reads core memory, so it takes the gate too. The teardown thread calls
    // this while it owns the gate, which the gate allows.
    __block BOOL saved = NO;
    const BOOL ran = [_coreCallGate performWithTimeout:thin_core_gate_wait_for_calling_thread() block:^{
        saved = [self _saveBatterySaveDataHoldingCoreGate];
    }];
    if (!ran) {
        WLOG(@"ThinFrontend: SRAM flush refused — core is tearing down or busy");
    }
    return saved;
}

- (BOOL)_saveBatterySaveDataHoldingCoreGate {
    if (!_sym.retro_get_memory_data || !_sym.retro_get_memory_size) return NO;
    void *data = _sym.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
    size_t size = _sym.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (!data || size == 0) return NO;

    NSString *savePath = self.batterySavesPath;
    if (!savePath) return NO;

    // Use ROM filename as base for the .srm file
    NSString *romBase = [_romPath.lastPathComponent stringByDeletingPathExtension];
    NSString *srmPath = [[savePath stringByAppendingPathComponent:romBase]
                         stringByAppendingPathExtension:@"srm"];

    // Ensure directory exists
    [[NSFileManager defaultManager] createDirectoryAtPath:savePath
                              withIntermediateDirectories:YES attributes:nil error:nil];

    NSData *srmData = [NSData dataWithBytes:data length:size];
    BOOL ok = [srmData writeToFile:srmPath atomically:YES];
    if (ok) {
        ILOG(@"ThinFrontend: saved SRAM (%zu bytes) to %@", size, srmPath.lastPathComponent);
    } else {
        ELOG(@"ThinFrontend: failed to save SRAM to %@", srmPath);
    }
    return ok;
}

- (BOOL)loadBatterySaveData {
    if (!_sym.retro_get_memory_data || !_sym.retro_get_memory_size) return NO;
    void *data = _sym.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
    size_t size = _sym.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (!data || size == 0) return NO;

    NSString *savePath = self.batterySavesPath;
    if (!savePath) return NO;

    NSString *romBase = [_romPath.lastPathComponent stringByDeletingPathExtension];
    NSString *srmPath = [[savePath stringByAppendingPathComponent:romBase]
                         stringByAppendingPathExtension:@"srm"];

    NSData *srmData = [NSData dataWithContentsOfFile:srmPath];
    if (!srmData) return NO;

    size_t copySize = MIN((size_t)srmData.length, size);
    memcpy(data, srmData.bytes, copySize);
    ILOG(@"ThinFrontend: loaded SRAM (%zu bytes) from %@", copySize, srmPath.lastPathComponent);
    return YES;
}

- (void)_thinNetpacketSendWithFlags:(int)flags buf:(const void *)buf len:(size_t)len clientID:(uint16_t)clientID {
    if (!_netpacketCoreStarted || !_netpacketSessionActive.load()) return;
    // A NULL/0 packet only asks for a flush; packets are never buffered here.
    if (!buf || len == 0) return;
    void (^sendBlock)(int, const void *, size_t, uint16_t) = self.netpacketSendBlock;
    if (sendBlock) {
        sendBlock(flags, buf, len, clientID);
    }
}

/// Hands the core everything queued, in order. Emulation thread only: from the
/// per-frame pump or from the core's own `poll_receive_fn`.
- (void)_thinNetpacketDeliverEvents {
    struct retro_netpacket_callback *cb = _netpacketCallback;
    if (!cb) return;

    os_unfair_lock_lock(&_netpacketQueueLock);
    NSArray<PVThinNetpacketEvent *> *events = _netpacketEvents.count ? [_netpacketEvents copy] : nil;
    [_netpacketEvents removeAllObjects];
    _netpacketQueuedBytes = 0;
    _netpacketOverflowLogged = NO;
    os_unfair_lock_unlock(&_netpacketQueueLock);

    for (PVThinNetpacketEvent *event in events) {
        switch (event.kind) {
            case PVThinNetpacketEventStart:
                if (_netpacketCoreStarted) break;
                _netpacketCoreStarted = YES;
                [_netpacketRefusedClients removeAllObjects];
                ILOG(@"ThinFrontend: netpacket start (clientID=%u)", event.clientID);
                cb->start(event.clientID, thin_netpacket_send, thin_netpacket_poll_receive);
                break;
            case PVThinNetpacketEventStop:
                if (!_netpacketCoreStarted) break;
                _netpacketCoreStarted = NO;
                ILOG(@"ThinFrontend: netpacket stop");
                if (cb->stop) cb->stop();
                break;
            case PVThinNetpacketEventConnected:
                if (!_netpacketCoreStarted || !cb->connected) break;
                if (!cb->connected(event.clientID)) {
                    ILOG(@"ThinFrontend: core refused netplay client %u", event.clientID);
                    if (!_netpacketRefusedClients) _netpacketRefusedClients = [NSMutableSet new];
                    [_netpacketRefusedClients addObject:@(event.clientID)];
                    void (^reject)(uint16_t) = self.netpacketRejectPeerBlock;
                    if (reject) reject(event.clientID);
                }
                break;
            case PVThinNetpacketEventDisconnected:
                if ([_netpacketRefusedClients containsObject:@(event.clientID)]) {
                    [_netpacketRefusedClients removeObject:@(event.clientID)];
                    break;
                }
                if (_netpacketCoreStarted && cb->disconnected) cb->disconnected(event.clientID);
                break;
            case PVThinNetpacketEventPacket:
                if (_netpacketCoreStarted) cb->receive(event.data.bytes, event.data.length, event.clientID);
                break;
        }
    }
}

/// Once per frame, before `retro_run`, like RetroArch's netplay pre-frame.
/// Blocking cores (`_isBlockingCore`) never reach this, so they get netplay
/// callbacks only if they call `poll_receive_fn` themselves.
- (void)_thinNetpacketRunFrame {
    struct retro_netpacket_callback *cb = _netpacketCallback;
    if (!cb) return;
    [self _thinNetpacketDeliverEvents];
    if (_netpacketCoreStarted && cb->poll) cb->poll();
}

- (void)_thinNetpacketEnqueue:(PVThinNetpacketEventKind)kind clientID:(uint16_t)clientID data:(nullable NSData *)data {
    PVThinNetpacketEvent *event = [PVThinNetpacketEvent new];
    event.kind = kind;
    event.clientID = clientID;
    event.data = data;
    os_unfair_lock_lock(&_netpacketQueueLock);
    if (!_netpacketEvents) _netpacketEvents = [NSMutableArray new];
    if (data && _netpacketQueuedBytes + data.length > kThinNetpacketQueueLimitBytes) {
        if (!_netpacketOverflowLogged) {
            _netpacketOverflowLogged = YES;
            ELOG(@"ThinFrontend: netplay packets are piling up while the game isn't running; dropping new ones");
        }
    } else {
        _netpacketQueuedBytes += data.length;
        [_netpacketEvents addObject:event];
    }
    os_unfair_lock_unlock(&_netpacketQueueLock);
}

/// Ends the core's session after the emulation loop has stopped, then forgets
/// the Swift side's blocks.
- (void)_thinNetpacketTeardown {
    _netpacketSessionActive.store(false);
    self.netpacketSendBlock = nil;
    self.netpacketRejectPeerBlock = nil;
    if (_netpacketCoreStarted && _netpacketCallback && _netpacketCallback->stop) {
        ILOG(@"ThinFrontend: netpacket stop (emulation stopping)");
        _netpacketCallback->stop();
    }
    _netpacketCoreStarted = NO;
    os_unfair_lock_lock(&_netpacketQueueLock);
    [_netpacketEvents removeAllObjects];
    _netpacketQueuedBytes = 0;
    os_unfair_lock_unlock(&_netpacketQueueLock);
}

// MARK: - Netpacket interface (env 78) session lifecycle

- (BOOL)hasNetpacketInterface {
    return _netpacketCallback != NULL;
}

- (nullable NSString *)netpacketProtocolVersion {
    if (!_netpacketCallback || !_netpacketCallback->protocol_version) return nil;
    return [NSString stringWithUTF8String:_netpacketCallback->protocol_version];
}

- (void)startNetpacketSessionWithClientID:(uint16_t)clientID {
    if (!_netpacketCallback) {
        WLOG(@"ThinFrontend: startNetpacketSession called without registered callback");
        return;
    }
    _netpacketSessionActive.store(true);
    [self _thinNetpacketEnqueue:PVThinNetpacketEventStart clientID:clientID data:nil];
}

- (void)stopNetpacketSession {
    if (!_netpacketSessionActive.exchange(false)) return;
    [self _thinNetpacketEnqueue:PVThinNetpacketEventStop clientID:0 data:nil];
}

- (void)enqueueNetpacketData:(NSData *)data fromClient:(uint16_t)clientID {
    if (!_netpacketSessionActive.load()) return;
    [self _thinNetpacketEnqueue:PVThinNetpacketEventPacket clientID:clientID data:data];
}

- (void)netpacketPeerConnected:(uint16_t)clientID {
    if (!_netpacketSessionActive.load()) return;
    [self _thinNetpacketEnqueue:PVThinNetpacketEventConnected clientID:clientID data:nil];
}

- (void)netpacketPeerDisconnected:(uint16_t)clientID {
    if (!_netpacketSessionActive.load()) return;
    [self _thinNetpacketEnqueue:PVThinNetpacketEventDisconnected clientID:clientID data:nil];
}

- (void)_testRegisterNetpacketCallback:(const struct retro_netpacket_callback *)callback {
    [self handleEnvironmentCommand:RETRO_ENVIRONMENT_SET_NETPACKET_INTERFACE data:(void *)callback];
}

- (BOOL)_testHandleEnvironmentCommand:(unsigned)cmd data:(void *)data {
    return [self handleEnvironmentCommand:cmd data:data];
}

- (int16_t)_testInputStateForPort:(unsigned)port device:(unsigned)device index:(unsigned)index id:(unsigned)buttonID {
    return [self _thinInputStatePort:port device:device index:index id:buttonID];
}

- (void)_testRunNetpacketFrame {
    _thinCurrentTLS = self;
    [self _thinNetpacketRunFrame];
    _thinCurrentTLS = nil;
}

// MARK: - Disc control

- (BOOL)currentGameSupportsMultipleDiscs {
    if (_hasDiskControlExt && _diskControlExt.get_num_images) {
        return _diskControlExt.get_num_images() > 1;
    }
    if (_hasDiskControl && _diskControl.get_num_images) {
        return _diskControl.get_num_images() > 1;
    }
    return NO;
}

- (NSUInteger)numberOfDiscs {
    if (_hasDiskControlExt && _diskControlExt.get_num_images) {
        return (NSUInteger)_diskControlExt.get_num_images();
    }
    if (_hasDiskControl && _diskControl.get_num_images) {
        return (NSUInteger)_diskControl.get_num_images();
    }
    return 0;
}

- (void)swapDiscWithNumber:(NSUInteger)number {
    // libretro disc swap: eject → set_image_index → insert
    if (_hasDiskControlExt) {
        if (_diskControlExt.set_eject_state) _diskControlExt.set_eject_state(true);
        if (_diskControlExt.set_image_index) _diskControlExt.set_image_index((unsigned)(number > 0 ? number - 1 : 0));
        if (_diskControlExt.set_eject_state) _diskControlExt.set_eject_state(false);
    } else if (_hasDiskControl) {
        if (_diskControl.set_eject_state) _diskControl.set_eject_state(true);
        if (_diskControl.set_image_index) _diskControl.set_image_index((unsigned)(number > 0 ? number - 1 : 0));
        if (_diskControl.set_eject_state) _diskControl.set_eject_state(false);
    }
}

// MARK: - Cheats

- (void)setCheatCode:(NSString *)code enabled:(BOOL)enabled index:(unsigned)index {
    if (_sym.retro_cheat_set) {
        _sym.retro_cheat_set(index, (bool)enabled, code.UTF8String);
    }
}

- (void)resetCheats {
    if (_sym.retro_cheat_reset) {
        _sym.retro_cheat_reset();
    }
}

// ---------------------------------------------------------------------------
// MARK: - Game speed / fast-forward
// ---------------------------------------------------------------------------

- (void)setGameSpeed:(GameSpeed)gameSpeed {
    [super setGameSpeed:gameSpeed];

    BOOL isFastForward = (gameSpeed == GameSpeedFast || gameSpeed == GameSpeedVeryFast);
    _speedMultiplier = isFastForward ? (gameSpeed == GameSpeedVeryFast ? 5.0 : 2.0)
                     : (gameSpeed == GameSpeedSlow ? 0.5 : gameSpeed == GameSpeedVerySlow ? 0.25 : 1.0);

    // Mute audio during fast-forward to prevent the ring buffer from
    // filling and blocking the emulation thread. During slow-mo the
    // buffer drains faster than it fills, so audio stays on.
    _audioPaused = isFastForward;

    ILOG(@"ThinFrontend: gameSpeed=%d → speedMultiplier=%.1f audioPaused=%d",
         (int)gameSpeed, _speedMultiplier, _audioPaused);
}

// ---------------------------------------------------------------------------
// MARK: - Core options
// ---------------------------------------------------------------------------

- (NSDictionary<NSString *, NSString *> *)coreOptions {
    os_unfair_lock_lock(&_optionsLock);
    NSDictionary *copy = [_coreOptions copy];
    os_unfair_lock_unlock(&_optionsLock);
    return copy;
}

- (void)setCoreOption:(NSString *)key value:(NSString *)value {
    os_unfair_lock_lock(&_optionsLock);
    _coreOptions[key] = value;
    _coreOptionsDirty = YES;
    os_unfair_lock_unlock(&_optionsLock);
}

- (void)resetEmulationAfterCoreOptionsApplied {
    os_unfair_lock_lock(&_optionsLock);
    _resetAfterOptionsApplied = YES;
    os_unfair_lock_unlock(&_optionsLock);
}

- (void)cancelResetAfterCoreOptionsApplied {
    os_unfair_lock_lock(&_optionsLock);
    _resetAfterOptionsApplied = NO;
    os_unfair_lock_unlock(&_optionsLock);
}

/// Runs the reset `-resetEmulationAfterCoreOptionsApplied` asked for, once the
/// core has read every option change. Called on the emulation thread right
/// after `retro_run`, which is where cores look for changed options.
- (void)performPendingResetAfterCoreOptionsApplied {
    os_unfair_lock_lock(&_optionsLock);
    BOOL due = _resetAfterOptionsApplied && !_coreOptionsDirty;
    if (due) _resetAfterOptionsApplied = NO;
    os_unfair_lock_unlock(&_optionsLock);
    if (due) {
        [self resetEmulation];
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)coreOptionDefinitions {
    os_unfair_lock_lock(&_optionsLock);
    NSArray *copy = [_coreOptionDefinitions copy];
    os_unfair_lock_unlock(&_optionsLock);
    return copy;
}

- (NSArray<NSDictionary<NSString *, id> *> *)coreOptionCategories {
    os_unfair_lock_lock(&_optionsLock);
    NSArray *copy = [_coreOptionCategories copy];
    os_unfair_lock_unlock(&_optionsLock);
    return copy;
}

- (NSDictionary<NSString *, NSNumber *> *)coreOptionVisibility {
    os_unfair_lock_lock(&_optionsLock);
    NSDictionary *copy = [_coreOptionVisibility copy];
    os_unfair_lock_unlock(&_optionsLock);
    return copy;
}

// ---------------------------------------------------------------------------
// MARK: - Property synthesized accessors
// ---------------------------------------------------------------------------

- (PVLibretroAVInfo)avInfo {
    PVLibretroAVInfo info;
    info.base_width   = _rawAVInfo.geometry.base_width;
    info.base_height  = _rawAVInfo.geometry.base_height;
    info.max_width    = _rawAVInfo.geometry.max_width;
    info.max_height   = _rawAVInfo.geometry.max_height;
    info.fps          = _rawAVInfo.timing.fps;
    info.sample_rate  = _rawAVInfo.timing.sample_rate;
    info.aspect_ratio = _rawAVInfo.geometry.aspect_ratio;
    return info;
}

- (PVLibretroSystemInfo)systemInfo {
    PVLibretroSystemInfo info;
    memset(&info, 0, sizeof(info));
    if (_rawSystemInfo.library_name)    strlcpy(info.library_name,    _rawSystemInfo.library_name,    sizeof(info.library_name));
    if (_rawSystemInfo.library_version) strlcpy(info.library_version, _rawSystemInfo.library_version, sizeof(info.library_version));
    if (_rawSystemInfo.valid_extensions) strlcpy(info.valid_extensions, _rawSystemInfo.valid_extensions, sizeof(info.valid_extensions));
    info.need_fullpath = _rawSystemInfo.need_fullpath;
    info.block_extract = _rawSystemInfo.block_extract;
    return info;
}

- (PVLibretroPixelFormat)libretroPixelFormat {
    switch (_retroPixelFormat) {
        case RETRO_PIXEL_FORMAT_0RGB1555: return PVLibretroPixelFormatRGB1555;
        case RETRO_PIXEL_FORMAT_XRGB8888: return PVLibretroPixelFormatXRGB8888;
        case RETRO_PIXEL_FORMAT_RGB565:   return PVLibretroPixelFormatRGB565;
        default: return PVLibretroPixelFormatRGB1555;
    }
}

// ---------------------------------------------------------------------------
// MARK: - ObjCBridgedCoreBridge / EmulatorCoreVideoDelegate overrides
// ---------------------------------------------------------------------------

#if !TARGET_OS_WATCH
- (GLenum)pixelFormat {
    switch (_retroPixelFormat) {
        case RETRO_PIXEL_FORMAT_XRGB8888: return kVideoBGRA;
        case RETRO_PIXEL_FORMAT_RGB565:   return kVideoRGB;
        default:                          return kVideoRGBA;    // 0RGB1555 — upsampled
    }
}

- (GLenum)pixelType {
    switch (_retroPixelFormat) {
        case RETRO_PIXEL_FORMAT_XRGB8888: return kVideoUnsignedByte;
        case RETRO_PIXEL_FORMAT_RGB565:   return kVideoRGB565;
        default:                          return kVideoRGBA5551;
    }
}

- (GLenum)internalPixelFormat {
    switch (_retroPixelFormat) {
        case RETRO_PIXEL_FORMAT_XRGB8888: return kVideoRGBA8;
        default:                          return kVideoRGB;
    }
}
#endif

- (NSTimeInterval)frameInterval {
    return (_rawAVInfo.timing.fps > 0.0) ? _rawAVInfo.timing.fps : 60.0;
}

- (const void *)videoBuffer { return (const void *)_videoBufferData; }

- (CGRect)screenRect {
    // Prefer the actual rendered frame size from video_refresh when available.
    // Cores like Mupen64Plus may report a base geometry that doesn't match
    // the actual output (e.g. base=640x480 but angrylion renders 320x240).
    unsigned w = _lastRenderedWidth  ?: (_rawAVInfo.geometry.base_width  ?: 256);
    unsigned h = _lastRenderedHeight ?: (_rawAVInfo.geometry.base_height ?: 240);
    return CGRectMake(0, 0, w, h);
}

- (CGSize)aspectSize {
    unsigned w = _lastRenderedWidth  ?: (_rawAVInfo.geometry.base_width  ?: 256);
    unsigned h = _lastRenderedHeight ?: (_rawAVInfo.geometry.base_height ?: 240);
    float    ar = _rawAVInfo.geometry.aspect_ratio;
    if (ar > 0.01f) { return CGSizeMake((CGFloat)(h * ar), (CGFloat)h); }
    return CGSizeMake((CGFloat)w, (CGFloat)h);
}

- (CGSize)bufferSize {
    unsigned w = _rawAVInfo.geometry.max_width  ?: (_rawAVInfo.geometry.base_width  ?: 256);
    unsigned h = _rawAVInfo.geometry.max_height ?: (_rawAVInfo.geometry.base_height ?: 240);
    return CGSizeMake((CGFloat)w, (CGFloat)h);
}

- (double)audioSampleRate {
    return (_rawAVInfo.timing.sample_rate > 0.0) ? _rawAVInfo.timing.sample_rate : 44100.0;
}

- (NSUInteger)channelCount { return 2; }

- (void)executeFrame {
    // The frame (retro_run plus every per-frame callback into the core, and the
    // rcheevos tick that reads core memory) runs inside the core-call gate, so a
    // save/load state on another thread can never overlap it. Bounded: when a
    // save holds the gate, skip this frame instead of parking the emulation
    // thread inside `@synchronized(self)`. Refused outright once teardown began.
    if (![_coreCallGate enterWithTimeout:kThinCoreGateFrameWait]) {
        return;
    }
    @try {
        [self runFrame];
        [self tickAchievements];
    } @finally {
        [_coreCallGate leave];
    }
}

// ---------------------------------------------------------------------------
// MARK: - loadFileAtPath / startEmulation overrides for PVEmulatorCore flow
// ---------------------------------------------------------------------------

- (BOOL)loadFileAtPath:(NSString *)path error:(NSError **)error {
    self.romPath = path;
    NSString *corePath = [self _resolvedCoreDylibPath];
    if (!corePath) {
        if (error) {
            *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                         code:10
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"Could not locate dylib for coreIdentifier '%@'", self.coreIdentifier ?: @"(nil)"]}];
        }
        return NO;
    }
    return [self loadCoreAtPath:corePath error:error];
}

- (BOOL)startsEmulationAsynchronously {
    return YES;
}

- (BOOL)bootInFlight {
    return _bootInFlight;
}

/// Kick the core boot off the main thread and return immediately.
///
/// `retro_init` + `retro_load_game` are seconds of work for a disc-based core
/// (flycast loads the Dreamcast BIOS, provisions VMUs and builds its render
/// pipeline). Running that inline here wedged the main run loop: this method is
/// reached from `PVEmulatorCore.startEmulation()`, which is `@MainActor`, so a
/// suspend/terminate request arriving mid-load went unanswered and FrontBoard
/// killed the app with `0x8BADF00D` ("failed to terminate gracefully after
/// 5.0s"). See the `kThin*WaitMainThread` budgets above — those bounded two
/// specific waits, but the bulk of the time is inside the core itself and can't
/// be bounded from out here.
///
/// What stays on main: nothing that the libretro contract pins there actually
/// is. `SET_HW_RENDER` fires from *inside* `retro_load_game`, so the EAGL
/// context is now created on the boot thread — but it is never *used* there:
/// `setupHardwareContextFBOWidth:height:` and every GL call in `runFrame` run on
/// the emulation thread and re-`setCurrentContext:` first, and
/// `teardownHardwareContext` does the same before its `glDelete*` calls. The
/// render delegate is only ever touched from those emulation-thread paths. No
/// UIView / CALayer attached to a hierarchy is created during boot.
///
/// A dedicated `NSThread` is used rather than a global `dispatch_queue` on
/// purpose: the boot thread exits when boot finishes, so it cannot hand a
/// pooled worker thread back to libdispatch with a stale current `EAGLContext`.
- (void)startEmulation {
    if (_bootInFlight) {
        WLOG(@"ThinFrontend: startEmulation ignored — a boot is already in flight");
        return;
    }
    if (_teardownStarted) {
        // This instance was stopped before. Booting again is only safe once
        // that teardown has really finished: the core may still be inside
        // `retro_deinit` on the teardown thread.
        const BOOL finished = _teardownDone
            && dispatch_semaphore_wait(_teardownDone, DISPATCH_TIME_NOW) == 0;
        if (finished) {
            dispatch_semaphore_signal(_teardownDone);
        }
        if (!finished || !_teardownCompletedCleanly.load()) {
            ELOG(@"ThinFrontend: startEmulation refused — the previous session's teardown has not finished");
            NSError *error = [NSError errorWithDomain:@"PVThinLibretroFrontend"
                                                 code:kThinErrorCodeCoreStillTearingDown
                                             userInfo:@{NSLocalizedDescriptionKey:
                                                 @"The previous game on this core is still shutting down."}];
            _bootInFlight = YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self _finishBootWithSuccess:NO error:error];
            });
            return;
        }
        _teardownStarted = NO;
        _teardownDone = nil;
        _teardownCorePath = nil;
    }
    _bootInFlight = YES;
    _startAborted = NO;
    _bootThread = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(_bootThreadMain:)
                                            object:self.romPath];
    _bootThread.name = @"PVThinLibretro-Boot";
    _bootThread.qualityOfService = NSQualityOfServiceUserInitiated;
    _bootThread.stackSize = kThinLifecycleThreadStackSize;
    [_bootThread start];
}

/// Body of `_bootThread`. Runs `startWithROMPath:` to completion, then hands the
/// result back to the main thread. `NSThread` retains its target for the
/// thread's lifetime, so `self` cannot be deallocated underneath this.
- (void)_bootThreadMain:(NSString *)romPath {
    @autoreleasepool {
        NSError *error = nil;
        BOOL ok = [self startWithROMPath:romPath error:&error];
        NSError *capturedError = error;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self _finishBootWithSuccess:ok error:capturedError];
        });
    }
}

/// Main-thread tail of the asynchronous boot.
- (void)_finishBootWithSuccess:(BOOL)success error:(NSError *)error {
    _bootInFlight = NO;
    _bootThread = nil;

    if (_startAborted) {
        // `-stopEmulation` was called while the core was still loading and
        // deferred the teardown to us. The core is quiescent now (nothing is
        // inside `retro_load_game` and the emulation loop was never started),
        // so it is safe to run the real teardown. On the failure path
        // `startWithROMPath:` already routed through
        // `-_abortStartAfterRetroInitUnloadingGame:`, which sets
        // `_coreDeinited`, so `-stopEmulation` correctly no-ops there.
        ILOG(@"ThinFrontend: boot finished after a teardown request — tearing down now");
        _startAborted = NO;
        [self stopEmulation];
        self.startCompletionBlock = nil;
        return;
    }

    if (!success) {
        ELOG(@"ThinFrontend: startWithROMPath failed: %@", error);
        // Surface the failure to the UI layer (PVEmulatorViewController observes
        // this notification and presents an alert with a "Return to Library"
        // action). Already on main, so the observer can update UI directly.
        NSDictionary *info = error
            ? @{ @"error": error,
                 @"coreIdentifier": self.coreIdentifier ?: @"" }
            : @{ @"coreIdentifier": self.coreIdentifier ?: @"" };
        [[NSNotificationCenter defaultCenter]
            postNotificationName:PVEmulatorCoreDidFailToStartNotification
                          object:nil
                        userInfo:info];
        void (^completion)(BOOL, NSError *) = self.startCompletionBlock;
        self.startCompletionBlock = nil;
        if (completion) { completion(NO, error); }
        return;
    }

    [self _allocateVideoBuffer];
    // _frameInterval ivar read by PVCoreObjCBridge emulation loop timing
    _frameInterval = (_rawAVInfo.timing.fps > 0.0) ? _rawAVInfo.timing.fps : 60.0;
    // Call post-load hook before starting the emulation loop thread so subclasses
    // can apply per-port device types in a thread-safe window.
    if (self.afterROMLoadBlock) {
        self.afterROMLoadBlock();
    }
    // `-[PVCoreObjCBridge startEmulation]` spawns the emulation-loop thread only
    // if `isRunning` and `skipEmulationLoop` are BOTH false when it runs, and it
    // is the only thing in the process that ever spawns it — a stale YES on
    // either flag turns the spawn into a silent no-op, after which the core never
    // advances past whatever `retro_load_game` produced and no code path is left
    // that can revive it. The main thread has been free for this whole boot, so
    // clear the one flag we can reach from here rather than trusting that nothing
    // wrote to it. (`isRunning` is `readonly` outside PVCoreObjCBridge itself;
    // it is covered instead by `PVEmulatorCore.setPauseEmulation(_:)` deferring
    // while `isBootPending`, which is also what keeps a mid-boot pause from
    // setting `skipEmulationLoop`. This is the second line of defence.) The thin
    // frontend has no self-driven loop, so `skipEmulationLoop` is never
    // legitimately YES for it.
    //
    // Logged BEFORE the reset on purpose: these two values are the only evidence
    // that the spawn was about to be swallowed, and once the reset lands the
    // symptom disappears without ever naming itself. A non-zero pair here is the
    // signature of the race described above.
    ILOG(@"ThinFrontend: boot completion — entry isRunning=%d skipEmulationLoop=%d",
         self.isRunning, self.skipEmulationLoop);
    self.skipEmulationLoop = NO;
    // Spawns the emulation loop thread. Until this line runs no thread holds
    // `@synchronized(self)`, which is why the boot can never contend with the
    // 60 fps emulation loop.
    [super startEmulation];

    void (^completion)(BOOL, NSError *) = self.startCompletionBlock;
    self.startCompletionBlock = nil;
    if (completion) { completion(YES, nil); }
}

// ---------------------------------------------------------------------------
// MARK: - Callback routing (delegate or direct-to-buffer)
// ---------------------------------------------------------------------------

- (void)_thinVideoRefresh:(const void *)data width:(unsigned)w height:(unsigned)h pitch:(size_t)pitch {
#if TARGET_OS_MACCATALYST
    if (data == RETRO_HW_FRAME_BUFFER_VALID && _playGL.active()) {
        data = _playGL.read(w, h, _hwRenderCallback.bottom_left_origin);
        if (!data) return;
        pitch = (size_t)w * 4;
    }
#endif
    // Track actual rendered dimensions so screenRect reflects reality.
    if (w > 0 && h > 0) {
        _lastRenderedWidth  = w;
        _lastRenderedHeight = h;
    }

    if (self.frontendDelegate) {
        [self.frontendDelegate libretroFrontend:self didRenderBuffer:data width:w height:h pitch:pitch];
        return;
    }

    static uint32_t _vkVideoRefreshCount = 0;
    static uint32_t _videoRefreshTotal = 0;
    _videoRefreshTotal++;
    if (_videoRefreshTotal <= 3) {
        ILOG(@"ThinFrontend: video_refresh #%u data=%p HW_VALID=%d w=%u h=%u ctxType=%d",
             _videoRefreshTotal, data, (data == RETRO_HW_FRAME_BUFFER_VALID),
             w, h, _hwRenderCallback.context_type);
    }
    if (data == RETRO_HW_FRAME_BUFFER_VALID) {
#if HAVE_VULKAN
        if (_hwRenderCallback.context_type == RETRO_HW_CONTEXT_VULKAN) {
            // Guard: skip rendering if Vulkan context is not yet finalized.
            // Cores may call video_refresh(HW_VALID) during retro_load_game
            // before the deferred Vulkan context is ready.
            if (_vulkanContextDeferred || !_vulkanDevice) {
                WLOG(@"ThinFrontend: ignoring video_refresh(HW_VALID) — Vulkan context not ready");
                return;
            }
            // Snapshot and clear pending command buffers under the lock so we don't
            // race with thin_vulkan_set_command_buffers (which may be called from
            // any thread per the libretro Vulkan interface spec).
            os_unfair_lock_lock(&_vulkanQueueLock);
            uint32_t pendingCount = _vulkanPendingCmdBufCount;
            VkCommandBuffer pendingCmds[64];
            if (pendingCount > 0) {
                memcpy(pendingCmds, _vulkanPendingCmdBufs, pendingCount * sizeof(VkCommandBuffer));
                _vulkanPendingCmdBufCount = 0;
            }
            os_unfair_lock_unlock(&_vulkanQueueLock);
            if (_vkVideoRefreshCount < 5 || (_vkVideoRefreshCount % 300 == 0)) {
                ILOG(@"ThinFrontend: Vulkan video_refresh #%u cmdBufs=%u hasImage=%d",
                     _vkVideoRefreshCount, pendingCount, _vulkanHasCurrentImage);
            }
            _vkVideoRefreshCount++;

            if (pendingCount > 0) {
                // Normal Vulkan path: submit the deferred command buffers now that
                // retro_video_refresh_t has been called (per libretro_vulkan.h spec).
                [self submitVulkanCommandBuffers:pendingCmds count:pendingCount];
                // submitVulkanCommandBuffers notifies the delegate if _vulkanHasCurrentImage.
            } else if (_vulkanHasCurrentImage) {
                // Async-compute path: core called set_image but no set_command_buffers.
                // The core submitted its own Vulkan command buffers internally, so the
                // GPU may still be writing to the VkImage. We submit a lightweight
                // no-op with a per-frame fence to wait only on this submission's
                // completion rather than stalling the entire queue with vkQueueWaitIdle.
                _vulkanHasCurrentImage = NO;
                os_unfair_lock_lock(&_vulkanQueueLock);

                VkSemaphore signalSem = _vulkanSignalSemaphore;
                _vulkanSignalSemaphore = VK_NULL_HANDLE;

                uint32_t waitCount = _vulkanWaitSemaphoreCount;
                VkSemaphore waitSems[8];
                VkPipelineStageFlags waitMasks[8];
                if (waitCount > 0) {
                    memcpy(waitSems,  _vulkanWaitSemaphores,    waitCount * sizeof(VkSemaphore));
                    memcpy(waitMasks, _vulkanWaitDstStageMask,  waitCount * sizeof(VkPipelineStageFlags));
                }
                _vulkanWaitSemaphoreCount = 0;

                // Use the per-frame fence for narrow GPU sync (same strategy as
                // submitVulkanCommandBuffers). Falls back to vkQueueWaitIdle only
                // when fences are unavailable. The fence is reset only here, right
                // before the submit, and armed only if the submit succeeds.
                const uint32_t slot = _vulkanFrameIndex;
                VkFence frameFence = VK_NULL_HANDLE;
                BOOL slotBusy = NO;
                VkResult result = VK_SUCCESS;
                // YES once the GPU is known to be done with the image (or there was
                // no way to check, as before); the frame is presented only then.
                BOOL frameComplete = NO;

                if (_vkQueueSubmit && _vulkanQueue) {
                    frameFence = thin_vulkan_prepare_frame_fence_locked(self, slot, &slotBusy);
                    VkSubmitInfo submitInfo = {
                        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
                        .waitSemaphoreCount = waitCount,
                        .pWaitSemaphores = waitCount > 0 ? waitSems : NULL,
                        .pWaitDstStageMask = waitCount > 0 ? waitMasks : NULL,
                        .commandBufferCount = 0,
                        .pCommandBuffers = NULL,
                        .signalSemaphoreCount = (signalSem != VK_NULL_HANDLE) ? 1u : 0u,
                        .pSignalSemaphores = (signalSem != VK_NULL_HANDLE) ? &signalSem : NULL,
                    };
                    result = _vkQueueSubmit(_vulkanQueue, 1, &submitInfo, frameFence);
                    if (result != VK_SUCCESS) {
                        // The fence was reset but never handed to the GPU; it stays
                        // disarmed so wait_sync_index and later submits skip it.
                        ELOG(@"ThinFrontend: async-compute vkQueueSubmit failed (result=%d) — "
                             @"slot %u fence left disarmed, frame dropped", result, slot);
                    } else if (frameFence) {
                        _vulkanFrameFenceArmed[slot] = YES;
                    } else if (!slotBusy) {
                        // No fences on this device: full-queue stall (needs the queue lock).
                        if (_vkQueueWaitIdle) {
                            _vkQueueWaitIdle(_vulkanQueue);
                        }
                        frameComplete = YES;
                    }
                } else {
                    if (_vkQueueWaitIdle && _vulkanQueue) {
                        _vkQueueWaitIdle(_vulkanQueue);
                    }
                    frameComplete = YES;
                }

                // This wait stays under the lock, as before: it keeps set_image (which
                // takes the lock) from swapping _vulkanCurrentVkImage while we wait,
                // so the image notified below is the one this fence covers. The
                // bounded timeout keeps it from deadlocking.
                if (result == VK_SUCCESS && frameFence) {
                    frameComplete = thin_vulkan_wait_frame_fence(_vulkanDevice, _vkWaitForFences, frameFence,
                                                                 slot, "async-compute video_refresh");
                }

                // Advance the slot whether or not the submit succeeded (as
                // submitVulkanCommandBuffers does), so the index the core reads via
                // get_sync_index never falls out of step with ours.
                _vulkanFrameIndex = (slot + 1) % THIN_VULKAN_SYNC_SLOTS;
                os_unfair_lock_unlock(&_vulkanQueueLock);
                if (frameComplete) {
                    [self notifyRenderDelegateOfVulkanFrame:nil];
                }
            }
            return;
        }
#endif // HAVE_VULKAN
        id renderDelegate = self.renderDelegate;
        if ([renderDelegate respondsToSelector:@selector(didRenderFrameOnAlternateThread)]) {
            [renderDelegate didRenderFrameOnAlternateThread];
        }
        return;
    }

    if (!data || !_videoBufferData) {
        static uint32_t _nullFrameCount = 0;
        if (_nullFrameCount < 5) {
            ILOG(@"ThinFrontend: video_refresh NULL frame (data=%p vbuf=%p) #%u", data, _videoBufferData, _nullFrameCount);
        }
        _nullFrameCount++;
        return;
    }
    NSUInteger maxW = (_rawAVInfo.geometry.max_width  ?: w);
    NSUInteger maxH = (_rawAVInfo.geometry.max_height ?: h);
    NSUInteger bpp  = (_retroPixelFormat == RETRO_PIXEL_FORMAT_XRGB8888) ? 4 : 2;
    NSUInteger dstStride  = maxW * bpp;
    NSUInteger copyW = MIN(w, maxW);
    NSUInteger copyH = MIN((NSUInteger)h, maxH);
    vImage_Buffer src = { .data = (void *)data,       .height = copyH, .width = copyW, .rowBytes = pitch    };
    vImage_Buffer dst = { .data = _videoBufferData,   .height = copyH, .width = copyW, .rowBytes = dstStride };
    vImageCopyBuffer(&src, &dst, bpp, kvImageNoFlags);
}

- (void)_thinAudioSample:(int16_t)left right:(int16_t)right {
    if (_audioPaused) return; // Discard audio while paused
    if (self.frontendDelegate) {
        [self.frontendDelegate libretroFrontend:self didEmitAudioLeft:left right:right];
        return;
    }
    int16_t buf[2] = {left, right};
    [self _thinWriteAudio:buf bytes:sizeof(buf)];
}

- (size_t)_thinAudioSampleBatch:(const int16_t *)data frames:(size_t)frames {
    if (_audioPaused) return frames; // Discard audio while paused (consume to avoid backpressure)
    if (self.frontendDelegate) {
        return [self.frontendDelegate libretroFrontend:self didEmitAudioBatch:data frames:frames];
    }
    [self _thinWriteAudio:data bytes:frames * 2 * sizeof(int16_t)];
    return frames;
}

/// Writes core audio to the output ring, counting what doesn't fit: the
/// ring either drops the write or overwrites unplayed audio, and both are heard
/// as a gap.
- (void)_thinWriteAudio:(const void *)data bytes:(NSUInteger)bytes {
    id<RingBufferProtocol> ring = [self ringBufferAtIndex:0];
    if (!ring) return;
    const NSInteger room = ring.availableBytesForWriting;
    if ((NSInteger)bytes > room) {
        _paceAudioOverflowBytes += bytes - (NSUInteger)MAX(room, 0);
    }
    [ring write:data size:bytes];
}

/// Seconds of emulation per `[PACE]` log line.
static const double kThinPaceLogWindow = 10.0;

/// Accumulates one frame's retro_run time and logs a `[PACE]` summary once per
/// `kThinPaceLogWindow`. A core that runs slower than real time shows retro_run
/// over budget and fewer frames per second than the loop's rate. A loop paced at
/// a different rate than the core reports shows a "core" and "loop" mismatch and
/// audio overflow while retro_run stays under budget.
- (void)_thinRecordFramePace:(double)runSeconds {
    const double now = CACurrentMediaTime();
    if (_paceWindowStart == 0) {
        _paceWindowStart = now;
    }
    const NSTimeInterval budget = self.emulationFrameDuration;
    _paceFrames++;
    _paceRunTotal += runSeconds;
    _paceRunMax = MAX(_paceRunMax, runSeconds);
    if (budget > 0 && runSeconds > budget) {
        _paceOverBudget++;
    }

    const double elapsed = now - _paceWindowStart;
    if (elapsed < kThinPaceLogWindow) {
        return;
    }
    // A window that spans a pause would understate frames per second.
    const BOOL spansPause = elapsed > kThinPaceLogWindow * 2;
    const double audioBytesPerSecond = _rawAVInfo.timing.sample_rate * 2 * sizeof(int16_t);
    const double overflowMs = audioBytesPerSecond > 0
        ? (double)_paceAudioOverflowBytes / audioBytesPerSecond * 1000.0 : 0;
    if (!spansPause) {
        ILOG(@"[PACE] %@: core %.3f fps, loop %.3f Hz, ran %.2f frames/s | retro_run avg %.2f ms, max %.2f ms, "
             @"%u/%u over the %.2f ms budget | audio overflow %.0f ms",
             self.coreIdentifier, _rawAVInfo.timing.fps, budget > 0 ? 1.0 / budget : 0.0, _paceFrames / elapsed,
             _paceRunTotal / _paceFrames * 1000.0, _paceRunMax * 1000.0,
             _paceOverBudget, _paceFrames, budget * 1000.0, overflowMs);
    }
    _paceWindowStart = now;
    _paceFrames = 0;
    _paceOverBudget = 0;
    _paceRunTotal = 0;
    _paceRunMax = 0;
    _paceAudioOverflowBytes = 0;
}

- (void)_thinInputPoll {
    // Latched mouse presses the core read last frame have done their job.
    _mouseButtonsLatched &= ~_mouseButtonsReported;
    _mouseButtonsReported = 0;
    static bool s_loggedPoll = false;
    if (!s_loggedPoll) {
        ILOG(@"ThinFrontend: _thinInputPoll called (delegate=%@, joypad[0]=0x%04X, inputPollBlock=%@)", self.frontendDelegate, _joypadState[0], self.inputPollBlock ? @"YES" : @"NO");
        s_loggedPoll = true;
    }
    if (self.frontendDelegate) {
        [self.frontendDelegate libretroFrontendPollInput:self];
    }
    // Poll physical GCControllers if the Swift core registered a poll block
    if (self.inputPollBlock) {
        self.inputPollBlock();
    }
}

- (int16_t)_thinInputStatePort:(unsigned)port device:(unsigned)dev index:(unsigned)idx id:(unsigned)bid {
    // One-shot diagnostic: confirm core is actually polling input
    static bool s_loggedInputPoll = false;
    if (!s_loggedInputPoll) {
        ILOG(@"ThinFrontend: ✅ Core is polling input (port=%u dev=%u idx=%u id=%u) delegate=%@", port, dev, idx, bid, self.frontendDelegate);
        s_loggedInputPoll = true;
    }

    // Name the device class the core reads on each port, once per load. On-screen and responder
    // presses land in the joypad bitmask; a core polling a port as a light gun, mouse or pointer
    // reads other fields, so its face buttons go dead while the d-pad may still work.
    {
        const unsigned devClass = dev & RETRO_DEVICE_MASK;
        // 8 ports x 8 base classes (NONE..POINTER are 0-6) fill the 64-bit mask.
        if (port < THIN_MAX_PLAYERS && devClass < 8) {
            const uint64_t bit = 1ull << (port * 8 + devClass);
            if ((_inputDiagLoggedDevices & bit) == 0) {
                _inputDiagLoggedDevices |= bit;
                ILOG(@"[INPUT-DIAG] ThinFrontend: core reads port=%u device=%u (class %u) idx=%u id=%u; port device set=%u",
                     port, dev, devClass, idx, bid, _portDeviceTypes[port]);
            }
        }
    }

    if (self.frontendDelegate) {
        return [self.frontendDelegate libretroFrontend:self inputStateForPort:port device:dev index:idx id:bid];
    }

    // Direct bitmask-based input (used by PVThinLibretroCore Swift responder protocols)
    if (port >= THIN_MAX_PLAYERS) return 0;

    unsigned deviceType = dev & RETRO_DEVICE_MASK;

    if (deviceType == RETRO_DEVICE_JOYPAD) {
        if (bid == RETRO_DEVICE_ID_JOYPAD_MASK) {
            // Bitmask query — return all buttons at once
            // Log when state is non-zero (throttled)
            static uint64_t s_lastNonZeroLog = 0;
            if (_joypadState[port] != 0) {
                uint64_t now = (uint64_t)(CACurrentMediaTime() * 1000);
                if (now - s_lastNonZeroLog > 500) { // Max once per 500ms
                    ILOG(@"ThinFrontend: input_state BITMASK port=%u → 0x%04X", port, _joypadState[port]);
                    s_lastNonZeroLog = now;
                }
            }
            return _joypadState[port];
        }
        if (bid <= 15) {
            return (_joypadState[port] >> bid) & 1;
        }
        return 0;
    }

    if (deviceType == RETRO_DEVICE_ANALOG) {
        // idx: 0 = left stick, 1 = right stick
        // bid: 0 = X axis, 1 = Y axis
        if (idx <= 1 && bid <= 1) {
            return _analogState[port][idx * 2 + bid];
        }
        return 0;
    }

    if (deviceType == RETRO_DEVICE_KEYBOARD) {
        if (bid < 512) {
            return _keyState[bid] ? 1 : 0;
        }
        return 0;
    }

    if (deviceType == RETRO_DEVICE_MOUSE) {
        switch (bid) {
            case RETRO_DEVICE_ID_MOUSE_X: {
                int16_t dx = _mouseRelX;
                _mouseRelX = 0; // consume delta after read
                return dx;
            }
            case RETRO_DEVICE_ID_MOUSE_Y: {
                int16_t dy = _mouseRelY;
                _mouseRelY = 0; // consume delta after read
                return dy;
            }
            default: {
                // Button ids (LEFT, RIGHT, MIDDLE, wheels, BUTTON_4/5) are bit indices.
                if (bid > 31) return 0;
                const uint32_t bit = 1u << bid;
                _mouseButtonsReported |= (_mouseButtonsLatched & bit);
                return ((_mouseButtons | _mouseButtonsLatched) & bit) ? 1 : 0;
            }
        }
    }

    if (deviceType == RETRO_DEVICE_POINTER) {
        switch (bid) {
            case RETRO_DEVICE_ID_POINTER_X:
                return _pointerX;
            case RETRO_DEVICE_ID_POINTER_Y:
                return _pointerY;
            case RETRO_DEVICE_ID_POINTER_PRESSED:
                return _pointerPressed ? 1 : 0;
            case RETRO_DEVICE_ID_POINTER_COUNT:
                return _pointerPressed ? 1 : 0;
            default:
                return 0;
        }
    }

    if (deviceType == RETRO_DEVICE_LIGHTGUN) {
        switch (bid) {
            case RETRO_DEVICE_ID_LIGHTGUN_SCREEN_X:
                return _lightgunX;
            case RETRO_DEVICE_ID_LIGHTGUN_SCREEN_Y:
                return _lightgunY;
            case RETRO_DEVICE_ID_LIGHTGUN_IS_OFFSCREEN:
                return _lightgunIsOffscreen ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_TRIGGER:
                return _lightgunTrigger ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_RELOAD:
                return _lightgunReload ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_AUX_A:
                return _lightgunAuxA ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_AUX_B:
                return _lightgunAuxB ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_START:
                return _lightgunStart ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_SELECT:
                return _lightgunSelect ? 1 : 0;
            case RETRO_DEVICE_ID_LIGHTGUN_DPAD_UP:
                return (_joypadState[port] >> RETRO_DEVICE_ID_JOYPAD_UP) & 1;
            case RETRO_DEVICE_ID_LIGHTGUN_DPAD_DOWN:
                return (_joypadState[port] >> RETRO_DEVICE_ID_JOYPAD_DOWN) & 1;
            case RETRO_DEVICE_ID_LIGHTGUN_DPAD_LEFT:
                return (_joypadState[port] >> RETRO_DEVICE_ID_JOYPAD_LEFT) & 1;
            case RETRO_DEVICE_ID_LIGHTGUN_DPAD_RIGHT:
                return (_joypadState[port] >> RETRO_DEVICE_ID_JOYPAD_RIGHT) & 1;
            default:
                return 0;
        }
    }

    return 0;
}

// ---------------------------------------------------------------------------
// MARK: - Input state management
// ---------------------------------------------------------------------------

- (void)setButton:(unsigned)buttonId pressed:(BOOL)pressed forPlayer:(unsigned)player {
    if (player >= THIN_MAX_PLAYERS || buttonId > 15) return;
    if (pressed) {
        _joypadState[player] |= (1 << buttonId);
        ILOG(@"ThinFrontend: setButton %u pressed for player %u → joypadState=0x%04X", buttonId, player, _joypadState[player]);
    } else {
        _joypadState[player] &= ~(1 << buttonId);
    }
}

- (void)setAnalogIndex:(unsigned)index axis:(unsigned)axis value:(int16_t)value forPlayer:(unsigned)player {
    if (player >= THIN_MAX_PLAYERS || index > 1 || axis > 1) return;
    _analogState[player][index * 2 + axis] = value;
}

- (void)clearAllInput {
    memset(_joypadState, 0, sizeof(_joypadState));
    memset(_analogState, 0, sizeof(_analogState));
    memset(_keyState, 0, sizeof(_keyState));
    _mouseRelX = 0;
    _mouseRelY = 0;
    _mouseButtons = 0;
    _mouseButtonsLatched = 0;
    _mouseButtonsReported = 0;
    _pointerX = 0;
    _pointerY = 0;
    _pointerPressed = false;
    // Reset light-gun state to prevent stale values across resets/pause/resume
    _lightgunX           = 0;
    _lightgunY           = 0;
    _lightgunIsOffscreen = false;
    _lightgunTrigger     = false;
    _lightgunReload      = false;
    _lightgunAuxA        = false;
    _lightgunAuxB        = false;
    _lightgunStart       = false;
    _lightgunSelect      = false;
}

// MARK: Keyboard input

- (void)setKeyState:(unsigned)keycode pressed:(BOOL)pressed {
    if (keycode < 512) {
        _keyState[keycode] = pressed ? true : false;
    }
    // Also forward to the core's keyboard callback if registered
    if (_keyboardEventCb) {
        _keyboardEventCb(pressed, (enum retro_key)keycode, 0, RETROKMOD_NONE);
    }
}

// MARK: Mouse input

- (void)setMouseDeltaX:(int16_t)dx deltaY:(int16_t)dy {
    _mouseRelX += dx;
    _mouseRelY += dy;
}

- (void)setMouseButton:(unsigned)button pressed:(BOOL)pressed {
    if (button > 31) return;
    if (pressed) {
        _mouseButtons |= (1 << button);
        _mouseButtonsLatched |= (1 << button);
    } else {
        _mouseButtons &= ~(1 << button);
    }
}

// MARK: Pointer (touch) input

- (void)setPointerX:(int16_t)x y:(int16_t)y pressed:(BOOL)pressed {
    _pointerX = x;
    _pointerY = y;
    _pointerPressed = pressed ? true : false;
}

// MARK: Light gun input

- (void)setLightgunX:(int16_t)x
                   y:(int16_t)y
             trigger:(BOOL)trigger
                auxA:(BOOL)auxA
                auxB:(BOOL)auxB
               start:(BOOL)start
              select:(BOOL)select
         isOffscreen:(BOOL)isOffscreen
              reload:(BOOL)reload {
    _lightgunX          = x;
    _lightgunY          = y;
    _lightgunTrigger    = trigger    ? true : false;
    _lightgunAuxA       = auxA       ? true : false;
    _lightgunAuxB       = auxB       ? true : false;
    _lightgunStart      = start      ? true : false;
    _lightgunSelect     = select     ? true : false;
    _lightgunIsOffscreen = isOffscreen ? true : false;
    _lightgunReload     = reload     ? true : false;
}

// ---------------------------------------------------------------------------
// MARK: - Sensor interface implementation (CoreMotion)
// ---------------------------------------------------------------------------

- (BOOL)_sensorSetState:(enum retro_sensor_action)action rate:(unsigned)rate port:(unsigned)port {
#if PV_HAS_COREMOTION
    if (!_motionManager) {
        _motionManager = [[CMMotionManager alloc] init];
    }
    NSTimeInterval interval = (rate > 0) ? (1.0 / (NSTimeInterval)rate) : (1.0 / 60.0);

    switch (action) {
        case RETRO_SENSOR_ACCELEROMETER_ENABLE:
            if (_motionManager.isAccelerometerAvailable && !_accelerometerActive) {
                _motionManager.accelerometerUpdateInterval = interval;
                [_motionManager startAccelerometerUpdatesToQueue:[NSOperationQueue mainQueue]
                    withHandler:^(CMAccelerometerData *data, NSError *error) {
                        if (data) {
                            self->_sensorAccelX = (float)data.acceleration.x;
                            self->_sensorAccelY = (float)data.acceleration.y;
                            self->_sensorAccelZ = (float)data.acceleration.z;
                        }
                    }];
                _accelerometerActive = YES;
                ILOG(@"ThinFrontend: accelerometer enabled (rate=%u Hz)", rate);
            }
            return true;

        case RETRO_SENSOR_ACCELEROMETER_DISABLE:
            if (_accelerometerActive) {
                [_motionManager stopAccelerometerUpdates];
                _accelerometerActive = NO;
                _sensorAccelX = _sensorAccelY = _sensorAccelZ = 0.0f;
                ILOG(@"ThinFrontend: accelerometer disabled");
            }
            return true;

        case RETRO_SENSOR_GYROSCOPE_ENABLE:
            if (_motionManager.isGyroAvailable && !_gyroscopeActive) {
                _motionManager.gyroUpdateInterval = interval;
                [_motionManager startGyroUpdatesToQueue:[NSOperationQueue mainQueue]
                    withHandler:^(CMGyroData *data, NSError *error) {
                        if (data) {
                            self->_sensorGyroX = (float)data.rotationRate.x;
                            self->_sensorGyroY = (float)data.rotationRate.y;
                            self->_sensorGyroZ = (float)data.rotationRate.z;
                        }
                    }];
                _gyroscopeActive = YES;
                ILOG(@"ThinFrontend: gyroscope enabled (rate=%u Hz)", rate);
            }
            return true;

        case RETRO_SENSOR_GYROSCOPE_DISABLE:
            if (_gyroscopeActive) {
                [_motionManager stopGyroUpdates];
                _gyroscopeActive = NO;
                _sensorGyroX = _sensorGyroY = _sensorGyroZ = 0.0f;
                ILOG(@"ThinFrontend: gyroscope disabled");
            }
            return true;

        case RETRO_SENSOR_ILLUMINANCE_ENABLE:
            // Ambient light sensor is not directly accessible on iOS via CoreMotion.
            // Would need a private API or screen brightness heuristic.
            DLOG(@"ThinFrontend: illuminance sensor not available");
            return false;

        case RETRO_SENSOR_ILLUMINANCE_DISABLE:
            _sensorIlluminance = 0.0f;
            return true;

        default:
            return false;
    }
#else
    // No CoreMotion on this platform (tvOS, macOS, etc.)
    DLOG(@"ThinFrontend: sensor interface not available on this platform");
    return false;
#endif
}

- (float)_sensorGetInput:(unsigned)sensorId port:(unsigned)port {
    switch (sensorId) {
        case RETRO_SENSOR_ACCELEROMETER_X: return _sensorAccelX;
        case RETRO_SENSOR_ACCELEROMETER_Y: return _sensorAccelY;
        case RETRO_SENSOR_ACCELEROMETER_Z: return _sensorAccelZ;
        case RETRO_SENSOR_GYROSCOPE_X:     return _sensorGyroX;
        case RETRO_SENSOR_GYROSCOPE_Y:     return _sensorGyroY;
        case RETRO_SENSOR_GYROSCOPE_Z:     return _sensorGyroZ;
        case RETRO_SENSOR_ILLUMINANCE:     return _sensorIlluminance;
        default: return 0.0f;
    }
}

// ---------------------------------------------------------------------------
// MARK: - Location interface implementation (CoreLocation)
// ---------------------------------------------------------------------------

- (BOOL)_locationStart {
#if PV_HAS_CORELOCATION
    if (_locationActive) return true;
    if (!_locationManager) {
        _locationManager = [[CLLocationManager alloc] init];
        _locationManager.desiredAccuracy = kCLLocationAccuracyBest;
        _locationManager.distanceFilter = kCLDistanceFilterNone;
        // Note: NSLocationWhenInUseUsageDescription must be in Info.plist.
        // On iOS 13.4+ authorization is requested lazily by the system.
        if ([_locationManager respondsToSelector:@selector(requestWhenInUseAuthorization)]) {
            [_locationManager requestWhenInUseAuthorization];
        }
    }
    [_locationManager startUpdatingLocation];
    _locationActive = YES;
    _locationUpdatedSinceLastRead = NO;
    ILOG(@"ThinFrontend: location services started");
    return true;
#else
    DLOG(@"ThinFrontend: location interface not available on this platform");
    return false;
#endif
}

- (void)_locationStop {
#if PV_HAS_CORELOCATION
    if (!_locationActive) return;
    [_locationManager stopUpdatingLocation];
    _locationActive = NO;
    ILOG(@"ThinFrontend: location services stopped");
#endif
}

- (BOOL)_locationGetPositionLat:(double *)lat lon:(double *)lon
                  horizAccuracy:(double *)ha vertAccuracy:(double *)va {
#if PV_HAS_CORELOCATION
    // Read the latest location from CLLocationManager
    CLLocation *loc = _locationManager.location;
    if (loc) {
        _lastLatitude = loc.coordinate.latitude;
        _lastLongitude = loc.coordinate.longitude;
        _lastHorizAccuracy = loc.horizontalAccuracy;
        _lastVertAccuracy = loc.verticalAccuracy;
        _locationUpdatedSinceLastRead = YES;
    }

    if (!_locationUpdatedSinceLastRead) {
        // No update since last read — return zeros per libretro spec
        if (lat) *lat = 0.0;
        if (lon) *lon = 0.0;
        if (ha)  *ha  = 0.0;
        if (va)  *va  = 0.0;
        return false;
    }

    if (lat) *lat = _lastLatitude;
    if (lon) *lon = _lastLongitude;
    if (ha)  *ha  = _lastHorizAccuracy;
    if (va)  *va  = _lastVertAccuracy;
    _locationUpdatedSinceLastRead = NO;
    return true;
#else
    if (lat) *lat = 0.0;
    if (lon) *lon = 0.0;
    if (ha)  *ha  = 0.0;
    if (va)  *va  = 0.0;
    return false;
#endif
}

// ---------------------------------------------------------------------------
// MARK: - Private helpers
// ---------------------------------------------------------------------------

- (nullable NSString *)_resolvedCoreDylibPath {
    NSString *identifier = self.coreIdentifier;
    if (!identifier) { ELOG(@"ThinFrontend: coreIdentifier not set"); return nil; }

    NSString *frameworkFolder, *executableName;
    if ([identifier hasSuffix:@".libretro.framework"]) {
        frameworkFolder = identifier;
        executableName  = [identifier stringByDeletingPathExtension]; // drops .framework
    } else if ([identifier hasSuffix:@".libretro"]) {
        frameworkFolder = [identifier stringByAppendingPathExtension:@"framework"];
        executableName  = identifier;
    } else {
        executableName  = [NSString stringWithFormat:@"%@.libretro", identifier];
        frameworkFolder = [NSString stringWithFormat:@"%@.libretro.framework", identifier];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *bases = @[
        [NSBundle mainBundle].privateFrameworksPath ?: @"",
        [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Frameworks"],
    ];
    for (NSString *base in bases) {
        if (!base.length) continue;
        NSString *frameworkPath = [base stringByAppendingPathComponent:frameworkFolder];
        if (![fm fileExistsAtPath:frameworkPath]) continue;
        NSBundle *bundle = [NSBundle bundleWithPath:frameworkPath];
        if (bundle.executablePath && [fm fileExistsAtPath:bundle.executablePath]) {
            return bundle.executablePath;
        }
        NSString *direct = [frameworkPath stringByAppendingPathComponent:executableName];
        if ([fm fileExistsAtPath:direct]) return direct;
    }
    ELOG(@"ThinFrontend: dylib not found for identifier '%@'", identifier);
    return nil;
}

- (void)_allocateVideoBuffer {
    if (_videoBufferData) { free(_videoBufferData); _videoBufferData = NULL; }
    unsigned maxW = _rawAVInfo.geometry.max_width  ?: (_rawAVInfo.geometry.base_width  ?: 1024);
    unsigned maxH = _rawAVInfo.geometry.max_height ?: (_rawAVInfo.geometry.base_height ?: 1024);
    NSUInteger bpp = (_retroPixelFormat == RETRO_PIXEL_FORMAT_XRGB8888) ? 4 : 2;
    _videoBufferBytesPerRow = (NSUInteger)maxW * bpp;
    _videoBufferData = (uint8_t *)calloc(1, _videoBufferBytesPerRow * (NSUInteger)maxH);
    ILOG(@"ThinFrontend: video buffer %ux%u (%lu bytes/row)", maxW, maxH, (unsigned long)_videoBufferBytesPerRow);
}

- (PVLibretroHWContextType)hwContextType {
    switch (_hwRenderCallback.context_type) {
        case RETRO_HW_CONTEXT_OPENGLES2:        return PVLibretroHWContextOpenGLES2;
        case RETRO_HW_CONTEXT_OPENGLES3:        return PVLibretroHWContextOpenGLES3;
        case RETRO_HW_CONTEXT_OPENGLES_VERSION: return PVLibretroHWContextOpenGLESVer;
        default: return PVLibretroHWContextNone;
    }
}

- (BOOL)usesHardwareRendering {
    return _hwRenderRequested;
}

/// Returns YES when a HW-render core is loaded so PVMetalViewController
/// uses the OpenGL rendering path (IOSurface + didRenderFrameOnAlternateThread)
/// instead of the software buffer upload path.
///
/// This path is intentionally enabled on both iOS and tvOS — both platforms
/// support Metal + IOSurface-backed textures. Only macOS/Catalyst is excluded
/// because the EAGL/IOSurface bridge APIs are unavailable there.
- (BOOL)rendersToOpenGL {
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    return _hwRenderRequested;
#else
    return NO;
#endif
}

- (BOOL)rendersToVulkan {
#if HAVE_VULKAN
    return _hwRenderRequested && _hwRenderCallback.context_type == RETRO_HW_CONTEXT_VULKAN;
#else
    return NO;
#endif
}

// ---------------------------------------------------------------------------
// MARK: - Core option parsing helpers
// ---------------------------------------------------------------------------

/// Parse a v1 retro_core_option_definition into our NSDictionary metadata format.
/// MUST be called with _optionsLock held.
- (void)_parseV1OptionDefinition:(const struct retro_core_option_definition *)def {
    NSString *key = [NSString stringWithUTF8String:def->key];
    NSString *desc = def->desc ? [NSString stringWithUTF8String:def->desc] : key;
    id info = def->info ? (id)[NSString stringWithUTF8String:def->info] : [NSNull null];

    NSMutableArray *valuesArray = [NSMutableArray array];
    for (int i = 0; i < RETRO_NUM_CORE_OPTION_VALUES_MAX && def->values[i].value; i++) {
        NSString *val = [NSString stringWithUTF8String:def->values[i].value];
        NSString *label = def->values[i].label
            ? [NSString stringWithUTF8String:def->values[i].label]
            : val;
        [valuesArray addObject:@{@"value": val, @"label": label}];
    }

    NSString *defaultVal = def->default_value
        ? [NSString stringWithUTF8String:def->default_value]
        : ((valuesArray.count > 0) ? valuesArray[0][@"value"] : @"");

    if (!_coreOptions[key]) {
        _coreOptions[key] = defaultVal;
    }

    [_coreOptionDefinitions addObject:@{
        @"key": key,
        @"desc": desc,
        @"info": info,
        @"category": [NSNull null],
        @"values": valuesArray,
        @"default": defaultVal
    }];
}

/// Parse a retro_core_options_v2 struct (categories + definitions).
/// MUST be called with _optionsLock held.
- (void)_parseCoreOptionsV2:(const struct retro_core_options_v2 *)opts {
    [_coreOptionDefinitions removeAllObjects];
    [_coreOptionCategories removeAllObjects];
    [_coreOptionVisibility removeAllObjects];

    // Parse categories
    if (opts->categories) {
        for (const struct retro_core_option_v2_category *cat = opts->categories; cat->key; cat++) {
            NSString *catKey = [NSString stringWithUTF8String:cat->key];
            NSString *catDesc = cat->desc ? [NSString stringWithUTF8String:cat->desc] : catKey;
            id catInfo = cat->info ? (id)[NSString stringWithUTF8String:cat->info] : [NSNull null];
            [_coreOptionCategories addObject:@{
                @"key": catKey,
                @"desc": catDesc,
                @"info": catInfo
            }];
        }
    }

    // Parse definitions
    if (opts->definitions) {
        for (const struct retro_core_option_v2_definition *def = opts->definitions; def->key; def++) {
            NSString *key = [NSString stringWithUTF8String:def->key];
            NSString *desc = def->desc ? [NSString stringWithUTF8String:def->desc] : key;
            id info = def->info ? (id)[NSString stringWithUTF8String:def->info] : [NSNull null];
            id category = def->category_key && strlen(def->category_key) > 0
                ? (id)[NSString stringWithUTF8String:def->category_key]
                : [NSNull null];

            NSMutableArray *valuesArray = [NSMutableArray array];
            for (int i = 0; i < RETRO_NUM_CORE_OPTION_VALUES_MAX && def->values[i].value; i++) {
                NSString *val = [NSString stringWithUTF8String:def->values[i].value];
                NSString *label = def->values[i].label
                    ? [NSString stringWithUTF8String:def->values[i].label]
                    : val;
                [valuesArray addObject:@{@"value": val, @"label": label}];
            }

            NSString *defaultVal = def->default_value
                ? [NSString stringWithUTF8String:def->default_value]
                : ((valuesArray.count > 0) ? valuesArray[0][@"value"] : @"");

            if (!_coreOptions[key]) {
                _coreOptions[key] = defaultVal;
            }

            [_coreOptionDefinitions addObject:@{
                @"key": key,
                @"desc": desc,
                @"info": info,
                @"category": category,
                @"values": valuesArray,
                @"default": defaultVal
            }];
        }
    }
}

// ---------------------------------------------------------------------------
// MARK: - Environment callback handler
// ---------------------------------------------------------------------------

/// Central switch for all RETRO_ENVIRONMENT_* commands.
/// Only depends on libretro.h structs — no RetroArch internals.
- (BOOL)handleEnvironmentCommand:(unsigned)cmd data:(void *)data {
    switch (cmd) {

        // ---- Rotation ----
        //
        // Report rotation as UNSUPPORTED. The return value of this callback is a
        // contract: `true` means "the frontend will rotate the framebuffer for
        // you", and cores probe it before deciding who owns the rotation.
        //
        // The thin wrapper has no display-side rotation (no equivalent of
        // RetroArch's `video_driver_set_rotation`), so answering `true` was
        // a lie that actively broke vertical arcade games. mame2003-plus, for
        // example, probes with `environ_cb(SET_ROTATION, &mode)` in
        // `mame2003_video_init_orientation()`: on `true` it cancels its own
        // internal rotation but still sets `video_hw_transpose`, so it reports
        // TRANSPOSED (portrait) geometry while emitting an UNROTATED (landscape)
        // buffer. The result was Donkey Kong et al. drawn sideways and stretched
        // to fill a portrait viewport (issue #3632).
        //
        // Returning `false` makes the core rotate internally, which keeps its
        // reported geometry and its pixels in the same orientation. This matches
        // RetroArch's behaviour when `video_allow_rotate` is off
        // (see `runloop.c`, RETRO_ENVIRONMENT_SET_ROTATION).
        //
        // Cores that ignore the return value and rely on frontend rotation are
        // no worse off than before — they were never being rotated either way.
        case RETRO_ENVIRONMENT_SET_ROTATION:
            ILOG(@"ThinEnv SET_ROTATION %u — declining; core will rotate internally", data ? *(unsigned *)data : 0);
            return false;

        // ---- Pixel format ----
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            enum retro_pixel_format fmt = *(enum retro_pixel_format *)data;
            ILOG(@"ThinEnv SET_PIXEL_FORMAT %d", (int)fmt);
            _retroPixelFormat = fmt;
            return true;
        }

        // ---- Can dupe ----
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            if (data) *(bool *)data = true;
            return true;

        // ---- Logging ----
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
            struct retro_log_callback *cb = (struct retro_log_callback *)data;
            cb->log = thin_core_log;
            return true;
        }

        // ---- System / save directories ----
        // Use inherited BIOSPath/saveStatePath from PVCoreObjCBridge (set by PVEmulatorCore)
        // rather than the local _biosPath/_savePath which may not be set.
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: {
            NSString *sysDir = [self _systemSpecificDirectory];
            if (!sysDir) return false;
            // Cache the C string so the pointer stays valid for the core's lifetime.
            if (_systemDirCString) free(_systemDirCString);
            _systemDirCString = strdup(sysDir.UTF8String);
            if (data) *(const char **)data = _systemDirCString;
            DLOG(@"ThinEnv GET_SYSTEM_DIRECTORY: %@", sysDir);
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: {
            NSString *saveDir = self.batterySavesPath ?: _savePath;
            if (!saveDir) return false;
            // Ensure the directory exists. Some cores (e.g. Beetle Saturn,
            // yabasanshiro) write their backup/internal RAM file directly into
            // the save directory during retro_load_game via a raw fopen. If the
            // directory doesn't exist yet, that create fails silently, the
            // backup RAM is never persisted/formatted on disk, and the Saturn
            // BIOS reports "system memory is not ready for use, please clear…".
            [[NSFileManager defaultManager] createDirectoryAtPath:saveDir
                                      withIntermediateDirectories:YES
                                                       attributes:nil
                                                            error:NULL];
            if (_saveDirCString) free(_saveDirCString);
            _saveDirCString = strdup(saveDir.UTF8String);
            if (data) *(const char **)data = _saveDirCString;
            DLOG(@"ThinEnv GET_SAVE_DIRECTORY: %@", saveDir);
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
        /* RETRO_ENVIRONMENT_GET_CONTENT_DIRECTORY is the same value (30) */
        {
            NSString *assetsDir = self.BIOSPath ?: _biosPath;
            if (!assetsDir) return false;
            if (_coreAssetsDirCString) free(_coreAssetsDirCString);
            _coreAssetsDirCString = strdup(assetsDir.UTF8String);
            if (data) *(const char **)data = _coreAssetsDirCString;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH: {
            // Return empty — the thin frontend doesn't have a fixed "libretro path"
            if (data) *(const char **)data = NULL;
            return false;
        }

        // ---- Core options (v1) ----
        case RETRO_ENVIRONMENT_SET_VARIABLES: {
            const struct retro_variable *vars = (const struct retro_variable *)data;
            if (!vars) return false;
            os_unfair_lock_lock(&_optionsLock);
            [_coreOptionDefinitions removeAllObjects];
            [_coreOptionVisibility removeAllObjects];
            for (const struct retro_variable *v = vars; v->key; v++) {
                NSString *key = [NSString stringWithUTF8String:v->key];
                if (v->value) {
                    NSString *valStr = [NSString stringWithUTF8String:v->value];
                    NSRange semi = [valStr rangeOfString:@"; "];
                    NSString *desc = (semi.location != NSNotFound)
                        ? [valStr substringToIndex:semi.location]
                        : key;
                    NSString *valuesStr = (semi.location != NSNotFound)
                        ? [valStr substringFromIndex:NSMaxRange(semi)]
                        : valStr;
                    NSArray<NSString *> *valueTokens = [valuesStr componentsSeparatedByString:@"|"];
                    NSMutableArray *valuesArray = [NSMutableArray arrayWithCapacity:valueTokens.count];
                    for (NSString *token in valueTokens) {
                        NSString *trimmed = [token stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        if (trimmed.length > 0) {
                            [valuesArray addObject:@{@"value": trimmed, @"label": trimmed}];
                        }
                    }
                    NSString *defaultVal = (valuesArray.count > 0) ? valuesArray[0][@"value"] : @"";
                    if (!_coreOptions[key]) {
                        _coreOptions[key] = defaultVal;
                    }
                    [_coreOptionDefinitions addObject:@{
                        @"key": key,
                        @"desc": desc,
                        @"info": [NSNull null],
                        @"category": [NSNull null],
                        @"values": valuesArray,
                        @"default": defaultVal
                    }];
                }
            }
            os_unfair_lock_unlock(&_optionsLock);
            DLOG(@"ThinEnv SET_VARIABLES: parsed %lu option definitions", (unsigned long)_coreOptionDefinitions.count);
            return true;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE: {
            struct retro_variable *v = (struct retro_variable *)data;
            if (!v || !v->key) return false;
            NSString *key = [NSString stringWithUTF8String:v->key];
            os_unfair_lock_lock(&_optionsLock);
            NSString *val = _coreOptions[key];
            os_unfair_lock_unlock(&_optionsLock);
            v->value = val ? val.UTF8String : NULL;
            DLOG(@"ThinEnv GET_VARIABLE %s = %@", v->key, val);
            return (val != nil);
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
            os_unfair_lock_lock(&_optionsLock);
            bool dirty = _coreOptionsDirty;
            _coreOptionsDirty = NO;
            os_unfair_lock_unlock(&_optionsLock);
            if (data) *(bool *)data = dirty;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_VARIABLE: {
            const struct retro_variable *v = (const struct retro_variable *)data;
            if (!v || !v->key) return false;
            NSString *key   = [NSString stringWithUTF8String:v->key];
            NSString *value = v->value ? [NSString stringWithUTF8String:v->value] : nil;
            os_unfair_lock_lock(&_optionsLock);
            if (value) _coreOptions[key] = value;
            else [_coreOptions removeObjectForKey:key];
            _coreOptionsDirty = YES;
            os_unfair_lock_unlock(&_optionsLock);
            return true;
        }

        // ---- Core options v1 (array of retro_core_option_definition) ----
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS: {
            const struct retro_core_option_definition *defs = (const struct retro_core_option_definition *)data;
            if (!defs) return false;
            os_unfair_lock_lock(&_optionsLock);
            [_coreOptionDefinitions removeAllObjects];
            [_coreOptionCategories removeAllObjects];
            [_coreOptionVisibility removeAllObjects];
            for (const struct retro_core_option_definition *d = defs; d->key; d++) {
                [self _parseV1OptionDefinition:d];
            }
            os_unfair_lock_unlock(&_optionsLock);
            DLOG(@"ThinEnv SET_CORE_OPTIONS: parsed %lu definitions", (unsigned long)_coreOptionDefinitions.count);
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL: {
            const struct retro_core_options_intl *intl = (const struct retro_core_options_intl *)data;
            if (!intl || !intl->us) return false;
            const struct retro_core_option_definition *defs = intl->us;
            os_unfair_lock_lock(&_optionsLock);
            [_coreOptionDefinitions removeAllObjects];
            [_coreOptionCategories removeAllObjects];
            [_coreOptionVisibility removeAllObjects];
            for (const struct retro_core_option_definition *d = defs; d->key; d++) {
                [self _parseV1OptionDefinition:d];
            }
            os_unfair_lock_unlock(&_optionsLock);
            DLOG(@"ThinEnv SET_CORE_OPTIONS_INTL: parsed %lu definitions", (unsigned long)_coreOptionDefinitions.count);
            return true;
        }

        // ---- Core options v2 ----
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2: {
            const struct retro_core_options_v2 *opts = (const struct retro_core_options_v2 *)data;
            if (!opts) return false;
            os_unfair_lock_lock(&_optionsLock);
            [self _parseCoreOptionsV2:opts];
            os_unfair_lock_unlock(&_optionsLock);
            DLOG(@"ThinEnv SET_CORE_OPTIONS_V2: %lu categories, %lu definitions",
                 (unsigned long)_coreOptionCategories.count, (unsigned long)_coreOptionDefinitions.count);
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL: {
            const struct retro_core_options_v2_intl *intl = (const struct retro_core_options_v2_intl *)data;
            if (!intl || !intl->us) return false;
            os_unfair_lock_lock(&_optionsLock);
            [self _parseCoreOptionsV2:intl->us];
            os_unfair_lock_unlock(&_optionsLock);
            DLOG(@"ThinEnv SET_CORE_OPTIONS_V2_INTL: %lu categories, %lu definitions",
                 (unsigned long)_coreOptionCategories.count, (unsigned long)_coreOptionDefinitions.count);
            return true;
        }

        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY: {
            const struct retro_core_option_display *disp = (const struct retro_core_option_display *)data;
            if (!disp || !disp->key) return true;
            NSString *key = [NSString stringWithUTF8String:disp->key];
            os_unfair_lock_lock(&_optionsLock);
            _coreOptionVisibility[key] = @(disp->visible);
            os_unfair_lock_unlock(&_optionsLock);
            DLOG(@"ThinEnv SET_CORE_OPTIONS_DISPLAY: %@ visible=%d", key, disp->visible);
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
            return true;
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION: {
            *(unsigned *)data = 2; // We speak options v2
            return true;
        }

        // ---- AV info ----
        case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
            const struct retro_system_av_info *info = (const struct retro_system_av_info *)data;
            if (!info) return false;
            const double previousFPS = _rawAVInfo.timing.fps;
            _rawAVInfo = *info;
            ILOG(@"ThinEnv SET_SYSTEM_AV_INFO %ux%u (max %ux%u) @ %.2f fps, sample_rate=%.1f",
                 info->geometry.base_width, info->geometry.base_height,
                 info->geometry.max_width, info->geometry.max_height,
                 info->timing.fps, info->timing.sample_rate);
            // Re-pace the emulation loop. One loop tick is one retro_run, i.e. one
            // emulated frame, and the tick was fixed when the loop started. libretro
            // MAME reports its default 60 fps at load and the emulated screen's real
            // refresh after the first frame (57 Hz on Midway Seattle); at a stale
            // 60 Hz tick it emits ~5% more audio than the device plays, the ring
            // overflows and drops whole frames of sound several times a second (#3761).
            if (info->timing.fps > 0.0 && info->timing.fps != previousFPS) {
                _frameInterval = info->timing.fps;
                [self frameIntervalDidChange];
                ILOG(@"ThinEnv SET_SYSTEM_AV_INFO: frame rate %.3f → %.3f fps, loop tick %.3f ms",
                     previousFPS, info->timing.fps, self.emulationFrameDuration * 1000.0);
            }
            // Reallocate video buffer since geometry may have changed
            [self _allocateVideoBuffer];
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
            // If a HW FBO is live and the new dimensions differ, schedule a rebuild.
            // The rebuild runs on the emulation thread (next runFrame call) so that
            // context_reset and subsequent retro_run share the same EAGLContext.
            if (_emuFBO) {
                uint32_t newW = info->geometry.max_width  ?: info->geometry.base_width;
                uint32_t newH = info->geometry.max_height ?: info->geometry.base_height;
                if (newW != _fboWidth || newH != _fboHeight) {
                    ILOG(@"ThinEnv SET_SYSTEM_AV_INFO: HW FBO resize %ux%u → %ux%u (deferred)",
                         _fboWidth, _fboHeight, newW, newH);
                    _hwFBONeedsRebuild = YES;
                }
            }
#endif
            if ([_frontendDelegate respondsToSelector:@selector(libretroFrontend:didUpdateAVInfo:)]) {
                [_frontendDelegate libretroFrontend:self didUpdateAVInfo:self.avInfo];
            }
            if (self.avInfoDidUpdateBlock) { self.avInfoDidUpdateBlock(); }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_GEOMETRY: {
            const struct retro_game_geometry *geo = (const struct retro_game_geometry *)data;
            if (!geo) return false;
            // Reallocate video buffer if max dimensions grew
            BOOL needsRealloc = (geo->max_width  > _rawAVInfo.geometry.max_width ||
                                 geo->max_height > _rawAVInfo.geometry.max_height);
            const uint32_t prevBaseW = _rawAVInfo.geometry.base_width;
            const uint32_t prevBaseH = _rawAVInfo.geometry.base_height;
            const uint32_t prevMaxW  = _rawAVInfo.geometry.max_width;
            const uint32_t prevMaxH  = _rawAVInfo.geometry.max_height;
            _rawAVInfo.geometry = *geo;
            DLOG(@"ThinEnv SET_GEOMETRY transition base %ux%u → %ux%u | max %ux%u → %ux%u | needsRealloc=%d",
                 prevBaseW, prevBaseH, geo->base_width, geo->base_height,
                 prevMaxW, prevMaxH, geo->max_width, geo->max_height,
                 needsRealloc);
            ILOG(@"ThinEnv SET_GEOMETRY %ux%u (max %ux%u) aspect=%.3f",
                 geo->base_width, geo->base_height,
                 geo->max_width, geo->max_height, geo->aspect_ratio);
            if (needsRealloc) {
                [self _allocateVideoBuffer];
            }
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
            // If a HW FBO is live and the max dimensions grew, schedule a rebuild.
            if (_emuFBO && needsRealloc) {
                uint32_t newW = geo->max_width  ?: geo->base_width;
                uint32_t newH = geo->max_height ?: geo->base_height;
                ILOG(@"ThinEnv SET_GEOMETRY: HW FBO resize %ux%u → %ux%u (deferred)",
                     _fboWidth, _fboHeight, newW, newH);
                _hwFBONeedsRebuild = YES;
            }
#endif
            // Notify delegate so the rendering layer can resize
            if ([_frontendDelegate respondsToSelector:@selector(libretroFrontend:didUpdateAVInfo:)]) {
                [_frontendDelegate libretroFrontend:self didUpdateAVInfo:self.avInfo];
            }
            if (self.avInfoDidUpdateBlock) { self.avInfoDidUpdateBlock(); }
            return true;
        }

        // ---- Performance ----
        case RETRO_ENVIRONMENT_GET_PERF_INTERFACE: {
            struct retro_perf_callback *cb = (struct retro_perf_callback *)data;
            if (!cb) return false;
            cb->get_time_usec    = pv_perf_get_time_usec;
            cb->get_cpu_features = pv_perf_get_cpu_features;
            cb->get_perf_counter = pv_perf_get_counter;
            cb->perf_register    = pv_perf_register;
            cb->perf_start       = pv_perf_start;
            cb->perf_stop        = pv_perf_stop;
            cb->perf_log         = pv_perf_log;
            DLOG(@"ThinEnv GET_PERF_INTERFACE — wired up");
            return true;
        }
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
            return true;

        // ---- Capabilities / info queries ----
        case RETRO_ENVIRONMENT_GET_OVERSCAN:
            if (data) *(bool *)data = false;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
            if (data) *(bool *)data = true;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES:
            if (data) *(uint64_t *)data = (1ULL << RETRO_DEVICE_JOYPAD)
                                        | (1ULL << RETRO_DEVICE_ANALOG)
                                        | (1ULL << RETRO_DEVICE_MOUSE)
                                        | (1ULL << RETRO_DEVICE_POINTER)
                                        | (1ULL << RETRO_DEVICE_LIGHTGUN)
                                        | (1ULL << RETRO_DEVICE_KEYBOARD);
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
            if (data) *(unsigned *)data = THIN_MAX_PLAYERS;
            return true;
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
            if (data) _coreSupportsNoGame = *(const bool *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
            if (data) _coreSupportsAchievements = *(const bool *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS: {
            const struct retro_input_descriptor *desc = (const struct retro_input_descriptor *)data;
            if (!desc) return true;
            NSMutableArray *descriptors = [NSMutableArray array];
            for (; desc->description; desc++) {
                [descriptors addObject:@{
                    @"port": @(desc->port),
                    @"device": @(desc->device),
                    @"index": @(desc->index),
                    @"id": @(desc->id),
                    @"desc": [NSString stringWithUTF8String:desc->description]
                }];
            }
            _inputDescriptors = [descriptors copy];
            ILOG(@"ThinEnv SET_INPUT_DESCRIPTORS: %lu descriptors", (unsigned long)descriptors.count);
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO: {
            const struct retro_controller_info *info = (const struct retro_controller_info *)data;
            if (!info) return true;

            NSMutableArray *portsArray = [NSMutableArray array];
            for (unsigned p = 0; info[p].types && p < THIN_MAX_PLAYERS; p++) {
                NSMutableArray *portTypes = [NSMutableArray array];
                for (unsigned t = 0; t < info[p].num_types; t++) {
                    NSString *desc = info[p].types[t].desc
                        ? [NSString stringWithUTF8String:info[p].types[t].desc]
                        : [NSString stringWithFormat:@"Device %u", info[p].types[t].id];
                    [portTypes addObject:@{
                        @"id": @(info[p].types[t].id),
                        @"desc": desc
                    }];
                }
                [portsArray addObject:portTypes];
            }
            _controllerPortInfo = [portsArray copy];
            ILOG(@"ThinEnv SET_CONTROLLER_INFO: %lu ports (clamped to THIN_MAX_PLAYERS=%u)", (unsigned long)portsArray.count, THIN_MAX_PLAYERS);
            return true;
        }
        case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO: {
            const struct retro_subsystem_info *info = (const struct retro_subsystem_info *)data;
            if (!info) return true;
            NSMutableArray *subsystems = [NSMutableArray array];
            for (unsigned i = 0; info[i].ident; i++) {
                NSMutableArray *roms = [NSMutableArray array];
                for (unsigned r = 0; r < info[i].num_roms; r++) {
                    const struct retro_subsystem_rom_info *rom = &info[i].roms[r];
                    [roms addObject:@{
                        @"desc": rom->desc ? [NSString stringWithUTF8String:rom->desc] : @"",
                        @"valid_extensions": rom->valid_extensions ? [NSString stringWithUTF8String:rom->valid_extensions] : @"",
                        @"need_fullpath": @(rom->need_fullpath),
                        @"block_extract": @(rom->block_extract),
                        @"required": @(rom->required)
                    }];
                }
                NSString *desc = info[i].desc ? [NSString stringWithUTF8String:info[i].desc] : @"";
                NSString *ident = info[i].ident ? [NSString stringWithUTF8String:info[i].ident] : @"";
                [subsystems addObject:@{
                    @"desc": desc,
                    @"ident": ident,
                    @"id": @(info[i].id),
                    @"roms": [roms copy]
                }];
            }
            _subsystemInfo = [subsystems copy];
            ILOG(@"ThinEnv SET_SUBSYSTEM_INFO: %lu subsystems", (unsigned long)subsystems.count);
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE: {
            const struct retro_system_content_info_override *overrides =
                (const struct retro_system_content_info_override *)data;
            if (!overrides) return true;
            NSMutableArray *entries = [NSMutableArray array];
            for (unsigned i = 0; overrides[i].extensions; i++) {
                [entries addObject:@{
                    @"extensions": [NSString stringWithUTF8String:overrides[i].extensions],
                    @"need_fullpath": @(overrides[i].need_fullpath),
                    @"persistent_data": @(overrides[i].persistent_data)
                }];
            }
            _contentInfoOverrides = [entries copy];
            ILOG(@"ThinEnv SET_CONTENT_INFO_OVERRIDE: %lu entries", (unsigned long)entries.count);
            return true;
        }

        // ---- Username / Language ----
        case RETRO_ENVIRONMENT_GET_USERNAME: {
            // Resolve username with fallback chain:
            // 1. PVSettings playerUsername (user-configured)
            // 2. OS username
            // 3. "Provenance" fallback
            if (!_usernameString) {
                NSString *configured = PVSettingsWrapper.playerUsername;
                if (configured.length > 0) {
                    _usernameString = configured;
                } else {
                    _usernameString = NSUserName() ?: @"Provenance";
                }
            }
            if (data) *(const char **)data = _usernameString.UTF8String;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LANGUAGE: {
            // Resolve from PVSettings coreLanguage override, falling back to
            // device locale via CoreLocaleMapper when set to systemLocale (-1).
            if (data) {
                int langRaw = (int)PVSettingsWrapper.coreLanguageRawValue;
                if (langRaw < 0) {
                    *(unsigned *)data = (unsigned)CoreLocaleMapper.currentRetroArchLanguageID;
                } else {
                    *(unsigned *)data = (unsigned)langRaw;
                }
            }
            return true;
        }

        // ---- Messages ----
        case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION:
            if (data) *(unsigned *)data = 1;
            return true;
        case RETRO_ENVIRONMENT_SET_MESSAGE: {
            const struct retro_message *msg = (const struct retro_message *)data;
            if (!msg || !msg->msg) return false;
            NSString *msgStr = [NSString stringWithUTF8String:msg->msg];
            ILOG(@"ThinEnv [core message] %@", msgStr);
            if ([_frontendDelegate respondsToSelector:@selector(libretroFrontend:didSetMessage:frames:)]) {
                [_frontendDelegate libretroFrontend:self didSetMessage:msgStr frames:msg->frames];
            }
            // Forward to OSD toast system — assume ~60fps, convert frames to seconds
            NSTimeInterval duration = (msg->frames > 0) ? (NSTimeInterval)msg->frames / 60.0 : 3.0;
            [PVOSDNotification postMessage:msgStr type:PVOSDTypeInfo duration:duration];
            return true;
        }
        case RETRO_ENVIRONMENT_SET_MESSAGE_EXT: {
            const struct retro_message_ext *msg = (const struct retro_message_ext *)data;
            if (!msg || !msg->msg) return false;
            NSString *msgStr = [NSString stringWithUTF8String:msg->msg];

            // Log regardless of target
            switch (msg->level) {
                case RETRO_LOG_DEBUG: DLOG(@"[Core] %@", msgStr); break;
                case RETRO_LOG_INFO:  ILOG(@"[Core] %@", msgStr); break;
                case RETRO_LOG_WARN:  WLOG(@"[Core] %@", msgStr); break;
                case RETRO_LOG_ERROR: ELOG(@"[Core] %@", msgStr); break;
                default: ILOG(@"[Core] %@", msgStr); break;
            }

            // Forward to OSD only for user-facing notification types.
            // STATUS (2) and PROGRESS (3) are in-place status overlays sent every frame
            // (e.g. melonDS "Layout 1/2") — they must NOT become individual toasts.
            // NOTIFICATION (0) and NOTIFICATION_ALT (1) are genuine one-shot messages.
            BOOL isStatusOverlay = (msg->type == RETRO_MESSAGE_TYPE_STATUS ||
                                    msg->type == RETRO_MESSAGE_TYPE_PROGRESS);
            if (msg->target != RETRO_MESSAGE_TARGET_LOG && !isStatusOverlay) {
                // Map retro_log_level to PVOSDType
                PVOSDType osdType;
                switch (msg->level) {
                    case RETRO_LOG_ERROR: osdType = PVOSDTypeError;   break;
                    case RETRO_LOG_WARN:  osdType = PVOSDTypeWarning; break;
                    default:              osdType = PVOSDTypeInfo;    break;
                }
                // duration is in ms, convert to seconds
                NSTimeInterval duration = (msg->duration > 0) ? (NSTimeInterval)msg->duration / 1000.0 : 3.0;
                [PVOSDNotification postMessage:msgStr type:osdType duration:duration];
            }
            return true;
        }

        // ---- Frame time callback ----
        case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK: {
            const struct retro_frame_time_callback *cb = (const struct retro_frame_time_callback *)data;
            if (!cb) return false;
            _frameTimeCallback = *cb;
            _hasFrameTimeCallback = YES;
            _lastFrameTimeUs = 0;
            ILOG(@"ThinEnv SET_FRAME_TIME_CALLBACK registered");
            return true;
        }

        // ---- Audio callback ----
        case RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK: {
            // Not implemented: the thin frontend does not run a dedicated audio thread
            // that would call cb->callback on demand. Returning false tells the core to
            // use the normal retro_audio_sample / retro_audio_sample_batch push model
            // instead. Returning true here without actually invoking the callback would
            // cause silence or timing errors for cores that rely on the pull model.
            DLOG(@"ThinEnv SET_AUDIO_CALLBACK — not supported (returning false; core will use push model)");
            return false;
        }
        case RETRO_ENVIRONMENT_SET_MINIMUM_AUDIO_LATENCY:
            return true;
        case RETRO_ENVIRONMENT_SET_AUDIO_BUFFER_STATUS_CALLBACK:
            return true;

        // ---- Keyboard ----
        case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK: {
            const struct retro_keyboard_callback *kb = (const struct retro_keyboard_callback *)data;
            if (!kb) return false;
            _keyboardEventCb = kb->callback;
            return true;
        }

        // ---- Proc address ----
        case RETRO_ENVIRONMENT_SET_PROC_ADDRESS_CALLBACK:
            return true;

        // ---- Rumble ----
        case RETRO_ENVIRONMENT_GET_RUMBLE_INTERFACE: {
            struct retro_rumble_interface *rumble = (struct retro_rumble_interface *)data;
            if (!rumble) return false;
            rumble->set_rumble_state = pv_retro_rumble_callback;
            DLOG(@"ThinEnv GET_RUMBLE_INTERFACE: provided rumble callback");
            return true;
        }

        // ---- Sensor interface (CoreMotion) ----
        case RETRO_ENVIRONMENT_GET_SENSOR_INTERFACE: {
            struct retro_sensor_interface *sensor = (struct retro_sensor_interface *)data;
            if (!sensor) return false;
            sensor->set_sensor_state = thin_sensor_set_state;
            sensor->get_sensor_input = thin_sensor_get_input;
            ILOG(@"ThinEnv GET_SENSOR_INTERFACE: provided sensor callbacks");
            return true;
        }

        // ---- Camera interface (AVFoundation-backed) ----
        case RETRO_ENVIRONMENT_GET_CAMERA_INTERFACE: {
            struct retro_camera_callback *cam = (struct retro_camera_callback *)data;
            if (!cam) return false;
            // Store the core's callbacks (frame_raw_framebuffer, frame_opengl_texture, etc.)
            _cameraCallback = *cam;
            _hasCameraCallback = YES;
            // Provide our start/stop implementations
            cam->start = thin_camera_start;
            cam->stop  = thin_camera_stop;
            // Announce raw framebuffer capability (no GL texture support yet)
            cam->caps = (1 << RETRO_CAMERA_BUFFER_RAW_FRAMEBUFFER);
            ILOG(@"ThinEnv GET_CAMERA_INTERFACE: provided AVFoundation-backed camera (%ux%u)", cam->width, cam->height);
            return true;
        }

        // ---- Microphone interface (AudioUnit-backed) ----
        case RETRO_ENVIRONMENT_GET_MICROPHONE_INTERFACE: {
            struct retro_microphone_interface *mic = (struct retro_microphone_interface *)data;
            if (!mic) return false;
            // Store the core's requested interface version
            _microphoneInterface = *mic;
            _hasMicrophoneInterface = YES;
            // Provide our implementation
            mic->interface_version = RETRO_MICROPHONE_INTERFACE_VERSION;
            mic->open_mic = thin_open_mic;
            mic->close_mic = thin_close_mic;
            mic->get_params = thin_get_mic_params;
            mic->set_mic_state = thin_set_mic_state;
            mic->get_mic_state = thin_get_mic_state;
            mic->read_mic = thin_read_mic;
            ILOG(@"ThinEnv GET_MICROPHONE_INTERFACE: provided AudioUnit-backed implementation");
            return true;
        }

        // ---- Location interface (CoreLocation) ----
        case RETRO_ENVIRONMENT_GET_LOCATION_INTERFACE: {
            struct retro_location_callback *loc = (struct retro_location_callback *)data;
            if (!loc) return false;
            loc->start        = thin_location_start;
            loc->stop         = thin_location_stop;
            loc->get_position = thin_location_get_position;
            loc->set_interval = thin_location_set_interval;
            // initialized/deinitialized are set by the core, not by us
            ILOG(@"ThinEnv GET_LOCATION_INTERFACE: provided location callbacks");
            return true;
        }

        // ---- LED interface (GameController light bar) ----
        case RETRO_ENVIRONMENT_GET_LED_INTERFACE: {
            struct retro_led_interface *led = (struct retro_led_interface *)data;
            if (!led) return false;
            led->set_led_state = thin_led_set_state;
            ILOG(@"ThinEnv GET_LED_INTERFACE: provided LED callback");
            return true;
        }

        // ---- VFS interface (v3) ----
        case RETRO_ENVIRONMENT_GET_VFS_INTERFACE: {
            struct retro_vfs_interface_info *vfsInfo = (struct retro_vfs_interface_info *)data;
            if (!vfsInfo) return false;
            if (vfsInfo->required_interface_version > PV_THIN_VFS_INTERFACE_VERSION) {
                WLOG(@"ThinEnv GET_VFS_INTERFACE: core requires v%u, we support v%d",
                     vfsInfo->required_interface_version, PV_THIN_VFS_INTERFACE_VERSION);
                return false;
            }
            vfsInfo->required_interface_version = PV_THIN_VFS_INTERFACE_VERSION;
            vfsInfo->iface = &s_thinVFSInterface;
            ILOG(@"ThinEnv GET_VFS_INTERFACE: provided v%d", PV_THIN_VFS_INTERFACE_VERSION);
            return true;
        }

        // ---- Software framebuffer ----
        // Returning false forces cores to use their own buffer and pass it via
        // video_refresh, where we memcpy into _videoBufferData. Sharing our
        // buffer here is unsafe: some cores (Mednafen) cache the pointer in an
        // internal surface and free() it in retro_deinit, causing a double-free
        // crash since the pointer was allocated by the frontend, not the core.
        case RETRO_ENVIRONMENT_GET_CURRENT_SOFTWARE_FRAMEBUFFER: {
            return false;
        }

        // ---- MIDI interface (CoreMIDI) ----
        case RETRO_ENVIRONMENT_GET_MIDI_INTERFACE: {
            struct retro_midi_interface **midiPtr = (struct retro_midi_interface **)data;
            if (!midiPtr) return false;
            struct retro_midi_interface *iface = pv_libretro_midi_interface();
            if (!iface) {
                DLOG(@"ThinEnv GET_MIDI_INTERFACE — CoreMIDI interface unavailable");
                return false;
            }
            // Always hand the interface out, even while the user has MIDI switched off:
            // the on/off state is reported live through input_enabled / output_enabled,
            // so a core that asked while it was off still works once it is switched on.
            _midiInterfaceRequested = YES;
            *midiPtr = iface;
            ILOG(@"ThinEnv GET_MIDI_INTERFACE: provided CoreMIDI-backed interface");
            return true;
        }

        // ---- Disk control ----
        case RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE: {
            const struct retro_disk_control_callback *dc = (const struct retro_disk_control_callback *)data;
            if (dc) { _diskControl = *dc; _hasDiskControl = YES; }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_DISK_CONTROL_INTERFACE_VERSION:
            if (data) *(unsigned *)data = 1;
            return true;
        case RETRO_ENVIRONMENT_SET_DISK_CONTROL_EXT_INTERFACE: {
            const struct retro_disk_control_ext_callback *dc = (const struct retro_disk_control_ext_callback *)data;
            if (dc) { _diskControlExt = *dc; _hasDiskControlExt = YES; }
            return true;
        }

        // ---- Serialization quirks ----
        case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS: {
            uint64_t *quirks = (uint64_t *)data;
            if (quirks) { _serializationQuirks = *quirks; }
            return true;
        }

        // ---- Memory maps ----
        case RETRO_ENVIRONMENT_SET_MEMORY_MAPS: {
            const struct retro_memory_map *map = (const struct retro_memory_map *)data;
            if (!map || !map->descriptors || map->num_descriptors == 0) return true;
            if (_memoryMapDescriptors) {
                free(_memoryMapDescriptors);
            }
            _memoryMapCount = map->num_descriptors;
            size_t sz = _memoryMapCount * sizeof(struct retro_memory_descriptor);
            _memoryMapDescriptors = (struct retro_memory_descriptor *)malloc(sz);
            memcpy(_memoryMapDescriptors, map->descriptors, sz);
            ILOG(@"ThinEnv SET_MEMORY_MAPS: %u descriptors", _memoryMapCount);
            return true;
        }

        // ---- Fast-forward / throttle ----
        case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
            if (data) *(bool *)data = (_speedMultiplier > 1.5);
            return true;
        case RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE: {
            if (!data) return true;
            const struct retro_fastforwarding_override *ff =
                (const struct retro_fastforwarding_override *)data;
            if (ff->fastforward) {
                double ratio = (ff->ratio > 1.0f) ? (double)ff->ratio : 0.0;
                self.speedMultiplier = (ratio > 0.0) ? ratio : 5.0;
                DLOG(@"ThinEnv SET_FASTFORWARDING_OVERRIDE: fast-forward ON (ratio=%.1f)", self.speedMultiplier);
            } else {
                self.speedMultiplier = 1.0;
                DLOG(@"ThinEnv SET_FASTFORWARDING_OVERRIDE: fast-forward OFF");
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE:
            if (data) *(float *)data = (float)_rawAVInfo.timing.fps;
            return true;
        case RETRO_ENVIRONMENT_GET_THROTTLE_STATE: {
            struct retro_throttle_state *throttle = (struct retro_throttle_state *)data;
            if (!throttle) return false;
            float fps = (_rawAVInfo.timing.fps > 0.0) ? (float)_rawAVInfo.timing.fps : 60.0f;
            if (_speedMultiplier > 1.5) {
                throttle->mode = RETRO_THROTTLE_FAST_FORWARD;
                throttle->rate = fps * (float)_speedMultiplier;
            } else if (_speedMultiplier < 0.5) {
                throttle->mode = RETRO_THROTTLE_SLOW_MOTION;
                throttle->rate = fps * (float)_speedMultiplier;
            } else {
                throttle->mode = RETRO_THROTTLE_UNBLOCKED;
                throttle->rate = fps;
            }
            return true;
        }

        // ---- Audio / video enable bitmask ----
        case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE: {
            if (data) *(int *)data = 0x3; // bit0=video, bit1=audio
            return true;
        }

        // ---- Game info ext ----
        case RETRO_ENVIRONMENT_GET_GAME_INFO_EXT:
            return false; // Opt out — cores will use basic retro_game_info

        // ---- Shutdown ----
        case RETRO_ENVIRONMENT_SHUTDOWN: {
            ILOG(@"ThinEnv SHUTDOWN requested by core");
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([self.frontendDelegate respondsToSelector:@selector(libretroFrontendDidShutdown:)]) {
                    [self.frontendDelegate libretroFrontendDidShutdown:self];
                }
            });
            return true;
        }

        // ---- Hardware rendering ----
        case RETRO_ENVIRONMENT_SET_HW_RENDER: {
            struct retro_hw_render_callback *hwCb = (struct retro_hw_render_callback *)data;
            if (!hwCb) return false;
            return [self setupHardwareRenderCallback:hwCb];
        }
        case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE: {
            // Vulkan cores call this after context_reset to get the Vulkan interface.
#if HAVE_VULKAN
            if (_hwRenderCallback.context_type == RETRO_HW_CONTEXT_VULKAN && data) {
                const struct retro_hw_render_interface **iface =
                    (const struct retro_hw_render_interface **)data;
                [self refreshVulkanRenderInterface];
                if (_vulkanRenderInterface.interface_version != RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION) {
                    ELOG(@"ThinEnv GET_HW_RENDER_INTERFACE — Vulkan interface not ready");
                    *iface = NULL;
                    return false;
                }
                *iface = (const struct retro_hw_render_interface *)&_vulkanRenderInterface;
                ILOG(@"ThinEnv GET_HW_RENDER_INTERFACE — returning Vulkan interface");
                return true;
            }
#endif
            DLOG(@"ThinEnv GET_HW_RENDER_INTERFACE — not available for context type %d",
                 (int)_hwRenderCallback.context_type);
            return false;
        }
        case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE: {
            const struct retro_hw_render_context_negotiation_interface *iface =
                (const struct retro_hw_render_context_negotiation_interface *)data;
#if HAVE_VULKAN
            if (iface && iface->interface_type == RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN) {
                _vulkanNegotiationInterface =
                    (const struct retro_hw_render_context_negotiation_interface_vulkan *)iface;
                ILOG(@"ThinEnv SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE Vulkan version=%u "
                     @"get_application_info=%p create_device=%p destroy_device=%p",
                     _vulkanNegotiationInterface->interface_version,
                     (void *)_vulkanNegotiationInterface->get_application_info,
                     (void *)_vulkanNegotiationInterface->create_device,
                     (void *)_vulkanNegotiationInterface->destroy_device);

                /// Finalize the deferred Vulkan context now that the negotiation
                /// interface has arrived. This ensures the core's create_device
                /// callback runs before context_reset, initializing the core's
                /// internal Vulkan dispatch table.
                if (_vulkanContextDeferred) {
                    [self finalizeVulkanContextDeferred];
                }

                return true;
            }
#endif
            if (iface) {
                ILOG(@"ThinEnv SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE type=%u version=%u (accepted, not driven)",
                     (unsigned)iface->interface_type, iface->interface_version);
            } else {
#if HAVE_VULKAN
                _vulkanNegotiationInterface = NULL;
#endif
                DLOG(@"ThinEnv SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE (null — core clearing interface)");
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT: {
            struct retro_hw_render_context_negotiation_interface *iface =
                (struct retro_hw_render_context_negotiation_interface *)data;
            if (iface) {
#if HAVE_VULKAN
                if (iface->interface_type == RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN) {
                    // We support v1: get_application_info, create_device, destroy_device.
                    iface->interface_version = 1;
                    ILOG(@"ThinEnv GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT Vulkan — reporting version 1");
                    return true;
                }
#endif
                iface->interface_version = 0;
                ILOG(@"ThinEnv GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT type=%u — reporting version 0",
                     (unsigned)iface->interface_type);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_HW_SHARED_CONTEXT:
            DLOG(@"ThinEnv SET_HW_SHARED_CONTEXT");
#if HAVE_VULKAN
            _hwSharedContext = YES;
            return true;
#else
            return false;
#endif

        // ---- Preferred HW render ----
        case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER: {
            // Prefer GLES3 in the thin wrapper generally. The thin wrapper runs on the
            // UI thread via CADisplayLink — Vulkan command buffer submission races with
            // Metal presentation on the same thread, causing crashes in cores like
            // Beetle PSX HW. OpenGL ES works correctly (proven by Mupen64/ParaLLEl).
#if TARGET_OS_MACCATALYST && HAVE_VULKAN
            // The Catalyst frontend has no EAGL context. Use the embedded Mac MoltenVK.
            unsigned pref = RETRO_HW_CONTEXT_VULKAN;
#else
            unsigned pref = RETRO_HW_CONTEXT_OPENGLES3;
#if HAVE_VULKAN
            // EXCEPTION — PSP/PPSSPP: on GLES, PPSSPP hardcodes useEmuThread=true and
            // renders on its OWN thread with no current EAGLContext → boot hang; and it
            // honors this preferred value: with OPENGLES3 it tries ONLY GL and (since
            // preferred != DUMMY/VULKAN) never tries Vulkan → falls to the Software
            // backend (black screen / crash for 3D titles). Prefer VULKAN for PSP — the
            // path that works via MoltenVK — so PPSSPP selects
            // LibretroVulkanContext (useEmuThread=false) and skips GL entirely.
            static NSString * const PVPSPSystemIdentifier = @"com.provenance.psp";
            if ([self.systemIdentifier isEqualToString:PVPSPSystemIdentifier]) {
                pref = RETRO_HW_CONTEXT_VULKAN;
            }
#endif
#endif
            if (data) *(unsigned *)data = pref;
            return true;
        }

        // ---- Savestate context (env 72 | EXPERIMENTAL) ----
        case RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT: {
            // Tell the core we're doing normal (non-runahead, non-rollback) saves.
            enum retro_savestate_context *ctx = (enum retro_savestate_context *)data;
            if (ctx) *ctx = RETRO_SAVESTATE_CONTEXT_NORMAL;
            return true;
        }

        // ---- JIT capability (env 74) ----
        case RETRO_ENVIRONMENT_GET_JIT_CAPABLE: {
            // Query the JIT manager for the real runtime acquisition state.
            // Falls back to false if JIT has not been acquired (e.g. no debugger,
            // no TrollStore, no iOS-26+ entitlement).
            bool capable = pvjit_acquired();
            if (data) *(bool *)data = capable;
            DLOG(@"ThinEnv GET_JIT_CAPABLE: %@", capable ? @"true" : @"false");
            return true;
        }

        // ---- Device power state (env 77 | EXPERIMENTAL) ----
        case RETRO_ENVIRONMENT_GET_DEVICE_POWER: {
            // Return true even for NULL data — cores use a NULL probe to check support.
            struct retro_device_power *pwr = (struct retro_device_power *)data;
            if (!pwr) return true;
            // Exclude tvOS explicitly: TARGET_OS_IOS is 0 on tvOS in modern SDKs,
            // but the extra guard makes platform intent unambiguous.
#if (TARGET_OS_IOS && !TARGET_OS_TV) || TARGET_OS_MACCATALYST
            UIDevice *dev = UIDevice.currentDevice;
            // batteryMonitoringEnabled is enabled once at init; no need to re-enable here.
            float level = dev.batteryLevel; // 0..1, or -1 if unknown
            UIDeviceBatteryState state = dev.batteryState;
            pwr->percent = (level >= 0.0f) ? (int8_t)(level * 100.0f) : -1;
            pwr->seconds = RETRO_POWERSTATE_NO_ESTIMATE;
            switch (state) {
                case UIDeviceBatteryStateCharging:
                    pwr->state = RETRO_POWERSTATE_CHARGING; break;
                case UIDeviceBatteryStateFull:
                    pwr->state = RETRO_POWERSTATE_CHARGED; break;
                case UIDeviceBatteryStateUnplugged:
                    pwr->state = RETRO_POWERSTATE_DISCHARGING; break;
                default:
                    pwr->state = RETRO_POWERSTATE_UNKNOWN; break;
            }
#else
            // tvOS has no battery API — report plugged-in with unknown percentage.
            pwr->state   = RETRO_POWERSTATE_PLUGGED_IN;
            pwr->percent = RETRO_POWERSTATE_NO_ESTIMATE;
            pwr->seconds = RETRO_POWERSTATE_NO_ESTIMATE;
#endif
            return true;
        }

        // ---- Netpacket interface (env 78) ----
        case RETRO_ENVIRONMENT_SET_NETPACKET_INTERFACE: {
            const struct retro_netpacket_callback *cb =
                (const struct retro_netpacket_callback *)data;
            if (cb && cb->start && cb->receive) {
                if (_netpacketCallback) {
                    free(_netpacketCallback);
                }
                _netpacketCallback = (struct retro_netpacket_callback *)malloc(sizeof(*_netpacketCallback));
                memcpy(_netpacketCallback, cb, sizeof(*_netpacketCallback));
                ILOG(@"ThinEnv SET_NETPACKET_INTERFACE: registered (protocol_version=%s)",
                     cb->protocol_version ?: "(none)");
                return true;
            }
            WLOG(@"ThinEnv SET_NETPACKET_INTERFACE: rejected (missing start/receive)");
            return false;
        }

        default:
            DLOG(@"ThinEnv UNSUPPORTED cmd=%u", cmd);
            return false;
    }
}

// ---------------------------------------------------------------------------
// MARK: - Hardware rendering setup (GLES3 / IOSurface)
// ---------------------------------------------------------------------------

- (BOOL)setupHardwareRenderCallback:(struct retro_hw_render_callback *)hwCb {
#if HAVE_VULKAN
    if (hwCb->context_type == RETRO_HW_CONTEXT_VULKAN) {
        ILOG(@"ThinFrontend: core requesting Vulkan HW context (context_reset=%p)",
             (void *)hwCb->context_reset);

        _hwRenderCallback = *hwCb;
        _hwRenderRequested = YES;

        _hwRenderCallback.get_current_framebuffer = NULL;
        _hwRenderCallback.get_proc_address = thin_hw_get_proc_address;
        *hwCb = _hwRenderCallback;

        /// Vulkan context creation is deferred until after retro_load_game returns.
        /// The core may call SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE after
        /// SET_HW_RENDER — we need that negotiation interface (which contains
        /// create_device) before creating the device, because cores like Flycast
        /// use it to initialize their internal Vulkan dispatch table.
        _vulkanContextDeferred = YES;
        ILOG(@"ThinFrontend: Vulkan context creation deferred (waiting for negotiation interface)");

        return YES;
    }

    // PPSSPP's CreateGraphicsContext probes the GL backend FIRST and only selects
    // its Vulkan backend if the frontend REJECTS the GL hw-render context. On GLES
    // the core hardcodes useEmuThread=true (upstream libretro.cpp:
    // `useEmuThread = ctx->GetGPUCore() == GPUCORE_GLES`) and spawns its own internal
    // render thread that never holds a current EAGLContext, so it can't see our FBO
    // (EAGL current-context is per-thread) → boot hang. Reject GL for PSP so the core
    // falls through to Vulkan, which the thin wrapper fully supports
    // (GPUCORE_VULKAN → useEmuThread=false, no orphan thread). Scoped to PSP ONLY:
    // other GL HW cores (Mupen64, ParaLLEl-N64, Beetle PSX HW) rely on the GLES path
    // below. Gated on HAVE_VULKAN so that without a Vulkan fallback we keep GL rather
    // than leaving PSP with no renderer. Rejected at the TOP, before any GL/EAGL
    // state is created, so the core's subsequent SET_HW_RENDER(VULKAN) runs clean.
    {
        static NSString * const PVPSPSystemIdentifier = @"com.provenance.psp";
        BOOL isGLContext = hwCb->context_type == RETRO_HW_CONTEXT_OPENGLES2
                        || hwCb->context_type == RETRO_HW_CONTEXT_OPENGLES3
                        || hwCb->context_type == RETRO_HW_CONTEXT_OPENGLES_VERSION
                        || hwCb->context_type == RETRO_HW_CONTEXT_OPENGL
                        || hwCb->context_type == RETRO_HW_CONTEXT_OPENGL_CORE;
        if (isGLContext && [self.systemIdentifier isEqualToString:PVPSPSystemIdentifier]) {
            ILOG(@"ThinFrontend: rejecting GL HW context (type %d) for PSP so PPSSPP selects its Vulkan backend (avoids GLES useEmuThread boot hang)", (int)hwCb->context_type);
            return NO;
        }
    }
#endif

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    // iOS only has GLES — map desktop GL requests to GLES3.
    // Many libretro cores (Beetle PSX HW, ParaLLEl-N64, etc.) request
    // RETRO_HW_CONTEXT_OPENGL_CORE because they're desktop-first.
    // Full RetroArch handles this transparently; we do the same.
    EAGLRenderingAPI api;
    switch (hwCb->context_type) {
        case RETRO_HW_CONTEXT_OPENGLES2:
            api = kEAGLRenderingAPIOpenGLES2;
            break;
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
            api = kEAGLRenderingAPIOpenGLES3;
            break;
        case RETRO_HW_CONTEXT_OPENGL:
        case RETRO_HW_CONTEXT_OPENGL_CORE:
            ILOG(@"ThinFrontend: core requested desktop GL (type %d) — mapping to GLES3", (int)hwCb->context_type);
            api = kEAGLRenderingAPIOpenGLES3;
            break;
        default:
            WLOG(@"ThinFrontend: unsupported HW context type %d", (int)hwCb->context_type);
            return false;
    }

    _hwRenderCallback = *hwCb;
    _hwRenderRequested = YES;

    // Install our framebuffer getter + proc address resolver
    _hwRenderCallback.get_current_framebuffer = thin_hw_get_current_framebuffer;
    _hwRenderCallback.get_proc_address         = thin_hw_get_proc_address;
    *hwCb = _hwRenderCallback;

    _glShareContext = [[EAGLContext alloc] initWithAPI:api];
    if (!_glShareContext) {
        ELOG(@"ThinFrontend: failed to create EAGLContext");
        return false;
    }
    _glContext = [[EAGLContext alloc] initWithAPI:api sharegroup:_glShareContext.sharegroup];
    if (!_glContext) {
        ELOG(@"ThinFrontend: failed to create shared EAGLContext");
        _glShareContext = nil;
        return false;
    }

    // Make the GL context current immediately so cores that issue GL calls
    // during retro_load_game (e.g. PPSSPP) don't hang waiting for a context.
    // The per-frame re-current logic in runFrame (line ~3132) handles
    // displacement, so this is safe even if another thread touches EAGL.
    [EAGLContext setCurrentContext:_glContext];

    ILOG(@"ThinFrontend: HW render context created (GLES%u) — context_reset will fire after FBO setup",
         api == kEAGLRenderingAPIOpenGLES2 ? 2 : 3);

    // FBO setup and context_reset are deferred. The host must call
    // -setupHardwareContextFBOWidth:height: from the EMULATION THREAD
    // with _glContext current (i.e. after [EAGLContext setCurrentContext:_glContext]).
    // context_reset fires at the end of that call, matching libretro's requirement
    // that context_reset and subsequent retro_run() calls share the same GL context.
    return YES;
#else
#if TARGET_OS_MACCATALYST
    // Only Play! has been checked for same-thread desktop GL rendering.
    if ([self.coreIdentifier isEqualToString:@"play.libretro.framework"] &&
        hwCb->context_type == RETRO_HW_CONTEXT_OPENGL_CORE && hwCb->context_reset && _playGL.open()) {
        hwCb->get_current_framebuffer = []() -> uintptr_t {
            PVThinLibretroFrontend *frontend = _thinCurrentTLS ?: s_thinHWActive;
            return frontend ? frontend->_playGL.framebuffer() : 0;
        };
        hwCb->get_proc_address = thin_hw_get_proc_address;
        _hwRenderCallback = *hwCb;
        _retroPixelFormat = RETRO_PIXEL_FORMAT_XRGB8888;
        // The Metal presenter consumes the CPU buffer, not the GLES IOSurface.
        return YES;
    }
#endif
    WLOG(@"ThinFrontend: unsupported desktop HW context for %@", self.coreIdentifier);
    return false;
#endif
}

- (void)setupHardwareContextFBOWidth:(uint32_t)w height:(uint32_t)h {
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    if (!_glContext || !_hwRenderRequested) return;

    // Capture the emulation thread's identity. This method runs on the emu thread
    // (called from runFrame), with _glContext current. The HW callbacks compare
    // pthread_self() against this handle to decide whether they're being invoked
    // from the emu thread (existing single-context path) or from the core's own
    // render thread (needs a per-thread context + FBO). Captured here rather than
    // at start so it reflects the thread that actually owns the GL context.
    _emuThreadHandle = pthread_self();
    _emuThreadHandleValid = YES;

    // --- Step 1: obtain (or create) the shared IOSurface ---
    //
    // Preferred path: ask the render delegate (PVMetalViewController) to create
    // the IOSurface-backed Metal texture via startRenderingOnAlternateThread.
    // That gives us a zero-copy path: the core renders into the IOSurface via GL,
    // and the Metal presenter reads the same IOSurface without any CPU blit.
    //
    // If the render delegate doesn't support this protocol we fall back to
    // creating a private IOSurface (display won't work until the delegate is
    // upgraded, but at least context_reset fires and the core runs).
    IOSurfaceRef delegateSurface = NULL;

    id renderDelegate = self.renderDelegate;
    if (!_renderDelegateStarted
        && [renderDelegate respondsToSelector:@selector(startRenderingOnAlternateThread)]) {
        // startRenderingOnAlternateThread may set a different GL context current.
        // Save/restore so we keep _glContext active on the emulation thread.
        EAGLContext *savedContext = [EAGLContext currentContext];
        [renderDelegate startRenderingOnAlternateThread];
        [EAGLContext setCurrentContext:savedContext];
        ILOG(@"ThinFrontend: called startRenderingOnAlternateThread on render delegate");
    }

    if ([renderDelegate conformsToProtocol:@protocol(PVRenderDelegateIOSurface)]) {
        id<PVRenderDelegateIOSurface> ioDelegate = (id<PVRenderDelegateIOSurface>)renderDelegate;
        if ([(NSObject *)ioDelegate respondsToSelector:@selector(renderIOSurface)]) {
            delegateSurface = [ioDelegate renderIOSurface];
        }
    }

    // Only mark the delegate as started once we have confirmed it produced a
    // usable IOSurface. This allows a retry on the next context_reset if the
    // delegate's GL context was not ready yet (renderIOSurface == NULL).
    if (!_renderDelegateStarted && delegateSurface) {
        _renderDelegateStarted = YES;
    }

    // --- Step 2: set up the emu-thread GL context ---
    [EAGLContext setCurrentContext:_glContext];

    // Release any previously-allocated GL objects and IOSurface before recreating
    // (handles resize / repeated setup calls without leaking resources).
    if (_emuFBO) { glDeleteFramebuffers(1, &_emuFBO); _emuFBO = 0; }
    if (_emuColorTex) { glDeleteTextures(1, &_emuColorTex); _emuColorTex = 0; }
    if (_emuDepthRB) { glDeleteRenderbuffers(1, &_emuDepthRB); _emuDepthRB = 0; }
    if (_ioSurface) { CFRelease(_ioSurface); _ioSurface = NULL; }

    // --- Step 3: get (or create) the IOSurface ---
    if (delegateSurface) {
        // Validate that the delegate's IOSurface matches the requested dimensions
        // before binding it. A size mismatch would cause undefined behaviour in
        // texImageIOSurface (the GL driver reads w×h pixels from an IOSurface of
        // a different size).
        size_t dsW = IOSurfaceGetWidth(delegateSurface);
        size_t dsH = IOSurfaceGetHeight(delegateSurface);
        if (dsW == w && dsH == h) {
            // Zero-copy path: reuse the render delegate's IOSurface so the
            // Metal presenter can display our rendered frames without a copy.
            _ioSurface = delegateSurface;
            CFRetain(_ioSurface);
            ILOG(@"ThinFrontend: using render delegate IOSurface (%zux%zu)", dsW, dsH);
        } else {
            WLOG(@"ThinFrontend: delegate IOSurface size %zux%zu != requested %ux%u — falling back to private surface",
                 dsW, dsH, w, h);
        }
    }
    if (!_ioSurface) {
        // Fallback: create a private IOSurface.
        // Omit kIOSurfacePixelFormat to match the approach used by
        // PVMetalViewController and PVLibRetroGLESCore (bound as GL_RGBA),
        // avoiding channel-swapped output from a format mismatch.
        // Frames will render correctly but won't reach the display until
        // the render delegate is updated to expose an IOSurface.
        NSDictionary *props = @{
            (id)kIOSurfaceWidth:             @(w),
            (id)kIOSurfaceHeight:            @(h),
            (id)kIOSurfaceBytesPerElement:   @4,
        };
        _ioSurface = IOSurfaceCreate((CFDictionaryRef)props);
        WLOG(@"ThinFrontend: render delegate has no IOSurface — created private surface (frames won't display)");
    }
    if (!_ioSurface) {
        ELOG(@"ThinFrontend: IOSurface unavailable — aborting FBO setup");
        return;
    }

    // Create FBO + color texture bound to the IOSurface
    glGenFramebuffers(1, &_emuFBO);
    glGenTextures(1, &_emuColorTex);

    glBindTexture(GL_TEXTURE_2D, _emuColorTex);
    // Use GL_RGBA for both internalFormat and format to match the IOSurface
    // created without an explicit kIOSurfacePixelFormat (same as PVMetalViewController
    // and PVLibRetroGLESCore). Using GL_BGRA_EXT here while omitting the pixel format
    // from the IOSurface would cause channel-swapped output.
    [_glContext texImageIOSurface:_ioSurface
                           target:GL_TEXTURE_2D
                   internalFormat:GL_RGBA
                            width:w
                           height:h
                           format:GL_RGBA
                             type:GL_UNSIGNED_BYTE
                            plane:0];
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);

    glBindFramebuffer(GL_FRAMEBUFFER, _emuFBO);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, _emuColorTex, 0);

    if (_hwRenderCallback.depth || _hwRenderCallback.stencil) {
        glGenRenderbuffers(1, &_emuDepthRB);
        glBindRenderbuffer(GL_RENDERBUFFER, _emuDepthRB);
        GLenum fmt = _hwRenderCallback.stencil ? GL_DEPTH24_STENCIL8 : GL_DEPTH_COMPONENT24;
        glRenderbufferStorage(GL_RENDERBUFFER, fmt, (GLsizei)w, (GLsizei)h);
        GLenum attach = _hwRenderCallback.stencil ? GL_DEPTH_STENCIL_ATTACHMENT : GL_DEPTH_ATTACHMENT;
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, attach, GL_RENDERBUFFER, _emuDepthRB);
    }

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        ELOG(@"ThinFrontend: FBO incomplete (status=0x%04x)", status);
        return;
    }
    ILOG(@"ThinFrontend: FBO %u ready (%ux%u) — firing context_reset", _emuFBO, w, h);
    _fboWidth  = w;
    _fboHeight = h;
    _hwFBONeedsRebuild = NO;

    // Fire context_reset now that the FBO is ready
    if (_hwRenderCallback.context_reset) {
        _hwRenderCallback.context_reset();
    }
#endif
}

// ---------------------------------------------------------------------------
// MARK: - Vulkan / MoltenVK support
// ---------------------------------------------------------------------------

#if HAVE_VULKAN

- (BOOL)setupVulkanContext {
    ILOG(@"ThinFrontend: setting up Vulkan context via MoltenVK (negotiation=%p)",
         (void *)_vulkanNegotiationInterface);

    if (![self loadMoltenVKLibrary]) {
        ELOG(@"ThinFrontend: failed to load MoltenVK library");
        return NO;
    }

    if (![self loadVulkanFunctions]) {
        ELOG(@"ThinFrontend: failed to load Vulkan functions");
        [self unloadMoltenVKLibrary];
        return NO;
    }

    if (![self createVulkanInstance]) {
        ELOG(@"ThinFrontend: failed to create Vulkan instance");
        [self unloadMoltenVKLibrary];
        return NO;
    }

    if (![self selectVulkanPhysicalDevice]) {
        ELOG(@"ThinFrontend: failed to select Vulkan physical device");
        [self destroyVulkanInstance];
        [self unloadMoltenVKLibrary];
        return NO;
    }

    // If the core provided a Vulkan context negotiation interface with a
    // create_device callback, let the core create the VkDevice. This is
    // required by cores like Flycast that need specific Vulkan extensions
    // or features enabled on the device.
    BOOL deviceReady = NO;
    if (_vulkanNegotiationInterface && _vulkanNegotiationInterface->create_device) {
        ILOG(@"ThinFrontend: calling core's create_device callback");
        deviceReady = [self createVulkanDeviceViaCore];
    }

    if (!deviceReady) {
        if (![self createVulkanDevice]) {
            ELOG(@"ThinFrontend: failed to create Vulkan device");
            // createVulkanDevice can fail AFTER vkCreateDevice succeeded (missing
            // device-level or queue-submit entry points), leaving _vulkanDevice set.
            // Destroy it before its instance, and clear the handle so nothing treats
            // the half-built context as usable. No-op when no device was created.
            [self destroyVulkanDevice];
            [self destroyVulkanInstance];
            [self unloadMoltenVKLibrary];
            return NO;
        }
    }

    [self getVulkanDeviceQueue];
    [self refreshVulkanRenderInterface];

    ILOG(@"ThinFrontend: Vulkan hardware context created successfully via MoltenVK "
         @"(coreOwnsDevice=%d)", _vulkanCoreOwnsDevice);
    return YES;
}

/// Finalize a deferred Vulkan context: create instance/device and fire context_reset.
/// Called either from SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE (when the core
/// provides one) or after retro_load_game returns (fallback for cores that don't).
- (void)finalizeVulkanContextDeferred {
    _vulkanContextDeferred = NO;

    ILOG(@"ThinFrontend: finalizing deferred Vulkan context (negotiation=%p)",
         (void *)_vulkanNegotiationInterface);

    if (![self setupVulkanContext]) {
        // setupVulkanContext has already released whatever it built on its failure
        // path (device, instance + private surface, MoltenVK handle). Record the
        // failure so startWithROMPath aborts the load instead of reporting success.
        ELOG(@"ThinFrontend: deferred Vulkan context setup failed (%s) — no VkDevice, "
             @"context_reset will not fire; the load will be aborted",
             _inRetroLoadGame ? "during retro_load_game negotiation" : "after retro_load_game");
        _vulkanContextSetupFailed = YES;
        _hwRenderRequested = NO;
        // Zeroing _hwRenderCallback (context_type included) means teardownHardwareContext
        // skips its Vulkan branch on the abort path, so drop the core's negotiation
        // interface pointer here instead of leaving it dangling past retro_deinit.
        _vulkanNegotiationInterface = NULL;
        memset(&_hwRenderCallback, 0, sizeof(_hwRenderCallback));
        return;
    }

    ILOG(@"ThinFrontend: Vulkan context ready — device=%p queue=%p coreOwned=%d",
         (void *)_vulkanDevice, (void *)_vulkanQueue, _vulkanCoreOwnsDevice);

    if (_hwRenderCallback.context_reset) {
        if (_inRetroLoadGame) {
            // Re-entrant: the negotiation interface arrived during the core's
            // graphics-context Init, which runs inside retro_load_game. PPSSPP's free
            // context_reset() trampoline derefs the global Libretro::ctx, which the
            // core assigns only AFTER CreateGraphicsContext()/retro_load_game returns
            // (see LibretroGraphicsContext.cpp:23 + libretro.cpp:1260). Firing it now
            // would deref null → crash at context_reset+12. Defer; startWithROMPath
            // fires it via fireDeferredVulkanContextResetIfNeeded once load returns.
            _vulkanContextResetPending = YES;
            ILOG(@"[VK] context_reset deferred until after retro_load_game returns "
                 @"(re-entrant negotiation path — core graphics-context global not yet assigned)");
        } else {
            ILOG(@"[VK] context_reset firing — device=%p queue=%p qfam=%u coreOwnsDevice=%d metalInterop(export=%p mvk=%p)",
                 (void *)_vulkanDevice, (void *)_vulkanQueue, _vulkanQueueFamilyIndex,
                 _vulkanCoreOwnsDevice, (void *)_vkExportMetalObjectsEXT, (void *)_vkGetMTLTextureMVK);
            _hwRenderCallback.context_reset();
            ILOG(@"[VK] context_reset completed");
        }
    }
}

/// Fire a context_reset that was deferred because it would otherwise have run
/// re-entrantly inside the core's retro_load_game (before the core assigned its
/// global graphics-context pointer). Called once retro_load_game has returned, on
/// the same thread that called it. Safe no-op when nothing is pending.
- (void)fireDeferredVulkanContextResetIfNeeded {
    if (!_vulkanContextResetPending) return;
    _vulkanContextResetPending = NO;
    if (_hwRenderCallback.context_reset) {
        ILOG(@"[VK] firing deferred context_reset (post retro_load_game) — device=%p queue=%p qfam=%u",
             (void *)_vulkanDevice, (void *)_vulkanQueue, _vulkanQueueFamilyIndex);
        _hwRenderCallback.context_reset();
        ILOG(@"[VK] deferred context_reset completed");
    }
}

- (void)destroyVulkanContext {
    [self destroyVulkanDevice];
    [self destroyVulkanInstance];
    [self unloadMoltenVKLibrary];
    [self resetVulkanRenderInterface];
}

- (BOOL)loadMoltenVKLibrary {
    // Try explicit MoltenVK paths FIRST. RTLD_DEFAULT is unreliable because
    // other frameworks (e.g. PVDolphin) may export their own vkGetInstanceProcAddr
    // stub that shadows the real MoltenVK symbol and isn't callable.
    NSBundle *mainBundle = NSBundle.mainBundle;
    NSString *frameworksPath = [mainBundle.privateFrameworksPath
                                stringByAppendingPathComponent:@"MoltenVK.framework/MoltenVK"];
    NSString *bundleFrameworksPath = [[mainBundle bundlePath]
                                      stringByAppendingPathComponent:@"Frameworks/MoltenVK.framework/MoltenVK"];

    NSMutableArray<NSString *> *bundlePaths = [NSMutableArray array];
    if (frameworksPath)       [bundlePaths addObject:frameworksPath];
    if (bundleFrameworksPath) [bundlePaths addObject:bundleFrameworksPath];

    for (NSString *p in bundlePaths) {
        if (!p) continue;
        _vulkanLibrary = dlopen(p.UTF8String, RTLD_LOCAL | RTLD_LAZY);
        if (_vulkanLibrary) {
            ILOG(@"ThinFrontend: MoltenVK loaded from bundle path: %@", p);
            return YES;
        }
        DLOG(@"ThinFrontend: failed to load MoltenVK from %@ (%s)", p, dlerror());
    }

    const char *hardcodedPaths[] = {
        "@rpath/MoltenVK.framework/MoltenVK",
        "MoltenVK.framework/MoltenVK",
        "MoltenVK",
        "../Contents/MoltenVK.framework/MoltenVK",
        "/System/Library/Frameworks/MoltenVK.framework/MoltenVK",
        "/usr/local/lib/libMoltenVK.dylib",
        NULL
    };
    for (int i = 0; hardcodedPaths[i] != NULL; i++) {
        _vulkanLibrary = dlopen(hardcodedPaths[i], RTLD_LOCAL | RTLD_LAZY);
        if (_vulkanLibrary) {
            ILOG(@"ThinFrontend: MoltenVK loaded from: %s", hardcodedPaths[i]);
            return YES;
        }
        DLOG(@"ThinFrontend: failed to load MoltenVK from: %s (%s)", hardcodedPaths[i], dlerror());
    }

    // Last resort: RTLD_DEFAULT. Validate with dladdr that the symbol actually
    // lives in a MoltenVK image — other frameworks (PVDolphin, etc.) can export
    // a non-functional vkGetInstanceProcAddr stub that crashes when called.
    {
        void *sym = dlsym(RTLD_DEFAULT, "vkGetInstanceProcAddr");
        if (sym) {
            Dl_info info = {0};
            BOOL isMoltenVK = NO;
            if (dladdr(sym, &info) && info.dli_fname) {
                NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
                isMoltenVK = ([imagePath.lastPathComponent containsString:@"MoltenVK"]
                              || [imagePath containsString:@"MoltenVK.framework"]);
                ILOG(@"ThinFrontend: RTLD_DEFAULT vkGetInstanceProcAddr resolved from: %s (isMoltenVK=%d)",
                     info.dli_fname, isMoltenVK);
            }
            if (isMoltenVK) {
                _vulkanLibrary = RTLD_DEFAULT;
                ILOG(@"ThinFrontend: MoltenVK symbols available via RTLD_DEFAULT (verified)");
                return YES;
            }
            WLOG(@"ThinFrontend: RTLD_DEFAULT has vkGetInstanceProcAddr but NOT from MoltenVK — "
                 @"rejecting to avoid crash (source: %s)",
                 info.dli_fname ? info.dli_fname : "unknown");
        }
    }

    ELOG(@"ThinFrontend: failed to load MoltenVK from any known path");
    return NO;
}

- (void)unloadMoltenVKLibrary {
    if (_vulkanLibrary && _vulkanLibrary != RTLD_DEFAULT) {
        dlclose(_vulkanLibrary);
        _vulkanLibrary = NULL;
        ILOG(@"ThinFrontend: MoltenVK library unloaded");
    } else if (_vulkanLibrary == RTLD_DEFAULT) {
        _vulkanLibrary = NULL;
        ILOG(@"ThinFrontend: MoltenVK (RTLD_DEFAULT) reference released");
    }
}

- (BOOL)loadVulkanFunctions {
    if (!_vulkanLibrary) {
        ELOG(@"ThinFrontend: cannot load Vulkan functions — MoltenVK not loaded");
        return NO;
    }

    // When _vulkanLibrary == RTLD_DEFAULT the symbols are already in the
    // process image; use RTLD_DEFAULT directly for the initial dlsym lookup.
    void *libHandle = (_vulkanLibrary == RTLD_DEFAULT) ? RTLD_DEFAULT : _vulkanLibrary;
    ILOG(@"ThinFrontend: resolving vkGetInstanceProcAddr from %s",
         libHandle == RTLD_DEFAULT ? "RTLD_DEFAULT" : "dlopen handle");
    _vkGetInstanceProcAddr = (PFN_vkVoidFunction (*)(VkInstance, const char *))dlsym(libHandle, "vkGetInstanceProcAddr");
    if (!_vkGetInstanceProcAddr) {
        ELOG(@"ThinFrontend: failed to load vkGetInstanceProcAddr (%s)", dlerror());
        return NO;
    }
    ILOG(@"ThinFrontend: vkGetInstanceProcAddr=%p", (void *)_vkGetInstanceProcAddr);

    _vkCreateInstance = (VkResult (*)(const void *, const void *, VkInstance *))
        _vkGetInstanceProcAddr(NULL, "vkCreateInstance");
    if (!_vkCreateInstance) {
        ELOG(@"ThinFrontend: failed to load vkCreateInstance");
        return NO;
    }

    ILOG(@"ThinFrontend: essential Vulkan functions loaded (vkCreateInstance=%p)",
         (void *)_vkCreateInstance);
    return YES;
}

/// Configure MoltenVK for optimal performance on Apple Silicon (iOS/tvOS 17+).
/// Environment variables are read by MoltenVK during vkCreateInstance; they must
/// be set before that call. Only overrides values that aren't already set so the
/// user can still override via Xcode scheme environment variables.
- (void)configureMoltenVKEnvironment {
    auto setIfAbsent = ^(const char *key, const char *value) {
        if (!getenv(key)) {
            setenv(key, value, 0);
        }
    };

    // Async queue submits — dispatch vkQueueSubmit encoding to a GCD queue so the
    // emulation thread isn't blocked waiting for Metal command buffer encoding.
    setIfAbsent("MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS", "0");

    // Resume from transient VK_ERROR_DEVICE_LOST instead of crashing.
    setIfAbsent("MVK_CONFIG_RESUME_LOST_DEVICE", "1");

    // Use Metal events for Vulkan semaphore support (available on all A-series
    // GPUs with iOS 12+). Enables multi-queue synchronization without CPU stalls.
    setIfAbsent("MVK_CONFIG_VK_SEMAPHORE_SUPPORT_STYLE", "2");

    // LZFSE pipeline cache compression — Apple's fastest compressor for larger data.
    setIfAbsent("MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM", "1");

    // Metal argument buffers — increases resource binding limits and generally
    // improves descriptor set performance on Apple Silicon.
    setIfAbsent("MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", "1");

    // Ensure fast math is on (already MoltenVK's default, but be explicit).
    setIfAbsent("MVK_CONFIG_FAST_MATH_ENABLED", "1");

    // Disable performance tracking overhead in release builds.
    setIfAbsent("MVK_CONFIG_PERFORMANCE_TRACKING", "0");

    ILOG(@"ThinFrontend: MoltenVK environment configured for Apple Silicon");
}

- (BOOL)createVulkanInstance {
    [self configureMoltenVKEnvironment];

    // Use the core's VkApplicationInfo when the negotiation interface provides one;
    // fall back to our default otherwise.
    const VkApplicationInfo *coreAppInfo = NULL;
    if (_vulkanNegotiationInterface && _vulkanNegotiationInterface->get_application_info) {
        coreAppInfo = _vulkanNegotiationInterface->get_application_info();
        if (coreAppInfo) {
            ILOG(@"ThinFrontend: using core-provided VkApplicationInfo (app=%s api=0x%08x)",
                 coreAppInfo->pApplicationName ? coreAppInfo->pApplicationName : "(null)",
                 coreAppInfo->apiVersion);
        }
    }

    // Query the highest Vulkan API version MoltenVK supports so the core
    // can resolve 1.1/1.2 functions via get_device_proc_addr. Requesting
    // 1.0 caused cores like Flycast to get NULL back for promoted functions
    // (e.g. vkGetBufferMemoryRequirements2) and crash.
    uint32_t bestApiVersion = VK_API_VERSION_1_2;
    typedef VkResult (*PFN_vkEnumerateInstanceVersion)(uint32_t *);
    PFN_vkEnumerateInstanceVersion enumVer = (PFN_vkEnumerateInstanceVersion)
        _vkGetInstanceProcAddr(NULL, "vkEnumerateInstanceVersion");
    if (enumVer) {
        uint32_t instanceVersion = 0;
        if (enumVer(&instanceVersion) == VK_SUCCESS && instanceVersion > 0) {
            bestApiVersion = instanceVersion;
            ILOG(@"ThinFrontend: MoltenVK reports instance version %u.%u.%u",
                 VK_API_VERSION_MAJOR(bestApiVersion),
                 VK_API_VERSION_MINOR(bestApiVersion),
                 VK_API_VERSION_PATCH(bestApiVersion));
        }
    }

    VkApplicationInfo defaultAppInfo = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pNext = NULL,
        .pApplicationName = "PVThinFrontend",
        .applicationVersion = 1,
        .pEngineName = "PVThinFrontend",
        .engineVersion = 1,
        .apiVersion = bestApiVersion,
    };

    // Enable the instance extensions Vulkan HW-render cores need. Without them the
    // core cannot resolve VK_KHR_surface functions (vkGetPhysicalDeviceSurfaceSupportKHR,
    // vkGetPhysicalDeviceSurfaceCapabilitiesKHR, …) → those proc-addresses come back
    // NULL → the core's create_device → ReinitSurface → ChooseQueue calls a null
    // pointer → EXC_BAD_ACCESS at 0x0 (PPSSPP's VulkanContext::ChooseQueue). Also enable
    // get_physical_device_properties2 so the core can load vkGetPhysicalDeviceFeatures2/
    // Properties2 even though the app's VkApplicationInfo apiVersion is 1.0. MoltenVK
    // supports all three (see its reported extension list at instance creation).
    static const char *kInstanceExtensions[] = {
        "VK_KHR_surface",
        "VK_EXT_metal_surface",
        "VK_KHR_get_physical_device_properties2",
    };

    // Use the core's app info when provided, but NEVER below bestApiVersion. Cores
    // (PPSSPP, Flycast) often request apiVersion 1.0, which makes MoltenVK create a
    // 1.0 instance — then vkGetDeviceProcAddr returns NULL for the 1.1-promoted
    // functions (vkGetBufferMemoryRequirements2, vkBindBufferMemory2, …). The core's
    // VMA allocator calls those unconditionally → null call → crash in vmaCreateBuffer.
    // Bumping the instance apiVersion to what MoltenVK actually supports (1.2.x) makes
    // those proc-addresses resolve. We only ever raise it, never lower the core's ask.
    VkApplicationInfo effectiveAppInfo = coreAppInfo ? *coreAppInfo : defaultAppInfo;
    if (effectiveAppInfo.apiVersion < bestApiVersion) {
        ILOG(@"ThinFrontend: raising instance apiVersion 0x%08x → 0x%08x so 1.1-promoted "
             @"functions resolve (core requested below MoltenVK's supported version)",
             effectiveAppInfo.apiVersion, bestApiVersion);
        effectiveAppInfo.apiVersion = bestApiVersion;
    }

    VkInstanceCreateInfo createInfo = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pNext = NULL,
        .flags = 0,
        .pApplicationInfo = &effectiveAppInfo,
        .enabledLayerCount = 0,
        .ppEnabledLayerNames = NULL,
        .enabledExtensionCount = (uint32_t)(sizeof(kInstanceExtensions) / sizeof(kInstanceExtensions[0])),
        .ppEnabledExtensionNames = kInstanceExtensions,
    };

    VkResult result = _vkCreateInstance(&createInfo, NULL, &_vulkanInstance);
    if (result != VK_SUCCESS) {
        ELOG(@"ThinFrontend: vkCreateInstance failed (result=%d)", result);
        return NO;
    }

    // Load instance-specific functions
    _vkDestroyInstance = (void (*)(VkInstance, const void *))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkDestroyInstance");
    _vkEnumeratePhysicalDevices = (VkResult (*)(VkInstance, uint32_t *, VkPhysicalDevice *))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkEnumeratePhysicalDevices");
    _vkCreateDevice = (VkResult (*)(VkPhysicalDevice, const void *, const void *, VkDevice *))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkCreateDevice");

    if (!_vkDestroyInstance || !_vkEnumeratePhysicalDevices || !_vkCreateDevice) {
        ELOG(@"ThinFrontend: failed to load instance-level Vulkan functions");
        return NO;
    }

    ILOG(@"ThinFrontend: Vulkan instance created");
    return YES;
}

- (void)destroyVulkanInstance {
    // Destroy the private core surface BEFORE the instance that owns it. The core's
    // own vkDestroySurfaceKHR is a no-op (it never frees what we passed), so we own
    // teardown here. Resolve the entry point dynamically (bundled vulkan.h is v17).
    if (_vulkanCoreSurface != VK_NULL_HANDLE && _vulkanInstance && _vkGetInstanceProcAddr) {
        typedef void (*PFN_pvDestroySurfaceKHR)(VkInstance, VkSurfaceKHR, const void *);
        PFN_pvDestroySurfaceKHR destroySurface = (PFN_pvDestroySurfaceKHR)
            _vkGetInstanceProcAddr(_vulkanInstance, "vkDestroySurfaceKHR");
        if (destroySurface) {
            destroySurface(_vulkanInstance, _vulkanCoreSurface, NULL);
        }
        _vulkanCoreSurface = VK_NULL_HANDLE;
    }
    _vulkanSurfaceLayer = nil;

    if (_vulkanInstance && _vkDestroyInstance) {
        _vkDestroyInstance(_vulkanInstance, NULL);
        _vulkanInstance = NULL;
        ILOG(@"ThinFrontend: Vulkan instance destroyed");
    }
}

- (BOOL)selectVulkanPhysicalDevice {
    if (!_vulkanInstance || !_vkEnumeratePhysicalDevices) {
        ELOG(@"ThinFrontend: cannot select physical device — no instance");
        return NO;
    }

    uint32_t deviceCount = 0;
    VkResult result = _vkEnumeratePhysicalDevices(_vulkanInstance, &deviceCount, NULL);
    if (result != 0 || deviceCount == 0) {
        ELOG(@"ThinFrontend: no Vulkan physical devices (result=%d, count=%u)", result, deviceCount);
        return NO;
    }

    VkPhysicalDevice devices[1];
    uint32_t requestCount = 1;
    result = _vkEnumeratePhysicalDevices(_vulkanInstance, &requestCount, devices);
    if (result != 0 || requestCount == 0) {
        ELOG(@"ThinFrontend: failed to get physical device (result=%d)", result);
        return NO;
    }

    _vulkanPhysicalDevice = devices[0];
    ILOG(@"ThinFrontend: Vulkan physical device selected");
    return YES;
}

- (BOOL)createVulkanDevice {
    if (!_vulkanPhysicalDevice || !_vkCreateDevice) {
        ELOG(@"ThinFrontend: cannot create device — no physical device");
        return NO;
    }

    float queuePriority = 1.0f;
    VkDeviceQueueCreateInfo queueCreateInfo = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .pNext = NULL,
        .flags = 0,
        .queueFamilyIndex = 0,
        .queueCount = 1,
        .pQueuePriorities = &queuePriority,
    };

    // Enumerate available device extensions and enable the ones commonly
    // needed by Vulkan cores (Flycast, Beetle PSX HW, etc.).
    PFN_vkEnumerateDeviceExtensionProperties vkEnumDevExts =
        (PFN_vkEnumerateDeviceExtensionProperties)
        _vkGetInstanceProcAddr(_vulkanInstance, "vkEnumerateDeviceExtensionProperties");

    // Extensions we want to enable if available.
    static const char *kDesiredExtensions[] = {
        "VK_EXT_metal_objects",
        "VK_KHR_push_descriptor",
        "VK_KHR_dedicated_allocation",
        "VK_KHR_get_memory_requirements2",
        "VK_KHR_sampler_mirror_clamp_to_edge",
        "VK_KHR_dynamic_rendering",
        "VK_KHR_synchronization2",
        "VK_KHR_portability_subset",
        "VK_KHR_maintenance1",
        "VK_KHR_maintenance2",
        "VK_KHR_maintenance3",
        "VK_KHR_bind_memory2",
        "VK_KHR_descriptor_update_template",
        "VK_KHR_image_format_list",
        "VK_EXT_descriptor_indexing",
        "VK_KHR_create_renderpass2",
        "VK_KHR_timeline_semaphore",
    };
    static const uint32_t kDesiredCount = sizeof(kDesiredExtensions) / sizeof(kDesiredExtensions[0]);

    const char *enabledExtensions[32];
    uint32_t enabledExtensionCount = 0;
    _vulkanExtMetalObjectsEnabled = NO;

    if (vkEnumDevExts) {
        uint32_t extCount = 0;
        if (vkEnumDevExts(_vulkanPhysicalDevice, NULL, &extCount, NULL) == VK_SUCCESS && extCount > 0) {
            VkExtensionProperties *exts = (VkExtensionProperties *)malloc(extCount * sizeof(VkExtensionProperties));
            if (exts) {
                if (vkEnumDevExts(_vulkanPhysicalDevice, NULL, &extCount, exts) == VK_SUCCESS) {
                    for (uint32_t d = 0; d < kDesiredCount && enabledExtensionCount < 32; d++) {
                        for (uint32_t i = 0; i < extCount; i++) {
                            if (strcmp(exts[i].extensionName, kDesiredExtensions[d]) == 0) {
                                enabledExtensions[enabledExtensionCount++] = kDesiredExtensions[d];
                                if (strcmp(kDesiredExtensions[d], "VK_EXT_metal_objects") == 0) {
                                    _vulkanExtMetalObjectsEnabled = YES;
                                }
                                break;
                            }
                        }
                    }
                }
                free(exts);
            }
        }
    }

    ILOG(@"ThinFrontend: enabling %u device extensions", enabledExtensionCount);
    for (uint32_t i = 0; i < enabledExtensionCount; i++) {
        DLOG(@"ThinFrontend:   [%u] %s", i, enabledExtensions[i]);
    }

    VkDeviceCreateInfo createInfo = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = NULL,
        .flags = 0,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queueCreateInfo,
        .enabledLayerCount = 0,
        .ppEnabledLayerNames = NULL,
        .enabledExtensionCount = enabledExtensionCount,
        .ppEnabledExtensionNames = enabledExtensionCount > 0 ? enabledExtensions : NULL,
        .pEnabledFeatures = NULL,
    };

    VkResult result = _vkCreateDevice(_vulkanPhysicalDevice, &createInfo, NULL, &_vulkanDevice);
    if (result != VK_SUCCESS) {
        ELOG(@"ThinFrontend: vkCreateDevice failed (result=%d)", result);
        return NO;
    }

    if (_vulkanExtMetalObjectsEnabled) {
        ILOG(@"ThinFrontend: VK_EXT_metal_objects enabled at device creation");
    }

    // Load device-specific functions
    _vkGetDeviceProcAddr = (PFN_vkVoidFunction (*)(VkDevice, const char *))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkGetDeviceProcAddr");
    _vkDestroyDevice = (void (*)(VkDevice, const void *))
        _vkGetDeviceProcAddr(_vulkanDevice, "vkDestroyDevice");
    _vkGetDeviceQueue = (void (*)(VkDevice, uint32_t, uint32_t, VkQueue *))
        _vkGetDeviceProcAddr(_vulkanDevice, "vkGetDeviceQueue");

    if (!_vkGetDeviceProcAddr || !_vkDestroyDevice || !_vkGetDeviceQueue) {
        ELOG(@"ThinFrontend: failed to load device-level Vulkan functions");
        return NO;
    }

    // Load command submission functions
    _vkQueueSubmit = (PFN_vkQueueSubmit)
        _vkGetDeviceProcAddr(_vulkanDevice, "vkQueueSubmit");
    _vkQueueWaitIdle = (VkResult (*)(VkQueue))
        _vkGetDeviceProcAddr(_vulkanDevice, "vkQueueWaitIdle");
    _vkEnumerateDeviceExtensionProperties = (PFN_vkEnumerateDeviceExtensionProperties)
        _vkGetInstanceProcAddr(_vulkanInstance, "vkEnumerateDeviceExtensionProperties");

    if (!_vkQueueSubmit || !_vkQueueWaitIdle) {
        ELOG(@"ThinFrontend: failed to load vkQueueSubmit / vkQueueWaitIdle");
        return NO;
    }

    // Load fence functions for triple-buffer synchronisation (non-fatal if unavailable;
    // the code falls back to vkQueueWaitIdle when any fence function is missing).
    _vkCreateFence  = (PFN_vkCreateFence) _vkGetDeviceProcAddr(_vulkanDevice, "vkCreateFence");
    _vkDestroyFence = (PFN_vkDestroyFence)_vkGetDeviceProcAddr(_vulkanDevice, "vkDestroyFence");
    _vkWaitForFences = (PFN_vkWaitForFences)_vkGetDeviceProcAddr(_vulkanDevice, "vkWaitForFences");
    _vkResetFences  = (PFN_vkResetFences) _vkGetDeviceProcAddr(_vulkanDevice, "vkResetFences");

    if (_vkCreateFence && _vkDestroyFence && _vkWaitForFences && _vkResetFences) {
        VkFenceCreateInfo fenceCI = {
            .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .pNext = NULL,
            .flags = VK_FENCE_CREATE_SIGNALED_BIT,
        };
        _vulkanFrameIndex = 0;
        BOOL fencesOK = YES;
        for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
            VkResult fr = _vkCreateFence(_vulkanDevice, &fenceCI, NULL, &_vulkanFrameFences[i]);
            if (fr != VK_SUCCESS) {
                WLOG(@"ThinFrontend: vkCreateFence[%d] failed (result=%d) — will use vkQueueWaitIdle", i, fr);
                _vulkanFrameFences[i] = VK_NULL_HANDLE;
                fencesOK = NO;
                break;
            }
        }
        if (fencesOK) {
            ILOG(@"ThinFrontend: triple-buffer frame fences created (%d slots)", THIN_VULKAN_SYNC_SLOTS);
        } else {
            for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
                if (_vulkanFrameFences[i]) {
                    _vkDestroyFence(_vulkanDevice, _vulkanFrameFences[i], NULL);
                    _vulkanFrameFences[i] = VK_NULL_HANDLE;
                }
            }
        }
    } else {
        WLOG(@"ThinFrontend: fence functions unavailable — falling back to vkQueueWaitIdle");
        for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
            _vulkanFrameFences[i] = VK_NULL_HANDLE;
        }
    }

    // Load Metal interop functions (MoltenVK-specific; non-fatal if unavailable)
    // Primary: VK_EXT_metal_objects (MoltenVK >= 1.2)
    _vkExportMetalObjectsEXT = (void (*)(VkDevice, void *))
        _vkGetDeviceProcAddr(_vulkanDevice, "vkExportMetalObjectsEXT");
    if (!_vkExportMetalObjectsEXT) {
        _vkExportMetalObjectsEXT = (void (*)(VkDevice, void *))
            _vkGetInstanceProcAddr(_vulkanInstance, "vkExportMetalObjectsEXT");
    }

    _vkGetMTLTextureMVK = (void (*)(VkImage, void **))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkGetMTLTextureMVK");
    if (!_vkGetMTLTextureMVK) {
        _vkGetMTLTextureMVK = (void (*)(VkImage, void **))
            _vkGetDeviceProcAddr(_vulkanDevice, "vkGetMTLTextureMVK");
    }

    if (_vkExportMetalObjectsEXT) {
        ILOG(@"ThinFrontend: Vulkan Metal interop via VK_EXT_metal_objects");
    } else if (_vkGetMTLTextureMVK) {
        ILOG(@"ThinFrontend: Vulkan Metal interop via vkGetMTLTextureMVK (MVK deprecated)");
    } else {
        WLOG(@"ThinFrontend: no Vulkan→Metal interop available; frames won't display");
    }

    ILOG(@"ThinFrontend: Vulkan device created (frontend-owned)");
    return YES;
}

/// Let the core create the VkDevice via the context negotiation interface.
/// On success, sets _vulkanDevice, _vulkanQueue, _vulkanPhysicalDevice,
/// and marks _vulkanCoreOwnsDevice = YES. Also loads device-level function
/// pointers from the core-created device.
- (BOOL)createVulkanDeviceViaCore {
    if (!_vulkanNegotiationInterface || !_vulkanNegotiationInterface->create_device) {
        return NO;
    }

    struct retro_vulkan_context vkCtx = {0};

    PFN_vkGetInstanceProcAddr realGetInstanceProcAddr =
        (PFN_vkGetInstanceProcAddr)_vkGetInstanceProcAddr;

    /// Query the physical device for ALL supported features and pass them
    /// to the core. Previously we passed `{0}` (all features off), which
    /// is the protocol-correct signal of "no feature requirements from
    /// the frontend" — but cores like flycast treat the struct as a list
    /// of features the frontend GUARANTEES are enabled and use them
    /// unconditionally in their renderer. With all flags false, flycast's
    /// shader pipeline writes to memory backed by disabled features
    /// (e.g. `samplerAnisotropy`, `independentBlend`,
    /// `fragmentStoresAndAtomics`) and the first vkQueueSubmit hits a
    /// GPU page fault → device lost → app crash.
    ///
    /// Forwarding everything the GPU advertises lets the core enable
    /// whichever subset it actually needs without us having to enumerate
    /// each one.
    VkPhysicalDeviceFeatures supportedFeatures = {0};
    typedef void (*PFN_vkGetPhysicalDeviceFeatures)(VkPhysicalDevice, VkPhysicalDeviceFeatures *);
    PFN_vkGetPhysicalDeviceFeatures getFeatures = (PFN_vkGetPhysicalDeviceFeatures)
        realGetInstanceProcAddr(_vulkanInstance, "vkGetPhysicalDeviceFeatures");
    if (getFeatures && _vulkanPhysicalDevice) {
        getFeatures(_vulkanPhysicalDevice, &supportedFeatures);
        ILOG(@"ThinFrontend: queried physical-device features (anisotropy=%d "
             @"independentBlend=%d fragmentStoresAndAtomics=%d shaderClipDistance=%d "
             @"imageCubeArray=%d wideLines=%d geometryShader=%d tessellationShader=%d)",
             supportedFeatures.samplerAnisotropy,
             supportedFeatures.independentBlend,
             supportedFeatures.fragmentStoresAndAtomics,
             supportedFeatures.shaderClipDistance,
             supportedFeatures.imageCubeArray,
             supportedFeatures.wideLines,
             supportedFeatures.geometryShader,
             supportedFeatures.tessellationShader);
    } else {
        WLOG(@"ThinFrontend: vkGetPhysicalDeviceFeatures unavailable — passing {0} (may crash cores that assume feature availability)");
    }

    /// Log device properties so we can confirm we negotiated against the
    /// expected MoltenVK Metal-backed GPU. Useful when the core later
    /// crashes — knowing apiVersion + deviceType narrows triage.
    typedef void (*PFN_vkGetPhysicalDeviceProperties)(VkPhysicalDevice, VkPhysicalDeviceProperties *);
    PFN_vkGetPhysicalDeviceProperties getProps = (PFN_vkGetPhysicalDeviceProperties)
        realGetInstanceProcAddr(_vulkanInstance, "vkGetPhysicalDeviceProperties");
    if (getProps && _vulkanPhysicalDevice) {
        VkPhysicalDeviceProperties props = {0};
        getProps(_vulkanPhysicalDevice, &props);
        ILOG(@"ThinFrontend: physical-device '%s' apiVersion=%u.%u.%u deviceType=%d vendorID=0x%04x",
             props.deviceName,
             VK_VERSION_MAJOR(props.apiVersion),
             VK_VERSION_MINOR(props.apiVersion),
             VK_VERSION_PATCH(props.apiVersion),
             (int)props.deviceType,
             props.vendorID);
    }

    /// The frontend requires VK_EXT_metal_objects to extract MTLTextures
    /// from core-rendered VkImages for display on screen. Verify it's
    /// supported on this GPU before asking the core to enable it — if it
    /// isn't, the core's create_device WILL fail with a non-descriptive
    /// false, masking the real "extension missing" cause.
    typedef VkResult (*PFN_vkEnumerateDeviceExtensionProperties)(
        VkPhysicalDevice, const char *, uint32_t *, VkExtensionProperties *);
    PFN_vkEnumerateDeviceExtensionProperties enumExts =
        (PFN_vkEnumerateDeviceExtensionProperties)
            realGetInstanceProcAddr(_vulkanInstance, "vkEnumerateDeviceExtensionProperties");
    BOOL metalObjectsSupported = NO;
    if (enumExts && _vulkanPhysicalDevice) {
        uint32_t extCount = 0;
        enumExts(_vulkanPhysicalDevice, NULL, &extCount, NULL);
        if (extCount > 0) {
            VkExtensionProperties *exts =
                (VkExtensionProperties *)calloc(extCount, sizeof(VkExtensionProperties));
            if (exts) {
                enumExts(_vulkanPhysicalDevice, NULL, &extCount, exts);
                for (uint32_t i = 0; i < extCount; i++) {
                    if (strcmp(exts[i].extensionName, "VK_EXT_metal_objects") == 0) {
                        metalObjectsSupported = YES;
                        break;
                    }
                }
                free(exts);
            }
        }
    }
    if (!metalObjectsSupported) {
        WLOG(@"ThinFrontend: VK_EXT_metal_objects NOT in physical-device extension list — "
             @"core create_device is likely to fail; MoltenVK should always advertise this");
    }

    const char *requiredExtensions[] = { "VK_EXT_metal_objects" };

    /// Create the VkSurfaceKHR the core's create_device needs (see the
    /// _vulkanCoreSurface ivar doc). We pass a REAL Metal surface built from a
    /// private throwaway CAMetalLayer — mirroring RetroArch's proven path — rather
    /// than VK_NULL_HANDLE (PPSSPP asserts/crashes on null) or a headless surface
    /// (MoltenVK's headless format list is implementation-defined and may be empty,
    /// which would just move the crash to the next line). The bundled vulkan.h is
    /// VK_HEADER_VERSION 17, which predates VK_EXT_metal_surface, so define the
    /// (ABI-stable) struct + enum locally and resolve the entry point dynamically.
    if (_vulkanCoreSurface == VK_NULL_HANDLE) {
        enum { PV_VK_STRUCTURE_TYPE_METAL_SURFACE_CREATE_INFO_EXT = 1000217000 };
        typedef struct {
            VkStructureType sType;
            const void *pNext;
            uint32_t flags;          // VkMetalSurfaceCreateFlagsEXT (reserved, 0)
            const void *pLayer;      // const CAMetalLayer *
        } PVVkMetalSurfaceCreateInfoEXT;
        typedef VkResult (*PFN_pvCreateMetalSurfaceEXT)(
            VkInstance, const PVVkMetalSurfaceCreateInfoEXT *, const void *, VkSurfaceKHR *);
        PFN_pvCreateMetalSurfaceEXT createMetalSurface = (PFN_pvCreateMetalSurfaceEXT)
            realGetInstanceProcAddr(_vulkanInstance, "vkCreateMetalSurfaceEXT");
        if (createMetalSurface) {
            if (!_vulkanSurfaceLayer) {
                _vulkanSurfaceLayer = [CAMetalLayer layer];   // private; never attached to a view
            }
            PVVkMetalSurfaceCreateInfoEXT metalInfo = {
                .sType = (VkStructureType)PV_VK_STRUCTURE_TYPE_METAL_SURFACE_CREATE_INFO_EXT,
                .pNext = NULL,
                .flags = 0,
                .pLayer = (__bridge const void *)_vulkanSurfaceLayer,
            };
            VkSurfaceKHR surface = VK_NULL_HANDLE;
            VkResult sres = createMetalSurface(_vulkanInstance, &metalInfo, NULL, &surface);
            if (sres == VK_SUCCESS && surface != VK_NULL_HANDLE) {
                _vulkanCoreSurface = surface;
                ILOG(@"ThinFrontend: created private Metal VkSurfaceKHR=%p for core "
                     @"queue/format negotiation (offscreen — never presented)", (void *)surface);
            } else {
                WLOG(@"ThinFrontend: vkCreateMetalSurfaceEXT failed (result=%d) — passing "
                     @"VK_NULL_HANDLE; cores that require a surface (PPSSPP) will crash", sres);
            }
        } else {
            WLOG(@"ThinFrontend: vkCreateMetalSurfaceEXT unavailable — passing VK_NULL_HANDLE "
                 @"(PPSSPP will crash in ChooseQueue)");
        }
    }

    ILOG(@"ThinFrontend: invoking core create_device(instance=%p gpu=%p metal_objects=%s surface=%p)",
         (void *)_vulkanInstance, (void *)_vulkanPhysicalDevice,
         metalObjectsSupported ? "yes" : "MISSING", (void *)_vulkanCoreSurface);

    bool ok = _vulkanNegotiationInterface->create_device(
        &vkCtx,
        _vulkanInstance,
        _vulkanPhysicalDevice,
        _vulkanCoreSurface,          // real Metal surface (offscreen); core queries but never presents
        realGetInstanceProcAddr,
        requiredExtensions, 1,
        NULL, 0,                     // no required device layers from frontend
        &supportedFeatures
    );

    if (!ok || !vkCtx.device) {
        WLOG(@"ThinFrontend: core create_device returned %s (device=%p) — falling back to frontend device. "
             @"Common causes: required extension unavailable, queue family mismatch, core-internal Vulkan init failure",
             ok ? "true" : "false", (void *)vkCtx.device);
        return NO;
    }

    _vulkanDevice = vkCtx.device;
    _vulkanQueue = vkCtx.queue;
    _vulkanPhysicalDevice = vkCtx.gpu ? vkCtx.gpu : _vulkanPhysicalDevice;
    _vulkanQueueFamilyIndex = vkCtx.queue_family_index;
    _vulkanCoreOwnsDevice = YES;

    ILOG(@"ThinFrontend: core created VkDevice=%p queue=%p queueFamily=%u",
         (void *)_vulkanDevice, (void *)_vulkanQueue, _vulkanQueueFamilyIndex);

    /// Verify the queue family the core chose actually supports both
    /// graphics AND compute. Flycast in particular dispatches compute
    /// shaders for some VRAM transfer paths — if the core picked a
    /// transfer-only or graphics-only family, the first compute submit
    /// produces a GPU page fault with an opaque "device lost" surface.
    typedef void (*PFN_vkGetPhysicalDeviceQueueFamilyProperties)(
        VkPhysicalDevice, uint32_t *, VkQueueFamilyProperties *);
    PFN_vkGetPhysicalDeviceQueueFamilyProperties getQueueFamilies =
        (PFN_vkGetPhysicalDeviceQueueFamilyProperties)
            realGetInstanceProcAddr(_vulkanInstance, "vkGetPhysicalDeviceQueueFamilyProperties");
    if (getQueueFamilies && _vulkanPhysicalDevice) {
        uint32_t qCount = 0;
        getQueueFamilies(_vulkanPhysicalDevice, &qCount, NULL);
        if (qCount > 0 && _vulkanQueueFamilyIndex < qCount) {
            VkQueueFamilyProperties *families =
                (VkQueueFamilyProperties *)calloc(qCount, sizeof(VkQueueFamilyProperties));
            if (families) {
                getQueueFamilies(_vulkanPhysicalDevice, &qCount, families);
                VkQueueFlags flags = families[_vulkanQueueFamilyIndex].queueFlags;
                BOOL hasGraphics = (flags & VK_QUEUE_GRAPHICS_BIT) != 0;
                BOOL hasCompute  = (flags & VK_QUEUE_COMPUTE_BIT) != 0;
                ILOG(@"ThinFrontend: chosen queue family %u flags=0x%x graphics=%d compute=%d",
                     _vulkanQueueFamilyIndex, flags, hasGraphics, hasCompute);
                if (!hasGraphics || !hasCompute) {
                    WLOG(@"ThinFrontend: queue family %u missing %s — cores that dispatch %s may crash on first submit",
                         _vulkanQueueFamilyIndex,
                         (!hasGraphics && !hasCompute) ? "graphics+compute" :
                             (!hasGraphics ? "graphics" : "compute"),
                         (!hasGraphics && !hasCompute) ? "either" :
                             (!hasGraphics ? "draws" : "compute"));
                }
                free(families);
            }
        }
    }

    // Load device-level function pointers so the rest of the frontend
    // (command submission, Metal interop, fences) works correctly with
    // the core-created device.
    _vkGetDeviceProcAddr = (PFN_vkVoidFunction (*)(VkDevice, const char *))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkGetDeviceProcAddr");
    if (_vkGetDeviceProcAddr) {
        _vkDestroyDevice = (void (*)(VkDevice, const void *))
            _vkGetDeviceProcAddr(_vulkanDevice, "vkDestroyDevice");
        _vkGetDeviceQueue = (void (*)(VkDevice, uint32_t, uint32_t, VkQueue *))
            _vkGetDeviceProcAddr(_vulkanDevice, "vkGetDeviceQueue");
    }

    // Load command submission functions
    _vkQueueSubmit = (PFN_vkQueueSubmit)
        _vkGetDeviceProcAddr(_vulkanDevice, "vkQueueSubmit");
    _vkQueueWaitIdle = (VkResult (*)(VkQueue))
        _vkGetDeviceProcAddr(_vulkanDevice, "vkQueueWaitIdle");
    _vkEnumerateDeviceExtensionProperties = (PFN_vkEnumerateDeviceExtensionProperties)
        _vkGetInstanceProcAddr(_vulkanInstance, "vkEnumerateDeviceExtensionProperties");

    if (!_vkQueueSubmit || !_vkQueueWaitIdle) {
        WLOG(@"ThinFrontend: core-created device missing queue submit functions");
    }

    // Load fence functions (non-fatal)
    _vkCreateFence  = (PFN_vkCreateFence) _vkGetDeviceProcAddr(_vulkanDevice, "vkCreateFence");
    _vkDestroyFence = (PFN_vkDestroyFence)_vkGetDeviceProcAddr(_vulkanDevice, "vkDestroyFence");
    _vkWaitForFences = (PFN_vkWaitForFences)_vkGetDeviceProcAddr(_vulkanDevice, "vkWaitForFences");
    _vkResetFences  = (PFN_vkResetFences) _vkGetDeviceProcAddr(_vulkanDevice, "vkResetFences");

    if (_vkCreateFence && _vkDestroyFence && _vkWaitForFences && _vkResetFences) {
        VkFenceCreateInfo fenceCI = {
            .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .pNext = NULL,
            .flags = VK_FENCE_CREATE_SIGNALED_BIT,
        };
        _vulkanFrameIndex = 0;
        BOOL fencesOK = YES;
        for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
            VkResult fr = _vkCreateFence(_vulkanDevice, &fenceCI, NULL, &_vulkanFrameFences[i]);
            if (fr != VK_SUCCESS) {
                WLOG(@"ThinFrontend: vkCreateFence[%d] failed (result=%d)", i, fr);
                _vulkanFrameFences[i] = VK_NULL_HANDLE;
                fencesOK = NO;
                break;
            }
        }
        if (!fencesOK) {
            for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
                if (_vulkanFrameFences[i]) {
                    _vkDestroyFence(_vulkanDevice, _vulkanFrameFences[i], NULL);
                    _vulkanFrameFences[i] = VK_NULL_HANDLE;
                }
            }
        }
    } else {
        for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
            _vulkanFrameFences[i] = VK_NULL_HANDLE;
        }
    }

    _vkExportMetalObjectsEXT = (void (*)(VkDevice, void *))
        _vkGetDeviceProcAddr(_vulkanDevice, "vkExportMetalObjectsEXT");
    if (!_vkExportMetalObjectsEXT) {
        _vkExportMetalObjectsEXT = (void (*)(VkDevice, void *))
            _vkGetInstanceProcAddr(_vulkanInstance, "vkExportMetalObjectsEXT");
    }
    _vkGetMTLTextureMVK = (void (*)(VkImage, void **))
        _vkGetInstanceProcAddr(_vulkanInstance, "vkGetMTLTextureMVK");
    if (!_vkGetMTLTextureMVK) {
        _vkGetMTLTextureMVK = (void (*)(VkImage, void **))
            _vkGetDeviceProcAddr(_vulkanDevice, "vkGetMTLTextureMVK");
    }

    _vulkanExtMetalObjectsEnabled = (_vkExportMetalObjectsEXT != NULL);

    ILOG(@"ThinFrontend: core-created device ready (Metal interop: export=%p mvk=%p)",
         (void *)_vkExportMetalObjectsEXT, (void *)_vkGetMTLTextureMVK);
    return YES;
}

- (void)destroyVulkanDevice {
    if (!_vulkanDevice) return;

    // Drain the queue before tearing down fences.
    if (_vkQueueWaitIdle && _vulkanQueue) {
        _vkQueueWaitIdle(_vulkanQueue);
    }
    // Destroy triple-buffer frame fences (owned by the frontend regardless).
    if (_vkDestroyFence) {
        for (int i = 0; i < THIN_VULKAN_SYNC_SLOTS; i++) {
            if (_vulkanFrameFences[i]) {
                _vkDestroyFence(_vulkanDevice, _vulkanFrameFences[i], NULL);
                _vulkanFrameFences[i] = VK_NULL_HANDLE;
            }
        }
    }
    memset(_vulkanFrameFenceArmed, 0, sizeof(_vulkanFrameFenceArmed));
    _vulkanFrameIndex = 0;
    _vkCreateFence  = NULL;
    _vkDestroyFence = NULL;
    _vkWaitForFences = NULL;
    _vkResetFences  = NULL;

    if (_vulkanCoreOwnsDevice) {
        // Per libretro_vulkan.h: destroy_device is called before the
        // VkInstance is destroyed so the core can release its resources.
        // The core owns the VkDevice; we must NOT call vkDestroyDevice.
        if (_vulkanNegotiationInterface && _vulkanNegotiationInterface->destroy_device) {
            ILOG(@"ThinFrontend: calling core destroy_device");
            _vulkanNegotiationInterface->destroy_device();
        }
        ILOG(@"ThinFrontend: Vulkan device released (core-owned)");
    } else if (_vkDestroyDevice) {
        _vkDestroyDevice(_vulkanDevice, NULL);
        ILOG(@"ThinFrontend: Vulkan device destroyed (frontend-owned)");
    }

    _vulkanDevice = NULL;
    _vulkanQueue = NULL;
    _vulkanCoreOwnsDevice = NO;
}

- (void)getVulkanDeviceQueue {
    // When the core created the device, the queue is already set from
    // the retro_vulkan_context filled by create_device.
    if (_vulkanCoreOwnsDevice && _vulkanQueue) {
        ILOG(@"ThinFrontend: Vulkan queue already set by core (queue=%p)", (void *)_vulkanQueue);
        return;
    }
    if (_vulkanDevice && _vkGetDeviceQueue) {
        _vkGetDeviceQueue(_vulkanDevice, 0, 0, &_vulkanQueue);
        ILOG(@"ThinFrontend: Vulkan device queue obtained");
    }
}

- (void)resetVulkanRenderInterface {
    memset(&_vulkanRenderInterface, 0, sizeof(_vulkanRenderInterface));
}

- (void)refreshVulkanRenderInterface {
    [self resetVulkanRenderInterface];

    if (!_vulkanInstance || !_vulkanDevice || !_vulkanQueue ||
        !_vkGetInstanceProcAddr || !_vkGetDeviceProcAddr) {
        return;
    }

    _vulkanRenderInterface.interface_type = RETRO_HW_RENDER_INTERFACE_VULKAN;
    _vulkanRenderInterface.interface_version = RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION;
    _vulkanRenderInterface.handle = (__bridge void *)self;
    _vulkanRenderInterface.instance = _vulkanInstance;
    _vulkanRenderInterface.gpu = _vulkanPhysicalDevice;
    _vulkanRenderInterface.device = _vulkanDevice;
    _vulkanRenderInterface.get_device_proc_addr = thin_vulkan_get_device_proc_addr;
    _vulkanRenderInterface.get_instance_proc_addr = thin_vulkan_get_instance_proc_addr;
    _vulkanRenderInterface.queue = _vulkanQueue;
    _vulkanRenderInterface.queue_index = _vulkanQueueFamilyIndex;
    _vulkanRenderInterface.set_image = thin_vulkan_set_image;
    _vulkanRenderInterface.get_sync_index = thin_vulkan_get_sync_index;
    _vulkanRenderInterface.get_sync_index_mask = thin_vulkan_get_sync_index_mask;
    _vulkanRenderInterface.set_command_buffers = thin_vulkan_set_command_buffers;
    _vulkanRenderInterface.wait_sync_index = thin_vulkan_wait_sync_index;
    _vulkanRenderInterface.lock_queue = thin_vulkan_lock_queue;
    _vulkanRenderInterface.unlock_queue = thin_vulkan_unlock_queue;
    _vulkanRenderInterface.set_signal_semaphore = thin_vulkan_set_signal_semaphore;
}

// ---------------------------------------------------------------------------
// MARK: - Vulkan command submission
// ---------------------------------------------------------------------------

- (void)submitVulkanCommandBuffers:(const VkCommandBuffer *)cmdBufs count:(uint32_t)count {
    if (!_vkQueueSubmit || !_vulkanQueue || !_vulkanDevice || !cmdBufs || count == 0) return;

    // Per libretro_vulkan.h: when set_command_buffers is used, semaphores provided via
    // set_image MUST be ignored — the spec explicitly says they are not consumed in this
    // mode. Using them risks a deadlock if the core never signals them in cmd-buf mode.
    // Snapshot and clear the signal semaphore (per-frame) and discard any wait semaphores.
    os_unfair_lock_lock(&_vulkanQueueLock);
    VkSemaphore signalSem = _vulkanSignalSemaphore;
    _vulkanSignalSemaphore = VK_NULL_HANDLE;
    // Discard set_image semaphores — not valid in set_command_buffers mode.
    _vulkanWaitSemaphoreCount = 0;

    // Use the per-frame fence for this slot, resetting it right before submit so it
    // transitions SIGNALED→UNSIGNALED and will be re-signaled when the GPU finishes.
    // It is armed only if the submit succeeds (see _vulkanFrameFenceArmed).
    const uint32_t slot = _vulkanFrameIndex;
    BOOL slotBusy = NO;
    VkFence frameFence = thin_vulkan_prepare_frame_fence_locked(self, slot, &slotBusy);

    VkSubmitInfo submitInfo = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .pNext = NULL,
        .waitSemaphoreCount = 0,    // set_image semaphores ignored per libretro_vulkan.h
        .pWaitSemaphores = NULL,
        .pWaitDstStageMask = NULL,
        .commandBufferCount = count,
        .pCommandBuffers = cmdBufs,
        .signalSemaphoreCount = (signalSem != VK_NULL_HANDLE) ? 1u : 0u,
        .pSignalSemaphores = (signalSem != VK_NULL_HANDLE) ? &signalSem : NULL,
    };

    VkResult result = _vkQueueSubmit(_vulkanQueue, 1, &submitInfo, frameFence);
    static uint32_t _vkSubmitCount = 0;
    if (_vkSubmitCount < 5 || (_vkSubmitCount % 300 == 0)) {
        ILOG(@"[VK] vkQueueSubmit #%u result=%d cmdBufs=%u signalSem=%d fence=%p thread=%@",
             _vkSubmitCount, (int)result, count, (signalSem != VK_NULL_HANDLE),
             (void *)frameFence, [NSThread isMainThread] ? @"MAIN(!)" : @"emu");
    }
    _vkSubmitCount++;

    // Wait for GPU completion before extracting the MTLTexture.
    // Per-frame fence (preferred): waits only on this specific submission, leaving other
    // queue work unaffected.  Falls back to vkQueueWaitIdle when fences are unavailable.
    // The fence is left SIGNALED after the wait; wait_sync_index reads it at the start
    // of the next iteration of this slot to confirm the slot is free.
    // YES once the GPU is known to be done with the image (or there was no way to
    // check, as before); the frame is presented only then.
    // The fence wait stays under the lock, as before: it keeps set_image (which takes
    // the lock) from swapping _vulkanCurrentVkImage while we wait, so the image
    // notified below is the one this fence covers. The bounded timeout keeps it from
    // deadlocking.
    BOOL frameComplete = NO;
    if (result == VK_SUCCESS) {
        if (frameFence) {
            _vulkanFrameFenceArmed[slot] = YES;
            frameComplete = thin_vulkan_wait_frame_fence(_vulkanDevice, _vkWaitForFences, frameFence,
                                                         slot, "submitVulkanCommandBuffers");
        } else if (!slotBusy) {
            // No fences on this device: full-queue stall (needs the queue lock).
            if (_vkQueueWaitIdle) {
                _vkQueueWaitIdle(_vulkanQueue);
            }
            frameComplete = YES;
        }
    }

    // Advance the frame slot so the next frame uses the next buffer. This happens
    // even when the submit failed, so the core's get_sync_index stays in step; the
    // failed slot's fence stays disarmed and is never waited on.
    _vulkanFrameIndex = (slot + 1) % THIN_VULKAN_SYNC_SLOTS;
    os_unfair_lock_unlock(&_vulkanQueueLock);

    if (result != VK_SUCCESS) {
        // Decode the most common failure codes so the Console.app log line
        // tells us at a glance whether we hit DEVICE_LOST (page fault on a
        // previous submit), OUT_OF_DEVICE_MEMORY (VRAM exhaustion — likely
        // if a core sets an internal resolution larger than its heap
        // budget), or something more obscure. Numeric codes are from the
        // Vulkan spec (negative = error).
        const char *codeStr;
        switch ((int)result) {
            case  -4: codeStr = "VK_ERROR_DEVICE_LOST";          break;
            case  -2: codeStr = "VK_ERROR_OUT_OF_DEVICE_MEMORY"; break;
            case  -1: codeStr = "VK_ERROR_OUT_OF_HOST_MEMORY";   break;
            case -13: codeStr = "VK_ERROR_VALIDATION_FAILED";    break;
            default:  codeStr = "(see VkResult)";                break;
        }
        ELOG(@"ThinFrontend: vkQueueSubmit failed result=%d (%s) cmdBufCount=%u VkImage=%p — next core frame may crash on its own waitForFences",
             (int)result, codeStr, count, (void *)_vulkanCurrentVkImage);
        return;
    }

    // Notify the render delegate now that the GPU has finished and the VkImage is safe
    // to export. Some cores (e.g. libretro-test-vulkan) call set_image before
    // set_command_buffers, so notification is deferred until after queue submission.
    if (_vulkanHasCurrentImage) {
        _vulkanHasCurrentImage = NO;
        // A timed-out or skipped fence wait (already logged) drops the frame rather
        // than exporting an image the GPU may still be writing.
        if (frameComplete) {
            [self notifyRenderDelegateOfVulkanFrame:nil];
        }
    }
}

// ---------------------------------------------------------------------------
// MARK: - Vulkan → Metal interop
// ---------------------------------------------------------------------------

/// VK_STRUCTURE_TYPE values for VK_EXT_metal_objects (spec range 1000311xxx)
#define PV_VK_STYPE_EXPORT_METAL_OBJECTS_INFO_EXT  ((VkStructureType)1000311001)
#define PV_VK_STYPE_EXPORT_METAL_TEXTURE_INFO_EXT  ((VkStructureType)1000311006)
#define PV_VK_STYPE_EXPORT_METAL_IO_SURFACE_INFO_EXT ((VkStructureType)1000311008)
#define PV_VK_IMAGE_ASPECT_COLOR_BIT 1

/// Try to get the MTLTexture backing a MoltenVK VkImage.
/// Tries vkGetMTLTextureMVK (deprecated, universal) first, then vkExportMetalObjectsEXT.
/// Returns nil if neither path works.
- (nullable id<MTLTexture>)getMTLTextureForVkImage:(VkImage)vkImage {
    if (vkImage == VK_NULL_HANDLE) return nil;

    // --- Path 1: vkGetMTLTextureMVK (deprecated MVK extension, works on all MoltenVK versions) ---
    if (_vkGetMTLTextureMVK) {
        void *rawTexture = NULL;
        _vkGetMTLTextureMVK(vkImage, &rawTexture);
        if (rawTexture) {
            return (__bridge id<MTLTexture>)rawTexture;
        }
        WLOG(@"ThinFrontend: vkGetMTLTextureMVK returned NULL for VkImage=%p", (void *)vkImage);
    }

    // --- Path 2: vkExportMetalObjectsEXT (VK_EXT_metal_objects, MoltenVK >= 1.2) ---
    // Only valid when the extension was explicitly enabled at device creation time.
    // Uses raw structs because our bundled vulkan.h (v17) predates this extension.
    if (_vkExportMetalObjectsEXT && _vulkanDevice && _vulkanExtMetalObjectsEnabled) {
        // VkExportMetalTextureInfoEXT chained in pNext of VkExportMetalObjectsInfoEXT.
        // Use void* for the mtlTexture field to avoid ARC interference with an ObjC
        // object embedded inside a C struct — __unsafe_unretained in structs can lead
        // to use-after-free if the object is autoreleased before we return it.
        struct {
            VkStructureType  sType;
            const void      *pNext;
            VkImage          image;
            VkImageView      imageView;
            VkBufferView     bufferView;
            uint32_t         plane;     // VkImageAspectFlagBits
            void            *mtlTexturePtr;  // void* to keep ARC out of the struct
        } texInfo = {
            .sType         = PV_VK_STYPE_EXPORT_METAL_TEXTURE_INFO_EXT,
            .pNext         = NULL,
            .image         = vkImage,
            .imageView     = VK_NULL_HANDLE,
            .bufferView    = VK_NULL_HANDLE,
            .plane         = PV_VK_IMAGE_ASPECT_COLOR_BIT,
            .mtlTexturePtr = NULL,
        };
        struct {
            VkStructureType  sType;
            const void      *pNext;
        } exportInfo = {
            .sType = PV_VK_STYPE_EXPORT_METAL_OBJECTS_INFO_EXT,
            .pNext = &texInfo,
        };
        _vkExportMetalObjectsEXT(_vulkanDevice, &exportInfo);
        if (texInfo.mtlTexturePtr) {
            return (__bridge id<MTLTexture>)texInfo.mtlTexturePtr;
        }
    }

    WLOG(@"ThinFrontend: getMTLTextureForVkImage — no interop path available (mvk=%p export=%p image=%p)",
         (void *)_vkGetMTLTextureMVK, (void *)_vkExportMetalObjectsEXT, (void *)vkImage);
    return nil;
}

/// Called from submitVulkanCommandBuffers (normal Vulkan path) and _thinVideoRefresh
/// (async-compute path). Extracts the MTLTexture from the VkImage and notifies the
/// render delegate so it can blit the frame to the display.
- (void)notifyRenderDelegateOfVulkanFrame:(const struct retro_vulkan_image *)image {
    (void)image; // VkImage is already stored in _vulkanCurrentVkImage
    DLOG(@"ThinFrontend: notifyRenderDelegateOfVulkanFrame ENTER image=%p stored=%p",
         (void *)(image ? image->create_info.image : VK_NULL_HANDLE),
         (void *)_vulkanCurrentVkImage);
    id<MTLTexture> mtlTexture = [self getMTLTextureForVkImage:_vulkanCurrentVkImage];
    if (!mtlTexture) {
        WLOG(@"ThinFrontend: notifyRenderDelegateOfVulkanFrame — no MTLTexture (image=%p)", (void *)_vulkanCurrentVkImage);
        return;
    }
    // Defensive validation: see the matching block in metal.m::_drawCoreHW.
    // flycast's lr context defers attachment deletion across an extent
    // change and immediately creates a new attachment at the new size.
    // For one frame the freshly-bound MTLTexture can come back with
    // 0×0 dims or a pixel format the renderer can't sample — drawing
    // into it crashes the GPU. Skip the frame and let the core
    // re-present next time with a settled texture.
    if ([mtlTexture width] == 0 || [mtlTexture height] == 0) {
        WLOG(@"ThinFrontend: skipping Vulkan frame — MTLTexture has zero dimension (%lux%lu, image=%p)",
             (unsigned long)[mtlTexture width], (unsigned long)[mtlTexture height],
             (void *)_vulkanCurrentVkImage);
        return;
    }
    const MTLPixelFormat _vkFmt = [mtlTexture pixelFormat];
    const BOOL _vkFmtOK = (_vkFmt == MTLPixelFormatRGBA8Unorm ||
                           _vkFmt == MTLPixelFormatBGRA8Unorm ||
                           _vkFmt == MTLPixelFormatRGBA8Unorm_sRGB ||
                           _vkFmt == MTLPixelFormatBGRA8Unorm_sRGB);
    if (!_vkFmtOK) {
        WLOG(@"ThinFrontend: skipping Vulkan frame — MTLTexture unsupported pixelFormat=%lu (image=%p)",
             (unsigned long)_vkFmt, (void *)_vulkanCurrentVkImage);
        return;
    }
    // Track dimension transitions across frames so a resolution change is
    // visible in the log as a single line, not buried in the 5-frame /
    // every-300-frame sampling below.
    static NSUInteger _lastNotifyW = 0, _lastNotifyH = 0;
    NSUInteger curW = (NSUInteger)[mtlTexture width];
    NSUInteger curH = (NSUInteger)[mtlTexture height];
    if (curW != _lastNotifyW || curH != _lastNotifyH) {
        DLOG(@"ThinFrontend: Vulkan frame dimensions CHANGED %lux%lu → %lux%lu (VkImage=%p)",
             (unsigned long)_lastNotifyW, (unsigned long)_lastNotifyH,
             (unsigned long)curW, (unsigned long)curH,
             (void *)_vulkanCurrentVkImage);
        _lastNotifyW = curW;
        _lastNotifyH = curH;
    }
    static uint32_t _vkFrameNotifyCount = 0;
    if (_vkFrameNotifyCount < 5 || (_vkFrameNotifyCount % 300 == 0)) {
        ILOG(@"ThinFrontend: Vulkan frame #%u %lux%lu fmt=%lu VkImage=%p delegate=%p",
             _vkFrameNotifyCount,
             (unsigned long)[mtlTexture width], (unsigned long)[mtlTexture height],
             (unsigned long)[mtlTexture pixelFormat], (void *)_vulkanCurrentVkImage,
             (__bridge void *)self.renderDelegate);
    }
    _vkFrameNotifyCount++;

    id renderDelegate = self.renderDelegate;

    // Hand off the VkImage-backed MTLTexture to the Metal presenter.
    //
    // This method runs on the EMULATION thread (inside retro_run →
    // video_refresh), while the presenter's draw(in:) runs on the MAIN/UI
    // thread. The VkImage we just exported is the core's *live* image — the
    // core may recycle/realloc it on its very next frame. If the main thread
    // samples it while the core overwrites it, we get a GPU use-after-free
    // (the crash mode for Beetle PSX HW / PPSSPP).
    //
    // Preferred path: didRenderVulkanFrameWithMTLTexture: copies the live
    // VkImage into a presenter-owned private texture on THIS (emu) thread and
    // blocks on GPU completion before returning — so by the time we yield back
    // to the core, the read of the VkImage is done and the core may recycle it
    // freely. This mirrors the OpenGL didRenderFrameOnAlternateThread handshake.
    if ([renderDelegate conformsToProtocol:@protocol(PVRenderDelegateMetal)]
        && [renderDelegate respondsToSelector:@selector(didRenderVulkanFrameWithMTLTexture:)]) {
        static uint32_t _vkHandoffCount = 0;
        if (_vkHandoffCount < 5 || (_vkHandoffCount % 300 == 0)) {
            ILOG(@"[VK] handoff (copy) frame #%u tex=%p %lux%lu fmt=%lu thread=%@",
                 _vkHandoffCount, (__bridge void *)mtlTexture,
                 (unsigned long)[mtlTexture width], (unsigned long)[mtlTexture height],
                 (unsigned long)[mtlTexture pixelFormat],
                 [NSThread isMainThread] ? @"MAIN(!)" : @"emu");
        }
        _vkHandoffCount++;
        [(id<PVRenderDelegateMetal>)renderDelegate didRenderVulkanFrameWithMTLTexture:mtlTexture];
        return;
    }

    // Legacy fallback: zero-copy direct handoff. Only safe for cores that do
    // not recycle their VkImage between frames; retained for back-compat.
    if ([renderDelegate conformsToProtocol:@protocol(PVRenderDelegateMetal)]
        && [renderDelegate respondsToSelector:@selector(didRenderFrameWithMTLTexture:)]) {
        WLOG(@"[VK] handoff (legacy zero-copy) — presenter lacks didRenderVulkanFrameWithMTLTexture:; VkImage recycle race possible");
        [(id<PVRenderDelegateMetal>)renderDelegate didRenderFrameWithMTLTexture:mtlTexture];
        return;
    }
    WLOG(@"ThinFrontend: renderDelegate %@ does not conform to PVRenderDelegateMetal", renderDelegate);

    // Fallback: try IOSurface path if the texture has IOSurface backing.
    // iosurface returns an IOSurfaceRef (a CF type), not an ObjC object — no bridge cast.
#if __has_include(<IOSurface/IOSurface.h>)
    IOSurfaceRef surface = [mtlTexture iosurface];
    if (surface && [renderDelegate conformsToProtocol:@protocol(PVRenderDelegateIOSurface)]) {
        DLOG(@"ThinFrontend: Vulkan frame via IOSurface fallback path");
        // Nothing to do — the IOSurface is shared; the Metal presenter reads it on next draw.
    }
#endif // __has_include(<IOSurface/IOSurface.h>)
}

#endif // HAVE_VULKAN

- (void)teardownHardwareContext {
#if TARGET_OS_MACCATALYST
    if (_playGL.active()) _playGL.makeCurrent();
#endif
    if (_hwRenderCallback.context_destroy) {
        _hwRenderCallback.context_destroy();
    }
#if TARGET_OS_MACCATALYST
    _playGL.close();
#endif

#if HAVE_VULKAN
    if (_hwRenderCallback.context_type == RETRO_HW_CONTEXT_VULKAN) {
        [self destroyVulkanContext];
        _hwRenderRequested = NO;
        _vulkanSignalSemaphore = VK_NULL_HANDLE;
        _vulkanPendingCmdBufCount = 0;
        _vulkanHasCurrentImage = NO;
        _vulkanCurrentVkImage = VK_NULL_HANDLE;
        _vulkanWaitSemaphoreCount = 0;
        _vulkanExtMetalObjectsEnabled = NO;
        _vulkanNegotiationInterface = NULL;
        _vulkanCoreOwnsDevice = NO;
        _vulkanContextDeferred = NO;
        _vulkanQueueFamilyIndex = 0;
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
        _renderDelegateStarted = NO;
#endif
        memset(&_hwRenderCallback, 0, sizeof(_hwRenderCallback));
        return;
    }
#endif

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    if (_glContext) {
        [EAGLContext setCurrentContext:_glContext];
        if (_emuFBO)      { glDeleteFramebuffers(1, &_emuFBO);   _emuFBO = 0; }
        if (_emuColorTex) { glDeleteTextures(1, &_emuColorTex);  _emuColorTex = 0; }
        if (_emuDepthRB)  { glDeleteRenderbuffers(1, &_emuDepthRB); _emuDepthRB = 0; }
        [EAGLContext setCurrentContext:nil];
    }
    if (_ioSurface) { CFRelease(_ioSurface); _ioSurface = NULL; }
    _glContext      = nil;
    _glShareContext = nil;
    // Per-render-thread GL objects (threaded cores only). The FBO was created on
    // the core's render thread's context (_coreThreadGLContext); that thread has
    // exited by now and we can't safely make its context current here to glDelete
    // the FBO name. Releasing the EAGLContext (ARC) tears down the sharegroup
    // reference; the orphaned FBO name is reclaimed when the sharegroup is freed.
    // Just reset our tracking state so the next session rebuilds cleanly.
    _coreThreadFBO = 0;
    _coreThreadFBOColorTex = 0;
    _coreThreadGLContext = nil;
    _coreOwnsRenderThread = NO;
    _emuThreadHandleValid = NO;
    _renderDelegateStarted = NO;
    _fboWidth  = 0;
    _fboHeight = 0;
    _hwFBONeedsRebuild = NO;
#endif
    _hwRenderRequested = NO;
    _lastRenderedWidth  = 0;
    _lastRenderedHeight = 0;
    memset(&_hwRenderCallback, 0, sizeof(_hwRenderCallback));
}

// ---------------------------------------------------------------------------
// MARK: - Probe utility
// ---------------------------------------------------------------------------

+ (nullable NSDictionary<NSString *, id> *)probeCoreDylibAtPath:(NSString *)corePath {
    void *handle = dlopen(corePath.UTF8String, RTLD_LOCAL | RTLD_LAZY);
    if (!handle) return nil;

    typedef void (*GetSystemInfoFn)(struct retro_system_info *);
    GetSystemInfoFn getInfo = (GetSystemInfoFn)dlsym(handle, "retro_get_system_info");
    if (!getInfo) {
        dlclose(handle);
        return nil;
    }

    struct retro_system_info info = {0};
    getInfo(&info);

    NSDictionary *result = @{
        @"library_name":     info.library_name     ? @(info.library_name)     : @"",
        @"library_version":  info.library_version  ? @(info.library_version)  : @"",
        @"valid_extensions": info.valid_extensions ? @(info.valid_extensions) : @"",
        @"need_fullpath":    @(info.need_fullpath),
        @"block_extract":    @(info.block_extract),
    };

    dlclose(handle);
    return result;
}

// ---------------------------------------------------------------------------
// MARK: - RetroAchievements (rc_client) integration
// ---------------------------------------------------------------------------
//
// Mirrors the Stella bridge integration (Cores/Stella/Sources/PVStellaBridge/
// PVStellaBridge.mm:52-163, 703-706, 831-889) so the thin libretro wrapper
// drives rcheevos identically to a native PV core.
//
// Memory access goes through the public `memoryDataForID:size:` accessor
// instead of the static `retro_get_memory_data` symbol, because each thin
// frontend instance owns its own `_sym` table from a dlopen'd core dylib.
//
// Login flow: cached `ra_username` / `ra_session_token` from NSUserDefaults.
// (Same keys used by PVCheevos.AccountStore — keeps a single source of
// truth across the rest of the app.)

#if HAVE_RCHEEVOS

#pragma mark rcheevos C callbacks

/// rc_client internal log message → CocoaLumberjack bridge. Lets the tester's
/// log show the librcheevos diagnostic stream (especially "achievement N
/// already unlocked" + load_game errors) which is otherwise invisible.
static void pvthin_rcheevos_log_message(const char *message, const rc_client_t * __unused client) {
    if (!message) { return; }
    ILOG(@"[CHEEVOS-DIAG] rc_client: %s", message);
}

/// rc_client memory read trampoline.
/// Resolves each requested byte through the libretro memory-map descriptors
/// registered via `RETRO_ENVIRONMENT_SET_MEMORY_MAPS` (env 36) when available,
/// falling back to a flat read against `RETRO_MEMORY_SYSTEM_RAM` for cores
/// that never publish a memory map. Reads after `retro_unload_game` (during
/// teardown) return the documented 0xFF fill, matching the contract of
/// `rc_client_read_memory_func_t`.
// Bridge pointer valid ONLY for the synchronous duration of a
// rc_libretro_memory_init() call (get_core_memory_info is invoked inline).
static __weak PVThinLibretroFrontend *s_rcInitBridge = nil;

/// rcheevos callback: hand it a core memory block by RETRO_MEMORY_* id so it can
/// build flat regions for memory the retro_memory_map descriptors don't cover.
static void pvthin_rcheevos_get_core_memory(uint32_t id, rc_libretro_core_memory_info_t *info) {
    info->data = NULL;
    info->size = 0;
    PVThinLibretroFrontend *b = s_rcInitBridge;
    if (!b) { return; }
    size_t sz = 0;
    void *p = [b memoryDataForID:(unsigned)id size:&sz];
    info->data = (uint8_t *)p;
    info->size = sz;
}

static uint32_t pvthin_rcheevos_read_memory(uint32_t address, uint8_t *buffer,
                                            uint32_t num_bytes, rc_client_t *client) {
    PVThinLibretroFrontend *bridge = (__bridge PVThinLibretroFrontend *)rc_client_get_userdata(client);
    if (!bridge || num_bytes == 0) {
        // No bridge / zero-length probe — rcheevos treats this as failure.
        return 0;
    }
    // Return the count of bytes actually backed by a real memory region.
    // 0 means rcheevos must not interpret the buffer as game state — the
    // prior implementation returned num_bytes unconditionally and let the
    // 0xFF sentinel leak in as "valid" game memory (cheevos audit B.1).
    return [bridge _pvthin_readMemoryAt:address into:buffer length:num_bytes];
}

/// rc_client HTTP server-call trampoline. NSURLSession completes off-thread —
/// rcheevos requires the callback to fire before this function returns or in a
/// later run-loop tick, both of which `dataTaskWithRequest:completionHandler:`
/// satisfies.
static void pvthin_rcheevos_server_call(const rc_api_request_t *request,
                                        rc_client_server_callback_t callback,
                                        void *callback_data,
                                        rc_client_t * __unused client) {
    if (!request || !request->url) {
        rc_api_server_response_t empty = {};
        empty.http_status_code = 0;
        callback(&empty, callback_data);
        return;
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:request->url]];
    if (!url) {
        rc_api_server_response_t empty = {};
        empty.http_status_code = 400;
        callback(&empty, callback_data);
        return;
    }
    NSMutableURLRequest *urlReq = [NSMutableURLRequest requestWithURL:url];
    urlReq.timeoutInterval = 30.0;
    const char *postData = request->post_data;
    if (postData && *postData) {
        urlReq.HTTPMethod = @"POST";
        urlReq.HTTPBody = [NSData dataWithBytes:postData length:strlen(postData)];
        [urlReq setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    } else {
        urlReq.HTTPMethod = @"GET";
    }
    [urlReq setValue:@"Provenance/ThinLibretro" forHTTPHeaderField:@"User-Agent"];
    // [CHEEVOS-DIAG] Strip the user/token query args so we don't leak the
    // session token into the log. RA URLs look like
    //   https://retroachievements.org/dorequest.php?r=awardachievement&u=…&t=…&a=12345&h=1
    NSString *fullURL = url.absoluteString;
    NSString *safeURL = fullURL;
    NSRange tokenRange = [fullURL rangeOfString:@"&t="];
    if (tokenRange.location != NSNotFound) {
        NSUInteger tokenEnd = fullURL.length;
        NSRange ampAfterToken = [fullURL rangeOfString:@"&"
                                               options:0
                                                 range:NSMakeRange(NSMaxRange(tokenRange), fullURL.length - NSMaxRange(tokenRange))];
        if (ampAfterToken.location != NSNotFound) { tokenEnd = ampAfterToken.location; }
        safeURL = [NSString stringWithFormat:@"%@&t=…%@",
                   [fullURL substringToIndex:tokenRange.location],
                   [fullURL substringFromIndex:tokenEnd]];
    }
    ILOG(@"[CHEEVOS-DIAG] rcheevos HTTP → %@", safeURL);
    [[[NSURLSession sharedSession] dataTaskWithRequest:urlReq
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            rc_api_server_response_t resp = {};
            NSInteger code = 0;
            if (data && !error) {
                resp.body             = (const char *)data.bytes;
                resp.body_length      = (uint32_t)data.length;
                code = [(NSHTTPURLResponse *)response statusCode];
                resp.http_status_code = (int)code;
            } else {
                resp.http_status_code = 0;
            }
            // Log status + first 200 chars of body so we can spot
            // RA server-side rejections (Success=false { Error: "..." }).
            NSString *bodyPreview = @"";
            if (data && data.length > 0) {
                NSString *full = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
                bodyPreview = full.length > 200 ? [full substringToIndex:200] : full;
            }
            if (error) {
                WLOG(@"[CHEEVOS-DIAG] rcheevos HTTP ← network error: %@", error.localizedDescription);
            } else {
                ILOG(@"[CHEEVOS-DIAG] rcheevos HTTP ← %ld %@", (long)code, bodyPreview);
            }
            callback(&resp, callback_data);
        }] resume];
}

/// Build the full RetroAchievements badge URL for a `rc_client_achievement_t`.
/// Returns nil when `badge_name` is empty.
static NSURL * _Nullable pvthin_rcheevos_badge_url(const rc_client_achievement_t *ach) {
    if (!ach || !ach->badge_name || ach->badge_name[0] == '\0') { return nil; }
    NSString *name = @(ach->badge_name);
    return [NSURL URLWithString:
        [NSString stringWithFormat:@"https://media.retroachievements.org/Badge/%@.png", name]];
}

/// rc_client event handler — fans out to the public block properties on the
/// frontend so the Swift core can convert them into `RetroAchievementsOSDDelegate`
/// calls.
static void pvthin_rcheevos_event_handler(const rc_client_event_t *event, rc_client_t *client) {
    PVThinLibretroFrontend *bridge = (__bridge PVThinLibretroFrontend *)rc_client_get_userdata(client);
    if (!bridge) { return; }

    switch (event->type) {
        case RC_CLIENT_EVENT_ACHIEVEMENT_TRIGGERED: {
            const rc_client_achievement_t *ach = event->achievement;
            if (!ach) { break; }
            NSString *title = ach->title ? @(ach->title) : @"";
            NSString *desc  = ach->description ? @(ach->description) : @"";
            NSURL *badge = pvthin_rcheevos_badge_url(ach);
            BOOL hardcore = (BOOL)rc_client_get_hardcore_enabled(client);
            ILOG(@"[CHEEVOS-DIAG] TRIGGERED id=%u points=%u hardcore=%d title=%@",
                 ach->id, ach->points, (int)hardcore, title);
            // Snapshots the block under `_cheevosBlockLock` (or queues the unlock
            // when the OSD wiring isn't in place yet — early-boot trigger; replayed
            // by the setter, audit F.1) and invokes it OUTSIDE the lock.
            [bridge _pvthin_deliverOrEnqueueUnlockWithID:ach->id
                                                   title:title
                                                    desc:desc
                                                  points:ach->points
                                                badgeURL:badge
                                                hardcore:hardcore];
            break;
        }
        case RC_CLIENT_EVENT_ACHIEVEMENT_PROGRESS_INDICATOR_SHOW: {
            const rc_client_achievement_t *ach = event->achievement;
            auto progressBlock = bridge.achievementProgressBlock;
            if (!ach || !progressBlock) { break; }
            NSString *title = ach->title ? @(ach->title) : @"";
            NSString *progress = ach->measured_progress ? @(ach->measured_progress) : @"";
            progressBlock(ach->id, title, progress);
            break;
        }
        case RC_CLIENT_EVENT_LEADERBOARD_STARTED: {
            const rc_client_leaderboard_t *lb = event->leaderboard;
            auto startedBlock = bridge.leaderboardStartedBlock;
            if (!lb || !startedBlock) { break; }
            NSString *title = lb->title ? @(lb->title) : @"";
            NSString *desc  = lb->description ? @(lb->description) : @"";
            NSString *score = lb->tracker_value ? @(lb->tracker_value) : @"";
            startedBlock(lb->id, title, desc, score);
            break;
        }
        case RC_CLIENT_EVENT_LEADERBOARD_FAILED: {
            auto failedBlock = bridge.leaderboardFailedBlock;
            if (!event->leaderboard || !failedBlock) { break; }
            failedBlock(event->leaderboard->id);
            break;
        }
        case RC_CLIENT_EVENT_LEADERBOARD_SUBMITTED: {
            const rc_client_leaderboard_t *lb = event->leaderboard;
            auto submittedBlock = bridge.leaderboardSubmittedBlock;
            if (!lb || !submittedBlock) { break; }
            NSString *title = lb->title ? @(lb->title) : @"";
            NSString *desc  = lb->description ? @(lb->description) : @"";
            NSString *score = lb->tracker_value ? @(lb->tracker_value) : @"";
            submittedBlock(lb->id, title, desc, score);
            break;
        }
        default:
            break;
    }
}

#pragma mark rcheevos load/login context

typedef struct pvthin_rcheevos_load_ctx {
    void *bridge;        // __bridge_retained PVThinLibretroFrontend *
    void *completion;    // __bridge_retained void(^)(BOOL)
} pvthin_rcheevos_load_ctx_t;

static void pvthin_rcheevos_load_callback(int result, const char *error_message,
                                          rc_client_t *client, void *userdata) {
    pvthin_rcheevos_load_ctx_t *ctx = (pvthin_rcheevos_load_ctx_t *)userdata;
    PVThinLibretroFrontend *bridge = (__bridge_transfer PVThinLibretroFrontend *)ctx->bridge;
    void (^completion)(BOOL) = (__bridge_transfer void (^)(BOOL))ctx->completion;
    ctx->completion = NULL;
    free(ctx);

    BOOL success = (result == RC_OK);
    if (success) {
        const rc_client_game_t *game = rc_client_get_game_info(client);
        uint32_t gameID = game ? game->id : 0;
        // Build the flat<->bus rc_libretro memory map for this console so rc_client's
        // FLAT reads resolve correctly (replaces the legacy bus-address walk).
        [bridge _pvthin_buildRcheevosMemoryRegionsForConsole:(game ? game->console_id : 0)];
        rc_client_user_game_summary_t summary = {};
        rc_client_get_user_game_summary(client, &summary);
        ILOG(@"[CHEEVOS-DIAG] load_game SUCCESS gameID=%u core=%u/%u unlocked(soft=%u/hard=%u)",
             gameID,
             summary.num_core_achievements,
             summary.num_core_achievements + summary.num_unofficial_achievements,
             summary.num_unlocked_achievements,
             summary.num_unlocked_achievements);
    } else {
        WLOG(@"[CHEEVOS-DIAG] load_game FAILED (%d): %s", result, error_message ?: "<no message>");
        // Surface the failure to UI so the user sees a toast instead of
        // silent "cheevos not tracking" (audit Section J.1). The Swift
        // wrapper bridges this into RetroAchievementsOSDDelegate.
        if (auto failedBlock = bridge.sessionLoadFailedBlock) {
            NSString *msg = error_message ? @(error_message) : nil;
            failedBlock((int32_t)result, msg);
        }
    }
    [bridge _pvthin_setAchievementsActive:success];
    if (completion) { completion(success); }
}

typedef struct pvthin_rcheevos_login_ctx {
    void *bridge;     // __bridge_retained PVThinLibretroFrontend *
    void *gameHash;   // __bridge_retained NSString *
    void *completion; // __bridge_retained void(^)(BOOL)
} pvthin_rcheevos_login_ctx_t;

static void pvthin_rcheevos_login_callback(int result, const char *error_message,
                                           rc_client_t *client, void *userdata) {
    pvthin_rcheevos_login_ctx_t *lCtx = (pvthin_rcheevos_login_ctx_t *)userdata;
    PVThinLibretroFrontend *bridge = (__bridge_transfer PVThinLibretroFrontend *)lCtx->bridge;
    NSString *hash               = (__bridge_transfer NSString *)lCtx->gameHash;
    void (^completion)(BOOL)     = (__bridge_transfer void (^)(BOOL))lCtx->completion;
    lCtx->completion = NULL;
    free(lCtx);

    if (result != RC_OK) {
        WLOG(@"ThinFrontend: rcheevos login failed (%d): %s", result, error_message ?: "<no message>");
        // Surface login failures to UI alongside load failures — both block
        // the session from starting, both were previously silent. The user
        // sees one categorised toast either way (audit Section J.1).
        if (auto failedBlock = bridge.sessionLoadFailedBlock) {
            NSString *msg = error_message ? @(error_message) : nil;
            failedBlock((int32_t)result, msg);
        }
        [bridge _pvthin_setAchievementsActive:NO];
        if (completion) { completion(NO); }
        return;
    }

    pvthin_rcheevos_load_ctx_t *loadCtx =
        (pvthin_rcheevos_load_ctx_t *)malloc(sizeof(pvthin_rcheevos_load_ctx_t));
    if (!loadCtx) {
        [bridge _pvthin_setAchievementsActive:NO];
        if (completion) { completion(NO); }
        return;
    }
    loadCtx->bridge     = (__bridge_retained void *)bridge;
    loadCtx->completion = completion ? (__bridge_retained void *)[completion copy] : NULL;
    rc_client_begin_load_game(client, hash.UTF8String, pvthin_rcheevos_load_callback, loadCtx);
}

#endif // HAVE_RCHEEVOS

#pragma mark Public methods

- (BOOL)achievementsActive {
    return _rcAchievementsActive.load();
}

- (void)_pvthin_buildRcheevosMemoryRegionsForConsole:(uint32_t)consoleID {
#if HAVE_RCHEEVOS
    _rcMemoryRegionsReady.store(false);
    rc_libretro_memory_destroy(&_rcLibretroRegions);
    struct retro_memory_map mmap;
    mmap.descriptors = _memoryMapDescriptors;
    mmap.num_descriptors = _memoryMapCount;
    s_rcInitBridge = self;
    int ok = rc_libretro_memory_init(&_rcLibretroRegions, &mmap,
                                     pvthin_rcheevos_get_core_memory, consoleID);
    s_rcInitBridge = nil;
    if (ok && _rcLibretroRegions.count > 0) {
        _rcMemoryRegionsReady.store(true);
        ILOG(@"[CHEEVOS-DIAG] rc_libretro_memory_init OK console=%u regions=%u", consoleID, _rcLibretroRegions.count);
    } else {
        ILOG(@"[CHEEVOS-DIAG] rc_libretro init produced no regions (console=%u) — using legacy walk", consoleID);
    }
#endif
}

- (void)_pvthin_setAchievementsActive:(BOOL)active {
    _rcAchievementsActive.store((bool)active);
#if HAVE_RCHEEVOS
    if (!active) {
        _rcMemoryRegionsReady.store(false);
        rc_libretro_memory_destroy(&_rcLibretroRegions);
    }
#endif
}

- (uint32_t)_pvthin_readMemoryAt:(uint32_t)address
                            into:(uint8_t *)buffer
                          length:(uint32_t)length {
    if (!buffer || length == 0) { return 0; }

#if HAVE_RCHEEVOS
    // Preferred path: rc_libretro builds a correct FLAT->pointer map from the core's
    // retro_memory_map + the console's rcheevos region table, so rc_client's FLAT
    // addresses resolve correctly for multi-region consoles (SNES/Genesis/Saturn/GBA).
    // Falls back to the legacy descriptor walk below when the map wasn't built.
    if (_rcMemoryRegionsReady.load()) {
        memset(buffer, 0xFF, length);
        return rc_libretro_memory_read(&_rcLibretroRegions, address, buffer, length);
    }
#endif

    // Track per-byte whether a real region serviced the read. Bytes that
    // remain unserviced get the documented 0xFF sentinel — but we ONLY
    // report success for bytes actually backed by core memory. Returning
    // num_bytes unconditionally (the old behaviour) caused rcheevos to
    // evaluate achievements against the 0xFF fill when no region matched,
    // triggering false unlocks (cheevos audit Section B.1).
    // Heap-allocate the per-byte service bitmap so we don't blow the
    // emu-thread stack on large achievement memcheck reads.
    uint8_t *serviced = (uint8_t *)calloc(length, sizeof(uint8_t));
    if (!serviced) { return 0; }
    memset(buffer, 0xFF, length);

    // Fast path: walk the libretro memory-map descriptors if the core
    // published any. This is what RA's reference frontend uses and is the
    // only way achievements work on systems whose rcheevos address space
    // doesn't start at 0 (SNES WRAM at 0x7E0000, Genesis work-RAM at
    // 0xFF0000, Saturn LWRAM/HWRAM at 0x00200000/0x06000000, …).
    BOOL servicedAnyFromDescriptors = NO;
    if (_memoryMapDescriptors && _memoryMapCount > 0) {
        for (uint32_t i = 0; i < length; ++i) {
            uint64_t addr = (uint64_t)address + i;
            for (unsigned d = 0; d < _memoryMapCount; ++d) {
                const struct retro_memory_descriptor *desc = &_memoryMapDescriptors[d];
                if (!desc->ptr || desc->len == 0) { continue; }
                uint64_t start = (uint64_t)desc->start;
                uint64_t len   = (uint64_t)desc->len;
                if (desc->select != 0) {
                    // Mask-based addressing: (addr & select) must equal (start & select).
                    if ((addr & (uint64_t)desc->select) != (start & (uint64_t)desc->select)) {
                        continue;
                    }
                    uint64_t masked = addr & ~(uint64_t)desc->disconnect;
                    if (masked < start) { continue; }
                    uint64_t physical = (masked - start) + (uint64_t)desc->offset;
                    if (physical >= len) { continue; }
                    buffer[i] = ((uint8_t *)desc->ptr)[physical];
                    serviced[i] = YES;
                    servicedAnyFromDescriptors = YES;
                    break;
                } else {
                    // Simple [start, start + len) range.
                    if (addr < start || addr >= start + len) { continue; }
                    uint64_t physical = (addr - start) + (uint64_t)desc->offset;
                    buffer[i] = ((uint8_t *)desc->ptr)[physical];
                    serviced[i] = YES;
                    servicedAnyFromDescriptors = YES;
                    break;
                }
            }
        }
    }

    // Fallback for cores that don't publish a memory map (or whose descriptors
    // didn't cover this request). Treat `address` as a flat offset into
    // SYSTEM_RAM. This matches the legacy behaviour and works for the systems
    // where rcheevos uses a zero-based address space (NES, PSX MainRAM, etc.).
    // Apply only to bytes the descriptor walk left unserviced — preserves
    // the precedence where a published descriptor wins for the bytes it owns.
    if (!servicedAnyFromDescriptors) {
        size_t ramSize = 0;
        uint8_t *ram = (uint8_t *)[self memoryDataForID:RETRO_MEMORY_SYSTEM_RAM size:&ramSize];
        if (ram && ramSize > 0) {
            for (uint32_t i = 0; i < length; ++i) {
                if (serviced[i]) { continue; }
                uint64_t addr = (uint64_t)address + i;
                if (addr < (uint64_t)ramSize) {
                    buffer[i] = ram[addr];
                    serviced[i] = YES;
                }
            }
        }
    }

    uint32_t servicedCount = 0;
    for (uint32_t i = 0; i < length; ++i) {
        if (serviced[i]) { ++servicedCount; }
    }
    free(serviced);
    return servicedCount;
}

- (void)tickAchievements {
#if HAVE_RCHEEVOS
    if (_rcClient && _rcAchievementsActive.load()) {
        rc_client_do_frame(_rcClient);
    }
#endif
}

- (void)setHardcoreEnabled:(BOOL)hardcore {
#if HAVE_RCHEEVOS
    _rcHardcore = hardcore;
    if (_rcClient) {
        rc_client_set_hardcore_enabled(_rcClient, hardcore ? 1 : 0);
        ILOG(@"[CHEEVOS-DIAG] ThinFrontend: hardcore=%d (live update)", (int)hardcore);
    }
#endif
}

#pragma mark - Pending-unlock queue (cheevos audit F.1)

- (void)_pvthin_deliverOrEnqueueUnlockWithID:(uint32_t)achievementID
                                      title:(NSString *)title
                                       desc:(NSString *)desc
                                     points:(uint32_t)points
                                   badgeURL:(nullable NSURL *)badgeURL
                                   hardcore:(BOOL)hardcore {
    // Runs on the emulation thread, inside the loop's `@synchronized(self)`.
    // `_cheevosBlockLock` is a separate lock, so the main thread wiring the block
    // never has to wait on the emulation loop (0x8BADF00D in 3.4.0 / Saturn).
    void (^block)(uint32_t, NSString *, NSString *, uint32_t, NSURL * _Nullable, BOOL) = nil;
    os_unfair_lock_lock(&_cheevosBlockLock);
    block = _achievementTriggeredBlock;
    if (!block) {
        if (!_pendingUnlocks) {
            _pendingUnlocks = [NSMutableArray array];
        }
        // Defensive cap so a runaway core / replay session doesn't grow the
        // queue unbounded. 256 is well above any realistic per-session unlock
        // burst — RA's largest game sets cap around 100.
        if (_pendingUnlocks.count >= 256) {
            WLOG(@"[CHEEVOS-DIAG] pending-unlock queue full (%zu) — dropping oldest", (size_t)_pendingUnlocks.count);
            [_pendingUnlocks removeObjectAtIndex:0];
        }
        NSDictionary *entry = @{
            @"id":       @(achievementID),
            @"title":    title ?: @"",
            @"desc":     desc ?: @"",
            @"points":   @(points),
            @"badge":    badgeURL ?: [NSNull null],
            @"hardcore": @(hardcore)
        };
        [_pendingUnlocks addObject:entry];
    }
    os_unfair_lock_unlock(&_cheevosBlockLock);

    if (block) {
        block(achievementID, title, desc, points, badgeURL, hardcore);
    } else {
        WLOG(@"[CHEEVOS-DIAG] TRIGGERED queued — achievementTriggeredBlock is nil; will replay on wire-up.");
    }
}

- (void (^)(uint32_t, NSString *, NSString *, uint32_t, NSURL * _Nullable, BOOL))achievementTriggeredBlock {
    os_unfair_lock_lock(&_cheevosBlockLock);
    void (^block)(uint32_t, NSString *, NSString *, uint32_t, NSURL * _Nullable, BOOL) = _achievementTriggeredBlock;
    os_unfair_lock_unlock(&_cheevosBlockLock);
    return block;
}

/// Custom setter that drains the pending-unlock queue when the Swift core
/// wires its block. Without this, unlocks that fired before wire-up would
/// be lost (per audit F.1).
///
/// Called on the MAIN thread. It must never take `@synchronized(self)` — the
/// emulation loop holds that lock around `executeFrame`, and the emu thread can
/// be blocked on the main queue while holding it (see `_cheevosBlockLock`).
- (void)setAchievementTriggeredBlock:(void (^)(uint32_t, NSString *, NSString *,
                                               uint32_t, NSURL * _Nullable, BOOL))block {
    void (^copied)(uint32_t, NSString *, NSString *, uint32_t, NSURL * _Nullable, BOOL) = [block copy];
    NSArray<NSDictionary *> *drained = nil;
    os_unfair_lock_lock(&_cheevosBlockLock);
    _achievementTriggeredBlock = copied;
    if (copied) {
        drained = _pendingUnlocks;
        _pendingUnlocks = nil;
    }
    os_unfair_lock_unlock(&_cheevosBlockLock);
    if (drained.count == 0) { return; }
    ILOG(@"[CHEEVOS-DIAG] flushing %lu pending unlock(s) to newly-wired block", (unsigned long)drained.count);
    for (NSDictionary *entry in drained) {
        id badge = entry[@"badge"];
        NSURL *badgeURL = (badge == [NSNull null]) ? nil : (NSURL *)badge;
        copied(((NSNumber *)entry[@"id"]).unsignedIntValue,
               entry[@"title"],
               entry[@"desc"],
               ((NSNumber *)entry[@"points"]).unsignedIntValue,
               badgeURL,
               ((NSNumber *)entry[@"hardcore"]).boolValue);
    }
}

- (void)loadAchievementsForGameHash:(NSString *)gameHash
                           hardcore:(BOOL)hardcore
                         completion:(void (^)(BOOL))completion {
#if HAVE_RCHEEVOS
    ILOG(@"[CHEEVOS-DIAG] ThinFrontend.loadAchievements ENTER hash=%@ hardcore=%d",
         gameHash ?: @"<nil>", (int)hardcore);

    if (gameHash.length == 0) {
        WLOG(@"[CHEEVOS-DIAG] ThinFrontend.loadAchievements EXIT: empty hash");
        _rcAchievementsActive.store(false);
        if (completion) { completion(NO); }
        return;
    }

    // Tear down any cached rc_client so each game launch performs a fresh
    // login. The previous "reuse client and skip login" path was masking a
    // class of bugs: if the user re-logged in via Settings (rotating their
    // session token) or the server invalidated the cached token between
    // sessions, every subsequent API call (load_game, startsession, ping)
    // would silently fail server-side — including the "now playing"
    // registration the user sees on their RA profile.
    if (_rcClient) {
        rc_client_destroy(_rcClient);
        _rcClient = NULL;
    }

    _rcClient = rc_client_create(pvthin_rcheevos_read_memory, pvthin_rcheevos_server_call);
    if (!_rcClient) {
        ELOG(@"[CHEEVOS-DIAG] ThinFrontend: rc_client_create returned NULL");
        _rcAchievementsActive.store(false);
        if (completion) { completion(NO); }
        return;
    }
    rc_client_set_userdata(_rcClient, (__bridge void *)self);
    rc_client_set_event_handler(_rcClient, pvthin_rcheevos_event_handler);
    // Bridge rc_client's internal log stream into our log so tester
    // captures show things like "achievement X already unlocked" that
    // originate inside librcheevos rather than our own code.
    rc_client_enable_logging(_rcClient, RC_CLIENT_LOG_LEVEL_INFO, pvthin_rcheevos_log_message);

    _rcHardcore = hardcore;
    rc_client_set_hardcore_enabled(_rcClient, hardcore ? 1 : 0);

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *username = [defaults stringForKey:@"ra_username"];
    NSString *token    = [defaults stringForKey:@"ra_session_token"];
    if (username.length == 0 || token.length == 0) {
        WLOG(@"[CHEEVOS-DIAG] ThinFrontend: login skipped — missing ra_username (%@) or ra_session_token (len=%lu)",
             username ?: @"<nil>", (unsigned long)token.length);
        _rcAchievementsActive.store(false);
        if (completion) { completion(NO); }
        return;
    }

    ILOG(@"[CHEEVOS-DIAG] ThinFrontend: rc_client_begin_login_with_token user=%@ tokenLen=%lu",
         username, (unsigned long)token.length);

    pvthin_rcheevos_login_ctx_t *lCtx =
        (pvthin_rcheevos_login_ctx_t *)malloc(sizeof(pvthin_rcheevos_login_ctx_t));
    if (!lCtx) {
        _rcAchievementsActive.store(false);
        if (completion) { completion(NO); }
        return;
    }
    lCtx->bridge     = (__bridge_retained void *)self;
    lCtx->gameHash   = (__bridge_retained void *)[gameHash copy];
    lCtx->completion = completion ? (__bridge_retained void *)[completion copy] : NULL;
    rc_client_begin_login_with_token(_rcClient, username.UTF8String, token.UTF8String,
                                     pvthin_rcheevos_login_callback, lCtx);
#else
    WLOG(@"[CHEEVOS-DIAG] ThinFrontend.loadAchievements EXIT: HAVE_RCHEEVOS undefined");
    _rcAchievementsActive.store(false);
    if (completion) { completion(NO); }
#endif
}

- (void)unloadAchievements {
    // The teardown thread runs this inside the gate (as its owner). Once the
    // gate is latched, a call from anywhere else — PVEmulatorViewController's
    // stopAchievements() right after quit — is refused rather than racing it
    // on a teardown that outlived main's wait. The teardown destroys the
    // client itself.
    const BOOL ran = [_coreCallGate performWithTimeout:thin_core_gate_wait_for_calling_thread() block:^{
        [self _unloadAchievementsHoldingCoreGate];
    }];
    if (!ran) {
        DLOG(@"[CHEEVOS-DIAG] ThinFrontend.unloadAchievements skipped — core teardown owns it");
    }
}

- (void)_unloadAchievementsHoldingCoreGate {
#if HAVE_RCHEEVOS
    if (_rcClient) {
        ILOG(@"[CHEEVOS-DIAG] ThinFrontend.unloadAchievements destroying rc_client");
        rc_client_unload_game(_rcClient);
        // Destroy the client entirely so the next loadAchievementsForGameHash
        // performs a fresh login + load_game roundtrip. Reusing the client
        // across sessions caches a (potentially stale) session token that
        // makes all subsequent server calls fail silently.
        rc_client_destroy(_rcClient);
        _rcClient = NULL;
    }
#endif
    _rcAchievementsActive.store(false);
}

@end

#pragma clang diagnostic pop
