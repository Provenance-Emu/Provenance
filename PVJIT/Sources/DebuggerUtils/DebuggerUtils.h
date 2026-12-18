// Copyright 2020 Dolphin Emulator Project
// Licensed under GPLv2+
// Refer to the license.txt file included.


#import <TargetConditionals.h>
#import <dlfcn.h>
#import <stdio.h>
#import <unistd.h>

bool IsProcessDebugged(void);
/// True when the process runs under the hardened runtime (CS_RUNTIME). On macOS that
/// decides whether creating executable memory needs a code-signing entitlement.
bool IsProcessHardenedRuntime(void);
/// 1 when the process runs under the hardened runtime, 0 when it does not, -1 when csops failed.
int ProcessHardenedRuntimeState(void);
/// Reads a boolean code-signing entitlement of this process through Security's SecTask API.
/// 1 or 0 for its value (0 when absent), -1 when the API is unavailable (iOS and tvOS) or the read failed.
int ProcessBooleanEntitlement(const char* key);
bool SetProcessDebuggedWithPTrace(void);

#if TARGET_OS_MACCATALYST && defined(__arm64__)
/// Tests the dual-mapped executable memory used by Catalyst recompilers without attaching a debugger.
bool VerifyCatalystJITExecution(void);
#endif
