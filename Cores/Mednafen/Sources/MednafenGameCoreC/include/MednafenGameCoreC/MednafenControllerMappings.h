//
//  MednafenControllerMappings.h
//  MednafenGameCoreC
//
//  Created by Joseph Mattiello on 9/24/24.
//  Copyright © 2024 Provenance EMU. All rights reserved.
//

#pragma once
#import <Foundation/Foundation.h>
#import <math.h>

// MARK: - Analog deadzone helpers (Mednafen)
//
// MEDNAFEN_DEADZONE_FALLBACK is the historical per-core default (10%).
// MednafenAnalogDigitalThreshold() returns the larger of that value and the
// user-configured universal deadzone from PVSettings/NSUserDefaults, so the
// two settings do not compound — whichever is larger wins.
#define MEDNAFEN_DEADZONE_FALLBACK 0.1f
static inline float MednafenAnalogDigitalThreshold(void) __attribute__((unused));
static inline float MednafenAnalogDigitalThreshold(void) {
    float dz = (float)[[NSUserDefaults standardUserDefaults] floatForKey:@"analogDeadzone"];
    return (dz > MEDNAFEN_DEADZONE_FALLBACK) ? dz : MEDNAFEN_DEADZONE_FALLBACK;
}
#define DEADZONE                MednafenAnalogDigitalThreshold()
#define OUTSIDE_DEADZONE(x)     (gamepad.leftThumbstick.x.value > DEADZONE)
#define DPAD_PRESSED(x)         ([[dpad x] isPressed] ?: OUTSIDE_DEADZONE(x))
    
#pragma mark - Input maps
static int PCEMap[] = { 4, 6, 7, 5, 0, 1, 8, 9, 10, 11, 3, 2, 12};
static int PCFXMap[] = { 8, 10, 11, 9, 0, 1, 2, 3, 4, 5, 7, 6, 12};
static int SNESMap[] = { 4, 5, 6, 7, 8, 0, 9, 1, 10, 11, 3, 2 };
static int GBMap[] = { 6, 7, 5,     4, 0, 1, 3, 2 };
static int GBAMap[] = { 6, 7, 5, 4, 0, 1, 9, 8, 3, 2};
/// ↑, ↓, ←, →, A, B, Start, Select
static const int NESMap[] = { 4, 5, 6, 7, 0, 1, 3, 2 };
/// A, B, 1, 2, ↓, ↑, ←, →, Pause
static const int LynxMap[] = { 6, 7, 4, 5, 0, 1, 3, 2, 8};

/// Select, [Triangle], [X], Start, R1, R2, left stick u, left stick left,
static const int PSXMap[]  = { 4, 6, 7, 5, 12, 13, 14, 15, 10, 8, 1, 11, 9, 2, 3, 0, 16, 24, 23, 22, 21, 20, 19, 18, 17 };
static const int VBMap[]   = { 9, 8, 7, 6, 4, 13, 12, 5, 3, 2, 0, 1, 10, 11 };
static const int WSMap[]   = { 0, 2, 3, 1, 4, 6, 7, 5, 9, 10, 8, 11 };
static const int NeoMap[]  = { 0, 1, 2, 3, 4, 5, 6};
/// Saturn digital pad bits in PVSaturnButton order. Bits 12–14 are padding.
/// The analog stick is translated to directions before it reaches the pad.
static const int SSMap[] = { 4, 5, 6, 7, 10, 8, 9, 2, 1, 0, 15, 3, 11 };
enum { MednafenSaturnButtonCount = sizeof(SSMap) / sizeof(SSMap[0]) };

static inline int MednafenSaturnButtonBit(NSInteger button) {
    return (NSUInteger)button < MednafenSaturnButtonCount ? SSMap[button] : -1;
}

/// Skin callbacks and the emulation thread own separate input sources.
static inline void MednafenSaturnSetButton(uint32_t *buttons, NSInteger button, bool pressed) {
    const int bit = MednafenSaturnButtonBit(button);
    if (bit < 0) return;
    const uint32_t mask = 1u << bit;
    if (pressed) {
        __atomic_fetch_or(buttons, mask, __ATOMIC_RELAXED);
    } else {
        __atomic_fetch_and(buttons, ~mask, __ATOMIC_RELAXED);
    }
}

static inline uint32_t MednafenSaturnPadState(const uint32_t *buttons, uint32_t controller) {
    return __atomic_load_n(buttons, __ATOMIC_RELAXED) | controller;
}

/// SMS, GG and MD unused as of now. Mednafen support is not maintained
static const int GenesisMap[] = { 5, 7, 11, 10, 0 ,1, 2, 3, 4, 6, 8, 9};

typedef NS_ENUM(NSInteger, MednaSystem) {
    MednaSystemGB,
    MednaSystemGBA,
    MednaSystemGG,
    MednaSystemLynx,
    MednaSystemMD,
    MednaSystemNES,
    MednaSystemNeoGeo,
    MednaSystemPCE,
    MednaSystemPCFX,
    MednaSystemSS,
    MednaSystemSMS,
    MednaSystemSNES,
    MednaSystemPSX,
    MednaSystemVirtualBoy,
    MednaSystemWonderSwan,
    MednaSystemApple2
};

