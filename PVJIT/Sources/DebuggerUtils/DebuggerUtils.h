// Copyright 2020 Dolphin Emulator Project
// Licensed under GPLv2+
// Refer to the license.txt file included.


#import <dlfcn.h>
#import <stdio.h>
#import <unistd.h>

bool IsProcessDebugged(void);
/// True when the process runs under the hardened runtime (CS_RUNTIME). On macOS that
/// decides whether creating executable memory needs a code-signing entitlement.
bool IsProcessHardenedRuntime(void);
bool SetProcessDebuggedWithPTrace(void);
