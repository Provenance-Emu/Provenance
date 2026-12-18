#include <TargetConditionals.h>
// Catalyst uses PVThinLibretroFrontend. The legacy bridge requires EAGL or NSOpenGL.
#if !TARGET_OS_MACCATALYST
//
//  PVLibretro.m
//  PVRetroArch
//
//  Created by Joseph Mattiello on 6/15/22.
//  Copyright © 2022 Provenance Emu. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "PVCoreBridgeRetro.h"

/// `getVariable:` is implemented on the primary `PVLibRetroCoreBridge` class in `PVLibRetroCore.m`.
/// This translation unit remains so the Xcode target keeps a stable file list.
@implementation PVLibRetroCoreBridge (Options)
@end
#endif // !TARGET_OS_MACCATALYST
