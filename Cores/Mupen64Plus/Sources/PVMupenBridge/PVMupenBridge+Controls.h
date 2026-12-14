//
//  MupenGameCore+Controls.h
//  MupenGameCore
//
//  Created by Joseph Mattiello on 1/26/22.
//  Copyright © 2022 Provenance. All rights reserved.
//

#import "PVMupenBridge.h"
// The prebuilt Core-Mupen64Plus engine installs these under mupen64plus/; built from
// source, they come from the submodule's header search paths.
#if __has_include(<mupen64plus/api/m64p_types.h>)
#import <mupen64plus/plugin/plugin.h>
#else
#import "plugin/plugin.h"
#endif

NS_ASSUME_NONNULL_BEGIN

void MupenInitiateControllers (CONTROL_INFO ControlInfo);
void MupenGetKeys(int Control, BUTTONS *Keys);
void MupenControllerCommand(int Control, unsigned char *Command);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything" // Silence "Cannot find protocol definition" warning due to forward declaration.
@interface PVMupenBridge (Controls) <PVN64SystemResponderClient>
#pragma clang diagnostic pop

- (void)initControllBuffers;
- (void)pollControllers;

#pragma mark - Control

- (void)didPushN64Button:(enum PVN64Button)button forPlayer:(NSInteger)player;
- (void)didReleaseN64Button:(enum PVN64Button)button forPlayer:(NSInteger)player;
- (void)didMoveN64JoystickDirection:(enum PVN64Button)button withValue:(CGFloat)value forPlayer:(NSInteger)player;
- (void)didMoveJoystick:(NSInteger)button withValue:(CGFloat)value forPlayer:(NSInteger)player;

- (void)didPush:(NSInteger)button forPlayer:(NSInteger)player;
- (void)didRelease:(NSInteger)button forPlayer:(NSInteger)player;

- (void)rumbleForPlayer:(NSInteger)player;
- (void)stopRumbleForPlayer:(NSInteger)player;
@end

NS_ASSUME_NONNULL_END
