//
//  PVPPSSPP+Saves.m
//  PVPPSSPP
//
//  Created by Joseph Mattiello on 11/1/18.
//  Copyright © 2021 Provenance. All rights reserved.
//

#import "PVPPSSPPCore+Saves.h"
@import PVSupport;
@import PVEmulatorCore;
@import PVCoreBridge;
@import PVCoreObjCBridge;
@import PVLoggingObjC;

/* PPSSPP Includes */
#import <dlfcn.h>
#import <pthread.h>
#import <signal.h>
#import <string>
#import <stdio.h>
#import <stdlib.h>
#import <sys/syscall.h>
#import <sys/types.h>
#import <sys/sysctl.h>
#import <mach/mach.h>
#import <mach/machine.h>

#import <AudioToolbox/AudioToolbox.h>

#include "Common/MemoryUtil.h"
#include "Common/Profiler/Profiler.h"
#include "Common/CPUDetect.h"
#include "Common/Log.h"
#include "Common/Log/LogManager.h"
#include "Common/TimeUtil.h"
#include "Common/File/FileUtil.h"
#include "Common/Serialize/Serializer.h"
#include "Common/Log/ConsoleListener.h"
#include "Common/Input/InputState.h"
#include "Common/Input/KeyCodes.h"
#include "Common/Thread/ThreadUtil.h"
#include "Common/Thread/ThreadManager.h"
#include "Common/File/VFS/VFS.h"
#include "Common/Data/Text/I18n.h"
#include "Common/StringUtils.h"
#include "Common/System/Display.h"
#include "Common/System/NativeApp.h"
#include "Common/System/System.h"
#include "Common/GraphicsContext.h"
#include "Common/Net/Resolve.h"
#include "Common/UI/Screen.h"
#include "Common/GPU/thin3d.h"
#include "Common/GPU/thin3d_create.h"
#include "Common/GPU/OpenGL/GLRenderManager.h"
#include "Common/GPU/OpenGL/GLFeatures.h"
#include "Common/System/NativeApp.h"
#include "Common/File/VFS/VFS.h"
#include "Common/Log.h"
#include "Common/TimeUtil.h"
#include "Common/GraphicsContext.h"

#include "GPU/GPUState.h"
#include "GPU/GPUCommon.h"

#include "Core/Config.h"
#include "Core/ConfigValues.h"
#include "Core/Core.h"
#include "Core/CoreParameter.h"
#include "Core/HLE/sceCtrl.h"
#include "Core/HLE/sceUtility.h"
#include "Core/HW/MemoryStick.h"
#include "Core/MemMap.h"
#include "Core/System.h"
#include "Core/CoreTiming.h"
#include "Core/HW/Display.h"
#include "Core/CwCheat.h"
#include "Core/ELF/ParamSFO.h"
#include "Core/SaveState.h"
#include "Core/HLE/sceNet.h"
#include "Core/RetroAchievements.h"
#define MAX_WAIT 1000
#define WAIT_INTERVAL 100

static bool isComplete;
static bool success;
static int waited=0;
static bool processed;

@implementation PVPPSSPPCoreBridge (Saves)
#pragma mark - Properties
-(BOOL)supportsSaveStates {
	return YES;
}
#pragma mark - Methods

- (void) saveComplete:(void (^)(NSError *))block {
    while (!isComplete && processed) {
        sleep_ms(WAIT_INTERVAL, "waiting for savestate");
    }
    if(!success) {
        NSDictionary *userInfo = @{
                                   NSLocalizedDescriptionKey: @"Failed to save game.",
                                   NSLocalizedFailureReasonErrorKey: @"PPSSPP failed to save game."
                                   };

        NSError *saveError = [NSError errorWithDomain:PVEmulatorCoreErrorDomain
                                                code:PVEmulatorCoreErrorCodeCouldNotLoadRom
                                            userInfo:userInfo];
        block(saveError);

    } else {
        block(nil);
    }
}

- (BOOL)saveStateToFileAtPath:(NSString *)fileName {
	SaveState::Save(Path([fileName fileSystemRepresentation]), 0, [] (SaveState::Status status, std::string_view message) mutable {
        success=status != SaveState::Status::FAILURE;
        isComplete=true;
    });
    processed=false;
    if (isPaused) {
        NSLog(@"Processing Save (Should only happen when paused)\n");
        SaveState::Process();
        processed=true;
    } else {
        success=true;
    }
    while (!isComplete && processed) {
        sleep_ms(WAIT_INTERVAL, "waiting for savestate");
    }
    return success;
}

- (void)saveStateToFileAtPath:(NSString *)fileName completionHandler:(void (^)(NSError *))block {
    success=false;
    isComplete=false;
    SaveState::Save(Path([fileName fileSystemRepresentation]), 0, [] (SaveState::Status status, std::string_view message) mutable {
        success=status != SaveState::Status::FAILURE;
        isComplete=true;
    });
    processed=false;
    if (isPaused) {
        NSLog(@"Processing Save (Should only happen when paused)\n");
        SaveState::Process();
        processed=true;
    } else {
        success=true;
    }
    [self saveComplete:block];
}

- (BOOL)loadStateFromFileAtPath:(NSString *)fileName {
    [self loadStateFromFileAtPath:fileName completionHandler:nil];
    return YES;
}

- (void)loadStateFromFileAtPath:(NSString *)fileName completionHandler:(void (^)(NSError *))completion {
    void (^finish)(BOOL) = ^(BOOL loaded) {
        if (!completion) return;
        NSError *error = loaded ? nil : [NSError errorWithDomain:PVEmulatorCoreErrorDomain
            code:PVEmulatorCoreErrorCodeCouldNotLoadRom userInfo:@{NSLocalizedDescriptionKey: @"Failed to load save game."}];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error); });
    };
    @synchronized (self) {
        if (self.shouldStop) {
            finish(NO);
            return;
        }
        if (!_pendingStateLoads) _pendingStateLoads = [NSMutableArray new];
        [_pendingStateLoads addObject:^(BOOL ready) {
            if (!ready || !NetworkAllowSaveState() || Achievements::HardcoreModeActive()) {
                finish(NO);
                return;
            }
            SaveState::Load(Path(fileName.fileSystemRepresentation), 0, [finish](SaveState::Status status, std::string_view) {
                finish(status != SaveState::Status::FAILURE);
            });
        }];
    }
}

- (NSArray<void (^)(BOOL)> *)takePendingStateLoads {
    @synchronized (self) {
        NSArray *loads = _pendingStateLoads;
        _pendingStateLoads = nil;
        return loads;
    }
}

- (void)processPendingStateLoads {
    NSArray *loads = [self takePendingStateLoads];
    if (!loads.count) return;
    for (void (^load)(BOOL) in loads) load(YES);
    SaveState::Process();
}

- (void)cancelPendingStateLoads {
    for (void (^load)(BOOL) in [self takePendingStateLoads]) load(NO);
}
@end
