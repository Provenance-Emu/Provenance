//
//  PVDolphinCore.m
//  PVDolphin
//
//  Created by Joseph Mattiello on 4/6/18.
//  Copyright © 2021 Provenance. All rights reserved.
//

//#import "PVDolphinCore.h"
#import "PVDolphinCore+Controls.h"
#import "PVDolphinCore+Audio.h"
#import "PVDolphinCore+Video.h"
#import "PVDolphinCore+NetplayBoot.h"
#import <Foundation/Foundation.h>
#if !SWIFT_PACKAGE
#import <PVDolphin/PVDolphin-Swift.h>
#endif
#import <PVCoreObjCBridge/PVCoreObjCBridge.h>
#import <PVLogging/PVLoggingObjC.h>
@import PVEmulatorCore;
@import PVCoreBridge;
@import PVSettings;

#if SWIFT_PACKAGE
// SwiftPM cannot build this file and the Swift sources as one module, and the ObjC++ target
// cannot import the Swift module that imports it (a dependency cycle). The few Swift symbols
// this file used to take from PVDolphin-Swift.h are reached through the runtime instead:
//  - `parseOptions` is a Swift extension method on PVDolphinCoreBridge (PVDolphinCoreOptions.swift);
//  - DolphinVulkanViewController / DolphinOGLViewController are @objc Swift classes, looked up
//    by their module-qualified runtime name.
// Declarations only: nothing here is defined in this target. The Xcode project build keeps
// importing PVDolphin-Swift.h and never sees this block.
@interface PVDolphinCoreBridge (PVDolphinSwiftExtensions)
- (void)parseOptions;
@end

@interface UIViewController (PVDolphinSwiftRenderViewController)
- (instancetype)initWithResFactor:(int8_t)resFactor
                       videoWidth:(CGFloat)videoWidth
                      videoHeight:(CGFloat)videoHeight
                             core:(PVDolphinCoreBridge *)core;
@end

typedef UIViewController DolphinVulkanViewController;
typedef UIViewController DolphinOGLViewController;
#define PV_DOLPHIN_SWIFT_CLASS(name) NSClassFromString(@"PVDolphin." #name)

/// SwiftPM owns Sys/ and Config/. Keep the main-bundle fallback for existing app layouts.
static NSString *PVDolphinResourcePath(NSString *name) {
    for (NSBundle *bundle in @[SWIFTPM_MODULE_BUNDLE, [NSBundle mainBundle]]) {
        NSString *path = [bundle pathForResource:name ofType:nil];
        if (path) { return path; }
    }
    return nil;
}
#else
#define PV_DOLPHIN_SWIFT_CLASS(name) name

static NSString *PVDolphinResourcePath(NSString *name) {
    return [[NSBundle bundleForClass:[PVDolphinCore class]] pathForResource:name ofType:nil];
}
#endif

#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreHaptics/CoreHaptics.h>
#import <sys/types.h>
#import <sys/sysctl.h>
#import <sys/mman.h>
#import <dlfcn.h>
#import <signal.h>
#import <setjmp.h>
#import <pthread.h>
#import <libkern/OSCacheControl.h>
#import <assert.h>

/* Dolphin Includes */
//#include "Core/MachineContext.h"
#include "AudioCommon/AudioCommon.h"
#include "AudioCommon/SoundStream.h"

#include "Common/CPUDetect.h"
#include "Common/CommonPaths.h"
#include "Common/CommonTypes.h"
#include "Common/FileUtil.h"
#include "Common/IniFile.h"
#include "Common/FileSearch.h"
#include "Common/Logging/LogManager.h"
#include "Common/MsgHandler.h"
#include "Common/Thread.h"
#include "Common/Version.h"

#include "Core/Boot/Boot.h"
#include "Core/BootManager.h"
#include "Core/Config/GraphicsSettings.h"
#include "Core/Config/MainSettings.h"
#include "Core/Config/iOSSettings.h"
#import <AVFoundation/AVFoundation.h>
#include "AudioCommon/AVAudioEngineSoundStream.h"
#include "Core/Config/SYSCONFSettings.h"
#include "Core/ConfigManager.h"
#include "Core/Core.h"
#include "Core/Host.h"
#include "Core/HW/CPU.h"
#include "Core/HW/DVD/DVDInterface.h"
#include "Core/HW/ProcessorInterface.h"
#include "Core/HW/VideoInterface.h"
#include "Core/HW/Wiimote.h"
#include "Core/HW/WiimoteCommon/WiimoteHid.h"
#include "Core/HW/WiimoteReal/WiimoteReal.h"
#include "Core/HW/WiimoteEmu/WiimoteEmu.h"
#include "Core/FreeLookManager.h"
#include "Core/HW/GCKeyboard.h"
#include "Core/HW/GCPad.h"
#include "Core/HW/SI/SI.h"
#include "Core/HW/SI/SI_Device.h"
#include "Core/IOS/IOS.h"
#include "Core/IOS/STM/STM.h"
#include "Core/NetPlayProto.h"
#include "Core/PowerPC/PowerPC.h"
#include "Core/PowerPC/MMU.h"
#ifdef HAVE_JIT
#include "Core/PowerPC/JitInterface.h"
#endif

#include "Core/Config/MainSettings.h"

#include "Core/System.h"
#include "Core/Config/GraphicsSettings.h"

#include "UICommon/CommandLineParse.h"
#include "UICommon/UICommon.h"
#include "UICommon/DiscordPresence.h"

#include "InputCommon/InputConfig.h"
#include "InputCommon/ControllerEmu/ControlGroup/Attachments.h"
#include "InputCommon/ControllerEmu/ControlGroup/Cursor.h"
#include "InputCommon/ControllerEmu/Control/Control.h"
#include "InputCommon/ControlReference/ControlReference.h"
#include "InputCommon/ControllerInterface/iOS/StateManager.h"

#include "VideoCommon/AsyncRequests.h"
#include "VideoCommon/Fifo.h"
#include "VideoCommon/VertexLoaderManager.h"
#include "VideoCommon/VideoBackendBase.h"
#include "VideoCommon/VideoConfig.h"
#include "VideoCommon/OnScreenDisplay.h"
#include "VideoCommon/Present.h"
#include "VideoCommon/VideoEvents.h"
#include "VideoBackends/Vulkan/VideoBackend.h"
#include "VideoBackends/Vulkan/VulkanContext.h"

#include "Core/GeckoCode.h"
#include "Core/GeckoCodeConfig.h"
#include "Core/ActionReplay.h"
#include "Core/ARDecrypt.h"
#include "Core/HW/Memmap.h"
#include "Core/PowerPC/PowerPC.h"

#include "FastmemUtil.h"

#include <atomic>
#include <chrono>
#include <mutex>

#define SAMPLERATE 48000
#define SIZESOUNDBUFFER 48000 / 60 * 4
#define IS_IPHONE() ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPhone)

static Common::Flag s_running{true};
static Common::Flag s_shutdown_requested{false};
static Common::Flag s_tried_graceful_shutdown{false};
static Common::Event s_update_main_frame_event;
static bool s_have_wm_user_stop = false;
static bool s_game_metadata_is_valid = false;
static std::mutex s_host_identity_lock;
static bool _isOff = false;
static bool can_enable_fastmem = CanEnableFastmem();
static bool hacky_fastmem = GetFastmemType() == DOLFastmemTypeHacky;
__weak PVDolphinCoreBridge *_current = 0;
bool _isInitialized;
std::string user_dir;
static bool MsgAlert(const char* caption, const char* text, bool yes_no, Common::MsgType style);
static void UpdateWiiPointer();

/// Marks `_netplayBootQueue` so work already on it runs inline instead of deadlocking.
static char kPVDolphinNetplayBootQueueKey;
/// How long a netplay reboot waits for the running game to stop, for netplay
/// input to be released, or for the next game to start running.
static constexpr std::chrono::seconds kPVDolphinNetplayStopTimeout{10};
/// The game's display aspect is sampled once per this many emulated video fields
/// (about four times a second at 60 Hz).
static constexpr uint32_t kPVDolphinAspectSampleFieldInterval = 15;
/// How far the sampled aspect must move before the render layer is laid out again.
static constexpr float kPVDolphinAspectChangeEpsilon = 0.005f;

// Function to reset all static/global state for iOS dynamic library reloading
static void ResetDolphinStaticState() {
    ILOG(@"🐬 [RESET] Resetting Dolphin static/global state for iOS dynamic library reload");

    // CRITICAL: Ensure the host identity lock is unlocked before reset
    // This prevents deadlock on second core load
    try {
        // Try to unlock if it's currently locked (non-blocking check)
        if (s_host_identity_lock.try_lock()) {
            s_host_identity_lock.unlock();
            ILOG(@"🐬 [RESET] Host identity lock was unlocked");
        } else {
            ILOG(@"🐬 [RESET] Host identity lock was already unlocked or in use");
        }
    } catch (...) {
        ELOG(@"🐬 [RESET] Exception while checking host identity lock state");
    }

    // Reset static flags and events
    s_running.Set(true);
    s_shutdown_requested.Set(false);
    s_tried_graceful_shutdown.Set(false);
    s_update_main_frame_event.Reset();
    s_have_wm_user_stop = false;
    s_game_metadata_is_valid = false;
    _isOff = false;
    _isInitialized = false;

    // Reset Dolphin core systems that may have static state
    try {
        // Reset Core system state
        if (Core::GetState(Core::System::GetInstance()) != Core::State::Uninitialized) {
            Core::Stop(Core::System::GetInstance());
            while (Core::GetState(Core::System::GetInstance()) != Core::State::Uninitialized) {
                Common::SleepCurrentThread(10);
            }
        }

        // Reset PowerPC state (use correct API)
//        auto& ppc = Core::System::GetInstance().GetPowerPC();
//        ppc.Reset();

        // Reset memory system
        auto& memory = Core::System::GetInstance().GetMemory();
        memory.Shutdown();

        // Reset CPU state
        auto& cpu = Core::System::GetInstance().GetCPU();
        cpu.Reset();

        // Reset video backend state
        if (g_video_backend) {
            g_video_backend->Shutdown();
        }

        // Reset audio system
        AudioCommon::ShutdownSoundStream(Core::System::GetInstance());

        // Reset controller interface
        g_controller_interface.Shutdown();

        // CRITICAL: Shutdown UICommon to reset its static state
        try {
            UICommon::Shutdown();
            ILOG(@"🐬 [RESET] UICommon shutdown completed in reset");
        } catch (...) {
            ELOG(@"🐬 [RESET] UICommon shutdown failed in reset - continuing");
        }

        // Reset configuration to defaults (if method exists)
        try {
            Config::ClearCurrentRunLayer();
        } catch (...) {
            // Method may not exist in all Dolphin versions, ignore
        }

        ILOG(@"🐬 [RESET] Static state reset complete");
    } catch (const std::exception& e) {
        ELOG(@"🐬 [ERROR] Exception during state reset: %s", e.what());
    } catch (...) {
        ELOG(@"🐬 [ERROR] Unknown exception during state reset");
    }
}

#pragma mark - Private
@interface PVDolphinCoreBridge() <PVNativeAudioRack> {

}

@end

#pragma mark - PVDolphinCore Begin

@implementation PVDolphinCoreBridge
{
    void (^_nativeAudioReady)(void);
    NSString *_frontendChain;
    NSString *_frontendOutput;
    BOOL _frontendTracking;
    BOOL _frontendLiveEffects;
    //DolHost *dol_host;
    uint16_t *_soundBuffer;
    float _frameInterval;
    NSString *autoLoadStatefileName;
    NSString *_dolphinCoreModule;
    CGSize _dolphinCoreAspect;
    CGSize _dolphinCoreScreen;
    NSString *_romPath;

    // DeltaSkin viewport state (EmulatorCoreViewportPositioning). Main thread only.
    BOOL _useCustomRenderViewLayout;
    /// Last skin frame, in the GPU view's superview coordinates. Kept so a frame sent
    /// before `setupView` (PVUI lays the skin out before `startEmulation`) is not lost.
    CGRect _pendingCustomFrame;
    BOOL _isShuttingDownForViewport;
    /// Where the render layer sits inside the render view (`renderLayerFrameDidChange:`). Main thread only.
    CGRect _renderLayerFrame;
    /// The game's own display aspect, ignoring stretch. Written on the CPU thread by
    /// `sampleGameDisplayAspect`, read on the main thread. 0 until the first sample.
    std::atomic<float> _sampledGameAspect;
    /// The full-screen constraints `setupView` pins the render view with. Deactivated when
    /// a skin takes over the layout.
    NSArray<NSLayoutConstraint *> *_renderViewConstraints;

    /// Registration on `vi_end_field_event` that runs `frameCompletedHandler`.
    /// Resetting it blocks until an in-flight callback returns.
    Common::EventHook _frameEndHook;

    // Netplay reboot state (PVDolphinCore+NetplayBoot.h).
    /// The surface `startDolphin` booted on. Netplay reboots boot on it again: the
    /// render layer lives as long as the render view controller.
    WindowSystemInfo _bootWSI;
    /// Set once `_bootWSI` is valid. Written before any netplay reboot can run.
    std::atomic<bool> _hasBootWSI;
    dispatch_queue_t _netplayBootQueue;
    /// Held across "is the emulator shutting down?" + BootCore, and by
    /// stopEmulation to raise `_emulationShuttingDown`, so no boot starts after it.
    std::mutex _netplayBootMutex;
    std::atomic<bool> _emulationShuttingDown;
    std::atomic<bool> _netplayRebootInProgress;
    /// A netplay game is running. Boot queue only.
    BOOL _netplayGameBooted;
}

- (instancetype)init {
    if (self = [super init]) {
        self.alwaysUseMetal = true;
        self.skipLayout = true;
        _videoWidth  = 640;
        _videoHeight = 480;
        _videoBitDepth = 32; // ignored
        videoDepthBitDepth = 0; // TODO
        sampleRate = 44100;
        isNTSC = YES;
        dispatch_queue_attr_t queueAttributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
        _callbackQueue = dispatch_queue_create("org.provenance-emu.dolphin.CallbackHandlerQueue", queueAttributes);
        _netplayBootQueue = dispatch_queue_create("org.provenance-emu.dolphin.NetplayBootQueue",
                                                  dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        dispatch_queue_set_specific(_netplayBootQueue, &kPVDolphinNetplayBootQueueKey, &kPVDolphinNetplayBootQueueKey, NULL);
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(optionUpdated:) name:@"OptionUpdated" object:nil];
        [self parseOptions];
    }
    _current=self;
    return self;
}

- (void)dealloc {
    _current = nil;
}

#pragma mark - PVEmulatorCore
- (BOOL)loadFileAtPath:(NSString *)path error:(NSError**)error {
    NSBundle *coreBundle = [NSBundle bundleForClass:[self class]];
    const char *dataPath;
    [self initControllBuffers];
    NSString *configPath = self.saveStatesPath;
    dataPath = [[coreBundle resourcePath] fileSystemRepresentation];
    [[NSFileManager defaultManager] createDirectoryAtPath:configPath
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    NSString *batterySavesDirectory = self.batterySavesPath;
    [[NSFileManager defaultManager] createDirectoryAtPath:batterySavesDirectory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    _romPath = [path copy];
    if([[self systemIdentifier] isEqualToString:@"com.provenance.gamecube"])
    {
        _dolphinCoreModule = @"gc";
        _isWii = false;
        _frameInterval = 120;
        _dolphinCoreAspect = CGSizeMake(4, 3);
        _dolphinCoreScreen = CGSizeMake(640, 480);
        _videoWidth=640;
        _videoHeight=480;
    }
    else
    {
        _dolphinCoreModule = @"Wii";
        _isWii = true;
        _frameInterval = 120;
        _dolphinCoreAspect = CGSizeMake(16,9);
        _dolphinCoreScreen = CGSizeMake(832, 456);
        _videoWidth=832;
        _videoHeight=456;
    }
    [self parseOptions];
    return YES;
}

/// Dolphin draws into its own layer, so the host's GPU view layout never touches it.
///
/// Aspect Fit and Stretch map onto Dolphin's own aspect modes. Aspect Fill, Integer Scale and
/// Native Resolution have no Dolphin equivalent: the render view controller sizes the render
/// layer for them (`renderLayerFrame(inContainer:scale:)`) and Dolphin stretches to that layer.
/// An explicit Stretch Aspect Ratio option always means "fill the view".
/// The OpenGL backend's view is its GL layer, so it only gets the Dolphin-side modes.
- (BOOL)sizesRenderLayerForScalingMode {
    if (self.gsPreference == 1 || (AspectMode)self.aspectRatio == AspectMode::Stretch) {
        return NO;
    }
    return PVSettingsWrapper.useAspectFill || PVSettingsWrapper.useIntegerScale || PVSettingsWrapper.useNativeResolution;
}

/// An explicit Aspect Ratio option wins; on Auto, follow the app's Stretch mode.
- (AspectMode)effectiveAspectMode {
    if ([self sizesRenderLayerForScalingMode]) {
        return AspectMode::Stretch;
    }
    AspectMode mode = (AspectMode)self.aspectRatio;
    if (mode == AspectMode::Auto && PVSettingsWrapper.useStretchScale) {
        return AspectMode::Stretch;
    }
    return mode;
}

- (void)applyAspectRatioSetting {
    Config::SetBaseOrCurrent(Config::GFX_ASPECT_RATIO, [self effectiveAspectMode]);
    [self requestRenderLayerRelayout];
}

- (CGFloat)gameDisplayAspect {
    switch ((AspectMode)self.aspectRatio) {
        case AspectMode::ForceWide:
            return 16.0 / 9.0;
        case AspectMode::ForceStandard:
            return 4.0 / 3.0;
        default:
            return _sampledGameAspect.load();
    }
}

/// Samples the aspect Dolphin draws the game with. CPU thread, a few times a second.
/// `allow_stretch = false` asks for the picture's own aspect even while Dolphin is on
/// Stretch, which is what it is whenever the render layer is sized here.
- (void)sampleGameDisplayAspect {
    if (!g_presenter) {
        return;
    }
    const float aspect = g_presenter->CalculateDrawAspectRatio(false);
    if (!std::isfinite(aspect) || aspect <= 0.0f) {
        return;
    }
    const float previous = _sampledGameAspect.exchange(aspect);
    if (std::fabs(previous - aspect) > kPVDolphinAspectChangeEpsilon && [self sizesRenderLayerForScalingMode]) {
        [self requestRenderLayerRelayout];
    }
}

- (void)requestRenderLayerRelayout {
    __weak __typeof__(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong __typeof__(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isShuttingDownForViewport) {
            return;
        }
        // The render view controller lays the render layer out in viewDidLayoutSubviews.
        [strongSelf->m_view setNeedsLayout];
    });
}

- (void)renderLayerFrameDidChange:(CGRect)frame {
    _renderLayerFrame = frame;
}

- (CGRect)renderPictureRectInView:(UIView *)view {
    if (![self sizesRenderLayerForScalingMode] || !m_view.window || CGRectIsEmpty(_renderLayerFrame)) {
        return view.bounds;
    }
    const CGRect picture = [view convertRect:_renderLayerFrame fromView:m_view];
    return (picture.size.width > 0 && picture.size.height > 0) ? picture : view.bounds;
}

/* Config at dolphin-ios/Source/Core/Core/Config */
@synthesize nativeAudioReady = _nativeAudioReady;

- (void)refreshNativeEffects {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_emulationShuttingDown.load() && self.nativeAudioReady)
            self.nativeAudioReady();
    });
}

- (void)nativeAudioRouteChanged:(NSNotification *)notification {
    // Rebind on the next main-queue turn, after Dolphin's own route handlers.
    [self refreshNativeEffects];
}

- (void)configureNativeAudio:(NSString *)chain output:(NSString *)output tracking:(BOOL)tracking {
    _frontendChain = [chain copy];
    _frontendOutput = [output copy];
    _frontendTracking = tracking;
    if (self.nativeAudioReady) {
        for (NSNotificationName name in @[AVAudioSessionRouteChangeNotification, AVAudioSessionMediaServicesWereResetNotification, AVAudioEngineConfigurationChangeNotification]) {
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(nativeAudioRouteChanged:) name:name object:nil];
        }
    }
}

// The native API exposes the actual effect nodes only while a game is running.
// Never hand the C++ stream pointer to the UI or retain it between calls.
- (NSArray *)nativeAudioUnits {
    std::unique_lock lock(_netplayBootMutex, std::try_to_lock);
    if (!lock || _emulationShuttingDown.load() || Core::GetState(Core::System::GetInstance()) != Core::State::Running)
        return @[];
    auto *stream = AVAudioEngineSound::Active();
    if (!stream)
        return @[];
    NSMutableArray *units = [NSMutableArray array];
    const size_t count = stream->fxCount();
    for (size_t i = 0; i < count; ++i) {
        AVAudioUnit *unit = stream->fxAt(i);
        if (unit)
            [units addObject:unit];
    }
    return units;
}

- (void)enableNativeLiveEffects {
    _frontendLiveEffects = YES;
}

// Swift resolves slot UUIDs to absolute positions, excluding the built-ins and mixer.
// Refuse stale positions after a route rebuild, even for two instances of the same AU.
- (BOOL)editNativeInsert:(NSArray *)snapshot fromIndex:(NSInteger)from toIndex:(NSInteger)to identifier:(NSString *)identifier {
    std::unique_lock lock(_netplayBootMutex, std::try_to_lock);
    if (!lock || _emulationShuttingDown.load() || Core::GetState(Core::System::GetInstance()) != Core::State::Running)
        return NO;
    auto *stream = AVAudioEngineSound::Active();
    if (!stream || stream->fxCount() != snapshot.count)
        return NO;
    const size_t count = snapshot.count;
    for (size_t i = 0; i < count; ++i) {
        if (stream->fxAt(i) != snapshot[i])
            return NO;
    }
    if (identifier.length) {
        if (from != NSNotFound || to < 0 || (size_t)to > count ||
            !stream->addEffectWithIdentifier(identifier.UTF8String) || stream->fxCount() != count + 1)
            return NO;
        // Dolphin appends. Move the new instance ahead of the optional mixer send.
        if ((size_t)to < count)
            stream->moveEffect(count, to);
        return stream->fxCount() == count + 1;
    }
    if (from == NSNotFound)
        return to == NSNotFound; // Reordering or deleting an unavailable slot.
    if (from < 0 || (size_t)from >= count)
        return NO;
    if (to == NSNotFound) {
        stream->removeEffectAt(from);
        return stream->fxCount() == count - 1;
    }
    if (to < 0 || (size_t)to >= count)
        return NO;
    if (from != to)
        stream->moveEffect(from, to);
    return stream->fxAt(to) == snapshot[from];
}

// Stage the new built-ins after the existing graph. Leave the original rack intact
// if the route rejects a component, including stereo-only effects on a 5.1 route.
- (BOOL)replaceNativeEffects:(NSArray *)effects {
    std::unique_lock lock(_netplayBootMutex, std::try_to_lock);
    if (!lock || _emulationShuttingDown.load() || Core::GetState(Core::System::GetInstance()) != Core::State::Running)
        return NO;
    auto *stream = AVAudioEngineSound::Active();
    if (!stream)
        return NO;
    const size_t count = stream->fxCount();
    size_t builtins = 0;
    while (builtins < count) {
        AVAudioUnit *unit = stream->fxAt(builtins);
        const auto d = unit.audioComponentDescription;
        if (d.componentManufacturer != kAudioUnitManufacturer_Apple || (d.componentFlags & kAudioComponentFlag_IsV3AudioUnit))
            break;
        ++builtins;
    }
    size_t staged = 0;
    for (AVAudioUnit *source in effects) {
        const auto d = source.audioComponentDescription;
        NSString *identifier = [NSString stringWithFormat:@"type:%u sub:%u manu:%u", (unsigned)d.componentType,
                                (unsigned)d.componentSubType, (unsigned)d.componentManufacturer];
        NSDictionary *state = source.AUAudioUnit.fullState;
        if (!state || !stream->addEffectWithIdentifier(identifier.UTF8String) || stream->fxCount() != count + staged + 1) {
            // Only remove this attempt's staged suffix, even if a route change rebuilt the graph.
            for (size_t i = staged; i > 0 && stream->fxCount() == count + i; --i)
                stream->removeEffectAt(count + i - 1);
            return NO;
        }
        AVAudioUnit *added = stream->fxAt(count + staged);
        added.AUAudioUnit.fullState = state;
        added.AUAudioUnit.shouldBypassEffect = YES;
        ++staged;
    }
    for (size_t i = 0; i < builtins; ++i)
        stream->removeEffectAt(0);
    for (size_t i = 0; i < staged; ++i) {
        if (count > builtins)
            stream->moveEffect(count - builtins + i, i);
        AVAudioUnit *unit = stream->fxAt(i);
        unit.AUAudioUnit.shouldBypassEffect = NO;
    }
    stream->saveEffectChain();
    return YES;
}

- (void)setOptionValues {
    // TODO: Should we use `SetBaseIfUnspecified` here? @jmattiello
    [self parseOptions];
    Config::Load();

    // === GRAPHICS SETTINGS ===

    // Resolution upscaling
    Config::SetBase(Config::GFX_EFB_SCALE, self.resFactor);
    Config::SetBase(Config::GFX_MAX_EFB_SCALE, 8); // 16 but dolphini uses 8

    // Graphics renderer
    if (self.gsPreference == 0) {
        Config::SetBase(Config::MAIN_GFX_BACKEND, std::string("Vulkan"));
    } else if (self.gsPreference == 1) {
        Config::SetBase(Config::MAIN_GFX_BACKEND, std::string("OGL"));
    } else if (self.gsPreference == 2) {
        Config::SetBase(Config::MAIN_GFX_BACKEND, std::string("Metal"));
    }
    // On-screen messages (shader compile progress, notices). Was tied to debug logging, which
    // hid the "Compiling shaders" overlay for everyone.
    Config::SetBase(Config::MAIN_OSD_MESSAGES, self.osdMessages);

    // Texture packs and graphics mods under <user dir>/Load/, like desktop Dolphin and iCube.
    Config::SetBase(Config::GFX_HIRES_TEXTURES, self.customTextures);
    Config::SetBase(Config::GFX_CACHE_HIRES_TEXTURES, self.prefetchCustomTextures);
    Config::SetBase(Config::GFX_MODS_ENABLE, self.graphicsMods);

    // Aspect Ratio
    Config::SetBase(Config::GFX_ASPECT_RATIO, [self effectiveAspectMode]);
    [self requestRenderLayerRelayout];

    // V-Sync
    Config::SetBase(Config::GFX_VSYNC, self.vsync);

    // Anisotropic Filtering — 2509 changed GFX_ENHANCE_MAX_ANISOTROPY from Info<int> to the
    // scoped AnisotropicFilteringMode, and shifted semantics: Default is now -1 (was 0), with
    // Force2x..Force16x = 1..4 unchanged. Map our option's 0 ("Default") accordingly.
    Config::SetBaseOrCurrent(Config::GFX_ENHANCE_MAX_ANISOTROPY,
                             self.anisotropicFiltering == 0
                                 ? AnisotropicFilteringMode::Default
                                 : static_cast<AnisotropicFilteringMode>(self.anisotropicFiltering));

    // Texture Filtering
    Config::SetBase(Config::GFX_ENHANCE_FORCE_TEXTURE_FILTERING, self.isBilinear ? TextureFilteringMode::Linear : TextureFilteringMode::Default);

    // FPS Display
    Config::SetBase(Config::GFX_SHOW_FPS, self.showFPS);

    // === GRAPHICS ENHANCEMENTS ===

    // Scaled EFB Copy
    Config::SetBase(Config::GFX_HACK_COPY_EFB_SCALED, self.scaledEFBCopy);

    // Disable Fog
    Config::SetBase(Config::GFX_DISABLE_FOG, self.disableFog);

    // Per-Pixel Lighting
    Config::SetBase(Config::GFX_ENABLE_PIXEL_LIGHTING, self.pixelLighting);

    // Force True Color
    Config::SetBase(Config::GFX_ENHANCE_FORCE_TRUE_COLOR, self.forceTrueColor);

    // === GRAPHICS HACKS (DolphinQt Parity) ===

    // Skip EFB Access from CPU (inverted logic - true means disable access)
    Config::SetBase(Config::GFX_HACK_EFB_ACCESS_ENABLE, !self.skipEFBAccessFromCPU);

    // Ignore Format Changes (inverted logic - true means emulate format changes)
    Config::SetBase(Config::GFX_HACK_EFB_EMULATE_FORMAT_CHANGES, !self.ignoreFormatChanges);

    // Store EFB Copies to Texture Only (skip copy to RAM)
    Config::SetBase(Config::GFX_HACK_SKIP_EFB_COPY_TO_RAM, self.storeEFBCopiesToTextureOnly);

    // Defer EFB Copies
    Config::SetBase(Config::GFX_HACK_DEFER_EFB_COPIES, self.deferEFBCopies);

    // Texture Cache Accuracy: Dolphin's "SafeTextureCacheColorSamples" (0 = Fast, 128 = Medium,
    // 512 = Safe). This option used to toggle GFX_HACK_FAST_TEXTURE_SAMPLING instead, an unrelated
    // hack, which left the cache at Medium whatever was picked.
    static const int kTextureCacheColorSamples[] = {512, 128, 0};
    const int accuracy = MAX(0, MIN(2, (int)self.textureCacheAccuracy));
    Config::SetBase(Config::GFX_SAFE_TEXTURE_CACHE_COLOR_SAMPLES, kTextureCacheColorSamples[accuracy]);

    // Store XFB Copies to Texture Only (skip copy to RAM)
    Config::SetBase(Config::GFX_HACK_SKIP_XFB_COPY_TO_RAM, self.storeXFBCopiesToTextureOnly);

    // Immediate XFB
    Config::SetBase(Config::GFX_HACK_IMMEDIATE_XFB, self.immediateXFB);

    // Skip Duplicate XFBs
    Config::SetBase(Config::GFX_HACK_SKIP_DUPLICATE_XFBS, self.skipDuplicateXFBs);

    // GPU Texture Decoding
    Config::SetBase(Config::GFX_ENABLE_GPU_TEXTURE_DECODING, self.gpuTextureDecoding);

    // Fast Depth Calculation
    Config::SetBase(Config::GFX_FAST_DEPTH_CALC, self.fastDepthCalculation);

    // Disable Bounding Box (inverted logic - true means disable, false means enable)
    Config::SetBase(Config::GFX_HACK_BBOX_ENABLE, !self.disableBoundingBox);

    // Save Texture Cache to State
    Config::SetBase(Config::GFX_SAVE_TEXTURE_CACHE_TO_STATE, self.saveTextureCacheToState);

    // Vertex Rounding
    Config::SetBase(Config::GFX_HACK_VERTEX_ROUNDING, self.vertexRounding);

    // VI Skip — mirror the iCube re-baseline: the legacy bool stays OFF; the tri-state mode is
    // what the runtime actually reads (CoreTimingManager::GetVISkip supersedes the bool). Auto is
    // bounded catch-up; legacy On can pin permanently and starve vblank IRQs on the lean CIR.
    Config::SetBase(Config::GFX_HACK_VI_SKIP, false);
    Config::SetBase(Config::GFX_HACK_VI_SKIP_MODE,
                    self.viSkipMode == 0 ? TriState::Off :
                    (self.viSkipMode == 1 ? TriState::On : TriState::Auto));

    // === SHADER SETTINGS ===

    // Shader Compilation Mode
    Config::SetBase(Config::GFX_SHADER_COMPILATION_MODE, (ShaderCompilationMode)self.shaderCompilationMode);

    // Wait for Shaders
    Config::SetBase(Config::GFX_WAIT_FOR_SHADERS_BEFORE_STARTING, self.waitForShaders);

    // Shader compiler threads (enforce safe limits matching DolphiniOS defaults)
    const int hw = (int)[[NSProcessInfo processInfo] processorCount];
    const int threads = std::max(1, std::min(2, hw - 1));
    Config::SetBase(Config::GFX_SHADER_COMPILER_THREADS, threads);
    Config::SetBase(Config::GFX_SHADER_PRECOMPILER_THREADS, threads);

    // Async Present (enabled for performance on iOS, matching DolphiniOS defaults)
    Config::SetBase(Config::GFX_ASYNC_PRESENT, true);

    // === ANTI-ALIASING ===

    // MSAA
    if (self.gsPreference == 0) { // Vulkan supports MSAA better
        Config::SetBase(Config::GFX_MSAA, self.msaa);
        Config::SetBase(Config::GFX_SSAA, self.ssaa);
    } else {
        Config::SetBase(Config::GFX_MSAA, self.msaa > 0 ? self.msaa : 1);
        Config::SetBase(Config::GFX_SSAA, false); // SSAA typically not supported on OpenGL/Metal on iOS
    }

    // === CPU/EMULATION SETTINGS ===

    // CPU Core with JIT detection and fallback
    int8_t effectiveCpuType = self.cpuType;

    // JIT availability check - if user wants JIT but it's not available, fall back
    bool jitAvailable = [self checkJITAvailable];
    if (self.cpuType == 2) {
        if (!jitAvailable) {
            WLOG(@"⚠️ JIT requested but not available. Falling back to Cached Interpreter for better performance than Interpreter.");
            effectiveCpuType = 1; // Fall back to CachedInterpreter
        } else {
            ILOG(@"✅ JIT is available and will be used for maximum performance.");
        }
    }

    // Force software vertex loader when JIT is unavailable — the ARM64 vertex loader
    // also uses JIT code generation and will crash on jitless devices
    if (!jitAvailable) {
        Config::SetBase(Config::GFX_VERTEX_LOADER_TYPE, VertexLoaderType::Software);
        WLOG(@"⚠️ Vertex Loader: Using software fallback (no JIT)");
    }

    if (effectiveCpuType == 0) {
        Config::SetBase(Config::MAIN_CPU_CORE, PowerPC::CPUCore::Interpreter);
        ILOG(@"🐌 CPU Core: Interpreter (Slowest, Most Compatible)");
    } else if (effectiveCpuType == 1) {
        Config::SetBase(Config::MAIN_CPU_CORE, PowerPC::CPUCore::CachedInterpreter);
        ILOG(@"⚡ CPU Core: Cached Interpreter (Balanced Performance)");
    } else if (effectiveCpuType == 2) {
#if defined(__x86_64__)
        Config::SetBase(Config::MAIN_CPU_CORE, PowerPC::CPUCore::JIT64);
        ILOG(@"🚀 CPU Core: JIT64 (Maximum Performance)");
#else
        Config::SetBase(Config::MAIN_CPU_CORE, PowerPC::CPUCore::JITARM64);
        ILOG(@"🚀 CPU Core: JITARM64 (Maximum Performance)");
#endif
    } else if (effectiveCpuType == 3) {
        // CachedInterpreterIR (enum value 6 on the re-baseline core). static_cast because the
        // current submodule's PowerPC::CPUCore enum predates it; on such cores Dolphin's engine
        // selection falls back to CachedInterpreter for unknown values — safe both ways.
        Config::SetBase(Config::MAIN_CPU_CORE, static_cast<PowerPC::CPUCore>(6));
        ILOG(@"⚡ CPU Core: Cached Interpreter (IR)");
    }

    self.jitActive = (effectiveCpuType == 2);

    // CPU Overclock
    float clockMultiplier = self.cpuOClock / 100.0f;
    Config::SetBase(Config::MAIN_OVERCLOCK, clockMultiplier);
    Config::SetBase(Config::MAIN_OVERCLOCK_ENABLE, clockMultiplier != 1.0f);

    // Dual Core
    Config::SetBase(Config::MAIN_CPU_THREAD, self.dualCore);

    // Idle Skipping
    Config::SetBase(Config::MAIN_SYNC_ON_SKIP_IDLE, self.idleSkipping);

    // Fast Memory — mirror iCube: write BOTH fastmem and the arena, gated on actual device
    // availability (jitless devices must land false/false; the old code never wrote false and
    // never touched the arena, leaving stale ini values to disagree with the device).
    {
        const bool fastmem = self.fastMemory && can_enable_fastmem;
        Config::SetBase(Config::MAIN_FASTMEM, fastmem);
        Config::SetBase(Config::MAIN_FASTMEM_ARENA, fastmem);
    }

    // Cheats
    Config::SetBase(Config::MAIN_ENABLE_CHEATS, self.enableCheatCode);

        // === ADVANCED EMULATION SETTINGS ===

    // VI Overclock (frequency override)
    if (self.enableVBIOverride) {
        // Map percentage (4–501%) to factor for MAIN_VI_OVERCLOCK
        float factor = self.vbiFrequencyRange / 100.0f;
        if (factor < 0.04f) factor = 0.04f;
        if (factor > 5.01f) factor = 5.01f;
        Config::SetBase(Config::MAIN_VI_OVERCLOCK_ENABLE, true);
        Config::SetBase(Config::MAIN_VI_OVERCLOCK, factor);
    } else {
        Config::SetBase(Config::MAIN_VI_OVERCLOCK_ENABLE, false);
        Config::SetBase(Config::MAIN_VI_OVERCLOCK, 1.0f);
    }

    // Memory Management Unit
    Config::SetBase(Config::MAIN_MMU, self.enableMMU);

    // Change discs automatically (multi-disc games)
    Config::SetBase(Config::MAIN_AUTO_DISC_CHANGE, self.autoDiscChange);

    // Fast Disc Speed (faster loading, skip disc read delays)
    Config::SetBase(Config::MAIN_FAST_DISC_SPEED, self.fastDiscSpeed);

    // Accurate NaN emulation (slower)
    Config::SetBase(Config::MAIN_ACCURATE_NANS, self.accurateNaNs);

    // Accurate CPU Cache (slower but more compatible)
    Config::SetBase(Config::MAIN_ACCURATE_CPU_CACHE, self.accurateCPUCache);

    // Bypass Instruction Cache
    Config::SetBase(Config::MAIN_DISABLE_ICACHE, self.disableICache);

    // Fast Floating Point (Cached Interpreter optimization)
    Config::SetBase(Config::MAIN_FP_FAST, self.fastFP);

    // DCBZ Hack (skip data cache block zero for performance)
    Config::SetBase(Config::MAIN_LOW_DCBZ_HACK, self.dcbzHack);

    // Relaxed Idle Loop Detection (better performance without JIT)
    Config::SetBase(Config::MAIN_RELAXED_IDLE_DETECTION, self.relaxedIdleDetection);

    // Fast-Forward CTR Idle Loops (better performance without JIT)
    Config::SetBase(Config::MAIN_FAST_FORWARD_CTR_IDLE, self.fastForwardCTRIdle);

    // iCube Cached Interpreter flags, keyed by their [Core] ini name. Written through an inline
    // Config::Info so this compiles against cores without the MAIN_CIR_* symbols; Location lookups
    // are case-insensitive, so these land on the core's own flags.
    for (NSString *key in self.cirFlags) {
        Config::SetBase(Config::Info<bool>{{Config::System::Main, "Core", key.UTF8String}, false},
                        self.cirFlags[key].boolValue);
    }
    // Diagnostics
    Config::SetBase(Config::Info<bool>{{Config::System::Main, "Core", "CIRCacheLoopFFValidate"}, false},
                    self.cirCacheLoopFFValidate);
    Config::SetBase(Config::Info<bool>{{Config::System::Main, "Core", "StallMetrics"}, true},
                    self.stallMetrics);

    // GPU Sync with CPU - user-configurable (disabled by default for performance)
    Config::SetBase(Config::MAIN_SYNC_GPU, self.syncGPU);

    // Speed Limit
    if (self.speedLimit == 0) {
        Config::SetBase(Config::MAIN_EMULATION_SPEED, 0.0f); // Unlimited
    } else {
        float speedMultiplier = self.speedLimit / 100.0f;
        Config::SetBase(Config::MAIN_EMULATION_SPEED, speedMultiplier);
    }

    // Fallback Region
    Config::SetBase(Config::MAIN_FALLBACK_REGION, (DiscIO::Region)self.fallbackRegion);

    // === AUDIO SETTINGS ===

    // Audio Backend
    // Value 0 used to be Cubeb; Core Audio is iCube's iOS/tvOS backend and leaves Provenance's
    // AVAudioSession alone (AVAudioEngine sets the session to Playback).
    // Dolphin owns its output instead of supplying surround samples to the frontend ring.
    // Leave explicit Null and OpenAL selections alone.
    const bool spatial = [_frontendOutput isEqualToString:@"spatial"];
    const bool surround = spatial || [_frontendOutput isEqualToString:@"surround"];
    NSString *rack = _frontendChain ?: @"";
    if (self.audioBackend == 1) {
        Config::SetBase(Config::MAIN_AUDIO_BACKEND, std::string(BACKEND_OPENAL));
    } else if (self.audioBackend == 2) {
        Config::SetBase(Config::MAIN_AUDIO_BACKEND, std::string(BACKEND_NULLSOUND));
    } else if (self.audioBackend == 3 || _frontendLiveEffects || surround || rack.length > 0) {
        Config::SetBase(Config::MAIN_DPL2_DECODER, surround);
        Config::SetBase(Config::MAIN_AUDIO_SPATIAL, spatial);
        Config::SetBase(Config::MAIN_AUDIO_SPATIAL_HEAD_TRACKING, spatial && _frontendTracking);
        Config::SetBase(Config::MAIN_AUDIO_AU_CHAIN, std::string(rack.UTF8String));
        Config::SetBase(Config::MAIN_AUDIO_BACKEND, std::string("AVAudioEngine"));
    } else {
        Config::SetBase(Config::MAIN_AUDIO_BACKEND, std::string(BACKEND_COREAUDIO));
    }

    // Audio stretching setting removed in modern Dolphin; do not set MAIN_AUDIO_STRETCH

    // Volume (handled by the audio system)
    Config::SetBase(Config::MAIN_AUDIO_VOLUME, self.volume);

    // === SYSTEM SETTINGS ===

    // Skip GameCube IPL/BIOS
    Config::SetBase(Config::MAIN_SKIP_IPL, self.skipIPL);

    // Wii Language
    Config::SetBase(Config::SYSCONF_LANGUAGE, self.wiiLanguage);

    // === SYSTEM CONFIGURATION ===

    // SDCard (always enabled for compatibility)
    Config::SetBase(Config::MAIN_WII_SD_CARD, true);
    Config::SetBase(Config::MAIN_ALLOW_SD_WRITES, true);



    // DSP emulation mode (HLE = faster, LLE = more accurate)
    Config::SetBase(Config::MAIN_DSP_HLE, self.dspHLE);
    // DSP threading (separate thread = better performance, may cause audio desync)
    Config::SetBase(Config::MAIN_DSP_THREAD, self.dspThread);
    Core::SetIsThrottlerTempDisabled(false);

    // === DEBUG AND LOGGING ===

    // Debug Settings
    Config::SetBase(Config::MAIN_ENABLE_DEBUGGING, self.enableLogging);

    // === iOS OPTIMIZATIONS ===

    // iOS Power Management
    Config::SetBase(Config::MAIN_ANALYTICS_ENABLED, false); // Disable analytics for privacy/performance

    // Wiimote settings optimized for iOS
    // Note: SYSCONF_WIIMOTE_MOTOR is configured in setupHapticFeedback based on device capability and user preference
    Config::SetBase(Config::MAIN_WII_KEYBOARD, false);
    Config::SetBase(Config::MAIN_WIIMOTE_CONTINUOUS_SCANNING, false);
    Config::SetBase(Config::MAIN_BLUETOOTH_PASSTHROUGH_ENABLED, false);

    // Social features disabled
    Discord::SetDiscordPresenceEnabled(false);

    // Alerts disabled for iOS
    Common::SetEnableAlert(false);
}

#pragma mark - Running
- (void)setupEmulation {
    // CRITICAL: Reset all static/global state to prevent iOS dynamic library issues
    ResetDolphinStaticState();

    NSError *error;
    NSFileManager *fm = [[NSFileManager alloc] init];
    NSString* saveDirectory = [self.batterySavesPath stringByAppendingPathComponent:@"../DolphinData" ];

    // Copy Sys Bundle
    NSString *sysPath = PVDolphinResourcePath(@"Sys");
    if (![fm fileExistsAtPath: saveDirectory]) {
        if(![fm copyItemAtPath:sysPath toPath:saveDirectory error:&error]) {
            ELOG(@"Error copying the sys files: %@", [error description]);
        }
    }

    // Copy Wii Files (needed to boot some games)
    NSString *wiiPath = PVDolphinResourcePath(@"Sys/Wii");
    NSString* wiiDestDirectory = [self.batterySavesPath stringByAppendingPathComponent:@"../DolphinData/Wii" ];
    [self syncResources:wiiPath to:wiiDestDirectory overWrite:false];

    // Copy gecko code handler from resource bundle
    NSString *filePath = PVDolphinResourcePath(@"Sys/codehandler.bin");
    NSString *codeHandler = [saveDirectory stringByAppendingPathComponent:@"codehandler.bin"];
    if (![fm fileExistsAtPath: codeHandler]) {
        if(![fm copyItemAtPath:filePath toPath:codeHandler error:&error]) {
            ELOG(@"Error copying the gecko handler: %@", [error description]);
        }
    }
    user_dir = std::string([saveDirectory UTF8String]);
    Common::RegisterMsgAlertHandler(&MsgAlert);
    UICommon::SetUserDirectory(user_dir);
    UICommon::CreateDirectories();

    // CRITICAL: Shutdown UICommon first to prevent deadlock on second load
    // UICommon::Init() has static state that must be cleaned up between sessions
    try {
        UICommon::Shutdown();
        ILOG(@"🐬 [SETUP] UICommon shutdown completed");
    } catch (...) {
        ELOG(@"🐬 [SETUP] UICommon shutdown failed or was not initialized - continuing");
    }

    UICommon::Init();
    ILOG(@"🐬 [SETUP] UICommon initialized, User Directory set to '%s'", user_dir.c_str());

    // Initialize logging system EARLY - before any other configuration
    Common::Log::LogManager::Init();

    // Apply critical settings immediately after Dolphin initialization
    // This ensures BIOS skip is set before any game loading attempts
    [self parseOptions];  // Parse options FIRST to get current enableLogging value
    Config::Load();

    // Configure logging to output to iOS console AFTER parsing options
    if (self.enableLogging) {
        ILOG(@"🐬 Dolphin Debug Logging ENABLED (user setting: %s)", self.enableLogging ? "true" : "false");
        Common::Log::LogManager::GetInstance()->SetConfigLogLevel(Common::Log::LogLevel::LINFO);
        Common::Log::LogManager::GetInstance()->SetEnable(Common::Log::LogType::OSREPORT, true);
        Common::Log::LogManager::GetInstance()->SetEnable(Common::Log::LogType::CORE, true);
        Common::Log::LogManager::GetInstance()->SetEnable(Common::Log::LogType::BOOT, true);
        Common::Log::LogManager::GetInstance()->SetEnable(Common::Log::LogType::VIDEO, true);
        Common::Log::LogManager::GetInstance()->SetEnable(Common::Log::LogType::AUDIO, true);
        // Enable console listener for iOS output
        Common::Log::LogManager::GetInstance()->EnableListener(Common::Log::LogListener::CONSOLE_LISTENER, true);
    } else {
        ILOG(@"🐬 Dolphin Debug Logging DISABLED (user setting: %s)", self.enableLogging ? "true" : "false");
        Common::Log::LogManager::GetInstance()->SetConfigLogLevel(Common::Log::LogLevel::LERROR);
        Common::Log::LogManager::GetInstance()->EnableListener(Common::Log::LogListener::CONSOLE_LISTENER, false);
    }

    // CRITICAL: Skip GameCube BIOS - must be set early to prevent BIOS loading errors
    Config::SetBase(Config::MAIN_SKIP_IPL, self.skipIPL);
    ILOG(@"GameCube BIOS skip set to: %s", self.skipIPL ? "true" : "false");
    NSString *configPath = PVDolphinResourcePath(@"Config");
    NSString *configDirectory = [self.batterySavesPath stringByAppendingPathComponent:@"../DolphinData/Config" ];
    [self syncResources:configPath to:configDirectory overWrite:true];
}
- (void)syncResource:(NSString*)from to:(NSString*)to {
    if (!from)
        return;
    DLOG(@"Syncing %@ to %@", from, to);
    NSError *error;
    NSFileManager *fm = [[NSFileManager alloc] init];
    NSData *fileData = [NSData dataWithContentsOfFile:from];
    [fileData writeToFile:to atomically:NO];
}
- (void)syncResources:(NSString*)from to:(NSString*)to overWrite:(bool)overwrite{
    if (!from)
        return;
    DLOG(@"Syncing %@ to %@", from, to);
    NSError *error;
    NSFileManager *fm = [[NSFileManager alloc] init];
    NSArray* files = [fm contentsOfDirectoryAtPath:from error:&error];
    if (![fm fileExistsAtPath: to]) {
        [fm createDirectoryAtPath:to withIntermediateDirectories:true attributes:nil error:nil];
    }
    for (NSString *file in files) {
        NSString *src=  [NSString stringWithFormat:@"%@/%@", from, file];
        NSString *dst = [NSString stringWithFormat:@"%@/%@", to, file];
        DLOG(@"Syncing %@ %@", src, dst);
        if (overwrite) {
            [self syncResource:src to:dst];
        } else if (![fm fileExistsAtPath: dst]) {
            [fm copyItemAtPath:src toPath:dst error:nil];
        }
    }
}
- (void)setRenderLayer:(CAMetalLayer *)layer {
    m_external_render_layer = layer;
    DLOG(@"🐬 [DEBUG] External render layer set: %@, drawableSize: %.0fx%.0f",
          layer, layer.drawableSize.width, layer.drawableSize.height);
}

- (void)startVM:(UIView *)view {
    ILOG(@"Starting VM\n");
    m_view=view;
    // Ensure core is stopped (otherwise game lags)
    Core::Stop(Core::System::GetInstance());
    while (Core::GetState(Core::System::GetInstance()) != Core::State::Uninitialized) {
        sleep(1);
    }
    [NSThread detachNewThreadSelector:@selector(startDolphin) toTarget:self withObject:nil];
}

- (void)startDolphin {
    DLOG(@"🐬 [DEBUG] startDolphin: Beginning Dolphin initialization");
    std::unique_lock<std::mutex> guard(s_host_identity_lock);
    __block WindowSystemInfo wsi;
    wsi.type = WindowSystemType::iOS;
    wsi.display_connection = nullptr;
    dispatch_sync(dispatch_get_main_queue(), ^{
        // Use externally-provided render layer if set, otherwise fall back to view.layer
        // The external layer gives us full control over dimensions for proper orientation support
        if (m_external_render_layer) {
            wsi.render_surface = (__bridge void*)m_external_render_layer;
            DLOG(@"🐬 [DEBUG] Using external render layer for rendering, drawableSize: %.0fx%.0f",
                  m_external_render_layer.drawableSize.width, m_external_render_layer.drawableSize.height);
        } else {
            wsi.render_surface = (__bridge void*)m_view.layer;
            DLOG(@"🐬 [DEBUG] Using view.layer for rendering");
        }
    });
    wsi.render_surface_scale = [UIScreen mainScreen].scale;
    _bootWSI = wsi;
    _hasBootWSI.store(true);
    DLOG(@"🐬 [DEBUG] WindowSystemInfo configured for iOS");

    VideoBackendBase::ActivateBackend(Config::Get(Config::MAIN_GFX_BACKEND));
    DLOG(@"🐬 [DEBUG] Using GFX backend: %s", Config::Get(Config::MAIN_GFX_BACKEND).c_str());

    // Initialize ControllerInterface for iOS input backend
    g_controller_interface.Initialize(wsi);
    DLOG(@"🐬 [DEBUG] ControllerInterface initialized for iOS input backend");

    std::string gamePath=std::string([_romPath UTF8String]);
    std::vector<std::string> normalized_game_paths;
    normalized_game_paths.push_back(gamePath);
    DLOG(@"🐬 [DEBUG] Game path: %s", gamePath.c_str());

    [self setupControllers];
    DLOG(@"🐬 [DEBUG] Controllers setup complete");

    DLOG(@"🐬 [DEBUG] Attempting to boot game...");
    if (!BootManager::BootCore(Core::System::GetInstance(), BootParameters::GenerateFromFile(normalized_game_paths), wsi))
    {
        ELOG(@"🐬 [ERROR] Could not boot %s", [_romPath UTF8String]);
        return;
    }
    DLOG(@"🐬 [DEBUG] BootCore succeeded, setting up audio...");

    AudioCommon::SetSoundStreamRunning(Core::System::GetInstance(), true);
    DLOG(@"🐬 [DEBUG] Audio stream started, waiting for core to start...");

    while (Core::GetState(Core::System::GetInstance()) == Core::State::Starting && !Core::IsRunning(Core::System::GetInstance()))
    {
        DLOG(@"🐬 [DEBUG] Core state: Starting, waiting...");
        Common::SleepCurrentThread(100);
    }
    _isInitialized = true;
    [self refreshNativeEffects];
    _isOff = false;
    ILOG(@"🐬 [SUCCESS] VM Started! Core state: %d, IsRunning: %s",
          (int)Core::GetState(Core::System::GetInstance()),
          Core::IsRunning(Core::System::GetInstance()) ? "YES" : "NO");

    DLOG(@"🐬 [DEBUG] Entering main emulation loop...");
    int loopCount = 0;
    bool guardLocked = true; // Track guard state

    while (_isInitialized)
    {
        if (guardLocked) {
            guard.unlock();
            guardLocked = false;
        }

        // Log every 60 iterations (roughly once per second at 60 FPS)
        #ifdef DEBUG
        if (loopCount % 60 == 0) {
            DLOG(@"🐬 [DEBUG] Emulation loop iteration %d, Core state: %d, IsRunning: %s",
                  loopCount,
                  (int)Core::GetState(Core::System::GetInstance()),
                  Core::IsRunning(Core::System::GetInstance()) ? "YES" : "NO");
        }
        loopCount++;
        #endif

        // Wait for events with timeout to prevent indefinite blocking
        if (s_update_main_frame_event.WaitFor(std::chrono::milliseconds(16))) {
            // Event received, process jobs
            if (!guardLocked) {
                guard.lock();
                guardLocked = true;
            }
            Core::HostDispatchJobs(Core::System::GetInstance());
        } else {
            // Timeout - continue emulation loop anyway
            if (!guardLocked) {
                guard.lock();
                guardLocked = true;
            }
            Core::HostDispatchJobs(Core::System::GetInstance());

            // Manually trigger frame update if emulation is running
            if (Core::IsRunning(Core::System::GetInstance())) {
                // Signal the event to keep the loop active
                s_update_main_frame_event.Set();
            }
        }
    }

    // CRITICAL: Ensure guard is unlocked before method exits
    if (guardLocked) {
        guard.unlock();
        guardLocked = false;
        DLOG(@"🐬 [DEBUG] Guard unlocked before startDolphin method exit");
    }

    _isOff=true;
}

- (void)startEmulation {
    _isShuttingDownForViewport = NO;
    _emulationShuttingDown.store(false);
    _hasBootWSI.store(false);  // startDolphin captures it again for this run.
    self.skipEmulationLoop = true;  // Dolphin handles its own emulation loop
    [self installFrameEndHook];
    [self prepareAudio];
    [self setupEmulation];

    [self setOptionValues];
    [self setupView];
    [super startEmulation];
}

- (void)setPauseEmulation:(BOOL)flag {
    Core::State state = flag ? Core::State::Paused : Core::State::Running;
    Core::SetState(Core::System::GetInstance(), state);
    [super setPauseEmulation:flag];
    if (!flag) [self refreshNativeEffects];
}

- (void)setGameSpeed:(GameSpeed)gameSpeed {
    [super setGameSpeed:gameSpeed];
    // The superclass only adjusts framerateMultiplier — the FRONTEND's loop pacing — which does
    // nothing for Dolphin: it runs its own EmuThread and throttles internally via
    // MAIN_EMULATION_SPEED. Drive the real throttle on the CurrentRun layer (session-scoped, so
    // it never pollutes the persisted base config) and mirror the superclass's multipliers.
    if (!_isInitialized)
        return;
    float speed;
    switch (gameSpeed) {
        case GameSpeedVerySlow: speed = 0.25f; break;
        case GameSpeedSlow:     speed = 0.5f;  break;
        case GameSpeedFast:     speed = 2.0f;  break;
        case GameSpeedVeryFast: speed = 0.0f;  break;  // unthrottled — run as fast as the core can
        case GameSpeedNormal:
        default:
            // Back to the user's configured speed limit (mirrors setOptionValues' mapping).
            speed = (self.speedLimit == 0) ? 0.0f : (self.speedLimit / 100.0f);
            break;
    }
    Config::SetCurrent(Config::MAIN_EMULATION_SPEED, speed);
    ILOG(@"🎮 Game speed -> %ld (MAIN_EMULATION_SPEED=%.2f)", (long)gameSpeed, speed);
}

/// Runs `frameCompletedHandler` on the CPU thread at the end of each emulated
/// field. Replaces any earlier registration.
- (void)installFrameEndHook {
    __weak PVDolphinCoreBridge *weakSelf = self;
    _frameEndHook = Core::System::GetInstance().GetVideoEvents().vi_end_field_event.Register(
        [weakSelf, fields = uint32_t{0}]() mutable {
            if (++fields % kPVDolphinAspectSampleFieldInterval == 0) {
                [weakSelf sampleGameDisplayAspect];
            }
            void (^frameCompleted)(void) = weakSelf.frameCompletedHandler;
            if (frameCompleted) {
                frameCompleted();
            }
        });
}

- (void)stopEmulation {
    // No netplay reboot boots after this. One already inside BootCore finishes
    // first (it holds the mutex), and the Core::Stop below stops that game.
    {
        std::lock_guard<std::mutex> lock(_netplayBootMutex);
        _emulationShuttingDown.store(true);
        _hasBootWSI.store(false);
    }
    // First, before Core::Stop and the memory Shutdown(): the reset waits for an
    // in-flight callback, so nothing reads MEM1/MEM2 after this line.
    _frameEndHook.reset();
    _isShuttingDownForViewport = YES;
    [super stopEmulation];
    [[NSNotificationCenter defaultCenter] removeObserver:self];

    // Stop motion updates to save battery
    [self stopMotionUpdates];

    self.shouldStop = YES;
    _isInitialized = false;
    g_controller_interface.Shutdown();
    Core::SetState(Core::System::GetInstance(), Core::State::Running);
    Core::System::GetInstance().GetProcessorInterface().PowerButton_Tap();
    Core::Stop(Core::System::GetInstance());
    s_update_main_frame_event.Set();
    while (Core::System::GetInstance().GetCPU().GetState() != CPU::State::PowerDown ||
           Core::GetState(Core::System::GetInstance()) != Core::State::Uninitialized ||
           _isInitialized) {
        Common::SleepCurrentThread(20);
    }
    Core::System::GetInstance().GetMemory().ShutdownFastmemArena();
    Core::System::GetInstance().GetMemory().Shutdown();
    Core::System::GetInstance().GetPowerPC().Shutdown();
    g_video_backend->Shutdown();

    // CRITICAL: Ensure host identity lock is unlocked before cleanup
    try {
        s_host_identity_lock.unlock();
        ILOG(@"🐬 [STOP] Host identity lock unlocked during stopEmulation");
    } catch (...) {
        ELOG(@"🐬 [STOP] Host identity lock was already unlocked or exception occurred");
    }

    [m_view removeFromSuperview];
    [m_view_controller dismissViewControllerAnimated:NO completion:nil];
    m_gl_layer = nullptr;
    m_metal_layer = nullptr;
    m_view_controller = nullptr;
    m_view=nullptr;
    AudioCommon::ShutdownSoundStream(Core::System::GetInstance());

    // CRITICAL: Shutdown UICommon before resetting state
    try {
        UICommon::Shutdown();
        ILOG(@"🐬 [STOP] UICommon shutdown completed in stopEmulation");
    } catch (...) {
        ELOG(@"🐬 [STOP] UICommon shutdown failed in stopEmulation - continuing");
    }

    // Reset all static/global state for next load
    ResetDolphinStaticState();
}
/// Haptic feedback is now handled automatically by Dolphin's Motor output system
/// See setupHapticFeedback method in Controls for implementation

/// JIT availability detection
/// Supports multiple JIT enablement paths including:
///   - iOS Simulator (always available)
///   - Xcode debugging / AltStore / SideStore (debugger attach path)
///   - iOS/tvOS 14.2+ cs_allow_jit entitlement (used by JIT enabler apps like StikJIT)
///   - iOS/tvOS 17+ native JIT entitlement (com.apple.security.cs.allow-jit)
///   - iOS/tvOS 26+ MAP_JIT kernel relaxation for entitled apps
-(BOOL)checkJITAvailable {
#if TARGET_OS_SIMULATOR
    // JIT is always available on iOS Simulator
    return YES;
#else
    // Robust JIT check: actually try to write and execute code in a MAP_JIT page.
    // This catches cases where MAP_JIT allocation succeeds but execution fails
    // (e.g., iOS 26 TXM devices without StikDebug, missing entitlements, etc.)

    void *testPage = mmap(nullptr, PAGE_SIZE, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS | MAP_JIT, -1, 0);
    if (testPage == MAP_FAILED) {
        WLOG(@"⚠️ JIT: MAP_JIT allocation failed — no JIT support");
        return NO;
    }

    // Write a minimal ARM64 function: "mov w0, #1; ret" (returns 1)
    // 0x52800020 = mov w0, #1
    // 0xD65F03C0 = ret
    uint32_t code[] = { 0x52800020, 0xD65F03C0 };

    // pthread_jit_write_protect_np removed from iOS 26+ / tvOS SDKs — use dlsym
    typedef void (*pjwpnp_t)(int);
    pjwpnp_t pjwpnp = (pjwpnp_t)dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
    if (pjwpnp) pjwpnp(false);  // writable
    memcpy(testPage, code, sizeof(code));
    if (pjwpnp) pjwpnp(true);   // executable

    // Make the page executable
    if (mprotect(testPage, PAGE_SIZE, PROT_READ | PROT_EXEC) != 0) {
        WLOG(@"⚠️ JIT: mprotect to RX failed — no JIT execution support");
        munmap(testPage, PAGE_SIZE);
        return NO;
    }

    // Clear instruction cache
    sys_icache_invalidate(testPage, sizeof(code));

    // Try to actually execute the JIT code using signal handling to catch crashes.
    // Hardware JIT failures produce SIGTRAP (brk), SIGBUS, or SIGSEGV — not ObjC exceptions.
    typedef int (*JITTestFunc)(void);
    JITTestFunc testFunc = (JITTestFunc)testPage;

    // Save old signal handlers
    struct sigaction oldTrap, oldBus, oldSegv;
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sigemptyset(&sa.sa_mask);

    // Use a volatile flag — signal handler sets it, main code checks it
    static volatile sig_atomic_t s_jit_signal_caught = 0;
    s_jit_signal_caught = 0;

    static jmp_buf s_jit_test_jmpbuf;

    sa.sa_handler = [](int sig) {
        s_jit_signal_caught = sig;
        longjmp(s_jit_test_jmpbuf, 1);
    };
    sa.sa_flags = 0; // No SA_RESTART — we want longjmp

    sigaction(SIGTRAP, &sa, &oldTrap);
    sigaction(SIGBUS, &sa, &oldBus);
    sigaction(SIGSEGV, &sa, &oldSegv);

    BOOL jitWorks = NO;
    if (setjmp(s_jit_test_jmpbuf) == 0) {
        int result = testFunc();
        jitWorks = (result == 1);
        if (jitWorks) {
            ILOG(@"✅ JIT: Verified — test code execution succeeded");
        } else {
            WLOG(@"⚠️ JIT: Test code returned unexpected result %d", result);
        }
    } else {
        WLOG(@"⚠️ JIT: Test code execution crashed with signal %d — JIT not usable", (int)s_jit_signal_caught);
        jitWorks = NO;
    }

    // Restore original signal handlers
    sigaction(SIGTRAP, &oldTrap, NULL);
    sigaction(SIGBUS, &oldBus, NULL);
    sigaction(SIGSEGV, &oldSegv, NULL);

    munmap(testPage, PAGE_SIZE);
    return jitWorks;
#endif
}

/// Check if the current process is being debugged
/// This is the primary way JIT becomes available on iOS devices via AltStore/SideStore/Xcode
-(BOOL)isProcessDebugged {
    int junk;
    int mib[4];
    struct kinfo_proc info;
    size_t size;

    info.kp_proc.p_flag = 0;

    mib[0] = CTL_KERN;
    mib[1] = KERN_PROC;
    mib[2] = KERN_PROC_PID;
    mib[3] = getpid();

    size = sizeof(info);
    junk = sysctl(mib, sizeof(mib) / sizeof(*mib), &info, &size, NULL, 0);
    assert(junk == 0);

    // Check if P_TRACED flag is set, indicating the process is being debugged
    return (info.kp_proc.p_flag & P_TRACED) != 0;
}

- (void)resetEmulation {
	Core::System::GetInstance().GetProcessorInterface().ResetButton_Tap();
}

- (void)refreshScreenSize {
    if (Core::IsRunningOrStarting(Core::System::GetInstance()) && g_presenter)
        g_presenter->ResizeSurface();
}
-(void) prepareAudio {
    NSError *error = nil;
    [[AVAudioSession sharedInstance]
     setCategory:AVAudioSessionCategoryAmbient
     mode:AVAudioSessionModeDefault
     options:AVAudioSessionCategoryOptionAllowBluetooth |
     AVAudioSessionCategoryOptionAllowAirPlay |
     AVAudioSessionCategoryOptionAllowBluetoothA2DP |
     AVAudioSessionCategoryOptionMixWithOthers
     error:&error];
    [[AVAudioSession sharedInstance] setActive:YES error:&error];
}
- (void)setupView {
	UIViewController *gl_view_controller = (UIViewController *)self.renderDelegate;
	auto screenBounds = [[UIScreen mainScreen] bounds];
    if (self.touchViewController) {
        UIViewController *gl_view_controller = (UIViewController *)self.renderDelegate;
        CGRect screenBounds = [[UIScreen mainScreen] bounds];
        if(self.gsPreference == 0)
        {
            DolphinVulkanViewController *cgsh_view_controller=[[PV_DOLPHIN_SWIFT_CLASS(DolphinVulkanViewController) alloc]
                                                               initWithResFactor:self.resFactor
                                                               videoWidth: self.videoWidth
                                                               videoHeight: self.videoHeight
                                                               core: self];
            m_metal_layer=(CAMetalLayer *)cgsh_view_controller.view.layer;
            m_view_controller=(UIViewController *)cgsh_view_controller;
            m_view=cgsh_view_controller.view;
            m_view.contentMode = UIViewContentModeScaleToFill;
        } else if(self.gsPreference == 1) {
            DolphinOGLViewController *cgsh_view_controller=[[PV_DOLPHIN_SWIFT_CLASS(DolphinOGLViewController) alloc]
                                                            initWithResFactor:self.resFactor
                                                            videoWidth: self.videoWidth
                                                            videoHeight: self.videoHeight
                                                            core: self];
            m_gl_layer=(CAEAGLLayer *)cgsh_view_controller.view.layer;
            m_view_controller=(UIViewController *)cgsh_view_controller;
            m_view=cgsh_view_controller.view;
            m_view.contentMode = UIViewContentModeScaleToFill;
        } else if(self.gsPreference == 2) {
            // Metal backend - reuse Vulkan view controller since both use CAMetalLayer
            DolphinVulkanViewController *cgsh_view_controller=[[PV_DOLPHIN_SWIFT_CLASS(DolphinVulkanViewController) alloc]
                                                               initWithResFactor:self.resFactor
                                                               videoWidth: self.videoWidth
                                                               videoHeight: self.videoHeight
                                                               core: self];
            m_metal_layer=(CAMetalLayer *)cgsh_view_controller.view.layer;
            m_view_controller=(UIViewController *)cgsh_view_controller;
            m_view=cgsh_view_controller.view;
            m_view.contentMode = UIViewContentModeScaleToFill;
        }

        m_view=m_view_controller.view;
        UIViewController *rootController = m_view_controller;
        [self.touchViewController.view addSubview:m_view];
        [self.touchViewController addChildViewController:rootController];
        [rootController didMoveToParentViewController:self.touchViewController];
        // Dolphin presents to its own layer, so the host's GPU view never draws a frame for
        // it. When both live in the same superview (tvOS, where the emulator view controller
        // is the host), sending the render view to the back left that opaque MTKView on top:
        // as soon as it presented a frame — at boot, or when the pause menu or a settings
        // sheet closed — it blacked out Dolphin, which kept rendering underneath. Stack the
        // render view just above the GPU view instead; the controls and toasts stay above.
        UIView *gpuView = gl_view_controller.isViewLoaded ? gl_view_controller.view : nil;
        if (gpuView.superview == self.touchViewController.view) {
            [self.touchViewController.view insertSubview:m_view aboveSubview:gpuView];
        } else {
            [self.touchViewController.view sendSubviewToBack:m_view];
        }
        [rootController.view setHidden:false];
        rootController.view.translatesAutoresizingMaskIntoConstraints = false;
        _renderViewConstraints = @[
            [rootController.view.topAnchor constraintEqualToAnchor:self.touchViewController.view.topAnchor],
            [rootController.view.bottomAnchor constraintEqualToAnchor:self.touchViewController.view.bottomAnchor],
            [rootController.view.leadingAnchor constraintEqualToAnchor:self.touchViewController.view.leadingAnchor],
            [rootController.view.trailingAnchor constraintEqualToAnchor:self.touchViewController.view.trailingAnchor],
        ];
        [NSLayoutConstraint activateConstraints:_renderViewConstraints];
        self.touchViewController.view.userInteractionEnabled=true;
        self.touchViewController.view.autoresizesSubviews=true;
        self.touchViewController.view.userInteractionEnabled=true;
#if !TARGET_OS_TV
        self.touchViewController.view.multipleTouchEnabled=true;
#endif
    } else {
        if(self.gsPreference == 0)
        {
            DolphinVulkanViewController *cgsh_view_controller=[[PV_DOLPHIN_SWIFT_CLASS(DolphinVulkanViewController) alloc]
                                                               initWithResFactor:self.resFactor
                                                               videoWidth: self.videoWidth
                                                               videoHeight: self.videoHeight
                                                               core: self];
            m_metal_layer=(CAMetalLayer *)cgsh_view_controller.view.layer;
            m_view_controller=(UIViewController *)cgsh_view_controller;
            m_view=cgsh_view_controller.view;
            m_view.contentMode = UIViewContentModeScaleToFill;
            [gl_view_controller addChildViewController:cgsh_view_controller];
            [cgsh_view_controller didMoveToParentViewController:gl_view_controller];
        } else if(self.gsPreference == 1) {
            DolphinOGLViewController *cgsh_view_controller=[[PV_DOLPHIN_SWIFT_CLASS(DolphinOGLViewController) alloc]
                                                            initWithResFactor:self.resFactor
                                                            videoWidth: self.videoWidth
                                                            videoHeight: self.videoHeight
                                                            core: self];
            m_gl_layer=(CAEAGLLayer *)cgsh_view_controller.view.layer;
            m_view_controller=(UIViewController *)cgsh_view_controller;
            m_view=cgsh_view_controller.view;
            m_view.contentMode = UIViewContentModeScaleToFill;
            [gl_view_controller addChildViewController:cgsh_view_controller];
            [cgsh_view_controller didMoveToParentViewController:gl_view_controller];
        } else if(self.gsPreference == 2) {
            // Metal backend - reuse Vulkan view controller since both use CAMetalLayer
            DolphinVulkanViewController *cgsh_view_controller=[[PV_DOLPHIN_SWIFT_CLASS(DolphinVulkanViewController) alloc]
                                                               initWithResFactor:self.resFactor
                                                               videoWidth: self.videoWidth
                                                               videoHeight: self.videoHeight
                                                               core: self];
            m_metal_layer=(CAMetalLayer *)cgsh_view_controller.view.layer;
            m_view_controller=(UIViewController *)cgsh_view_controller;
            m_view=cgsh_view_controller.view;
            m_view.contentMode = UIViewContentModeScaleToFill;
            [gl_view_controller addChildViewController:cgsh_view_controller];
            [cgsh_view_controller didMoveToParentViewController:gl_view_controller];
        }
        UIView *mtlView = [self.renderDelegate respondsToSelector:@selector(mtlView)] ? [(id)self.renderDelegate mtlView] : nil;
        if (mtlView) {
            mtlView.autoresizesSubviews=true;
            mtlView.clipsToBounds=true;
            [mtlView addSubview:m_view];
            _renderViewConstraints = @[
                [m_view.topAnchor constraintEqualToAnchor:mtlView.topAnchor constant:0],
                [m_view.leadingAnchor constraintEqualToAnchor:mtlView.leadingAnchor constant:0],
                [m_view.trailingAnchor constraintEqualToAnchor:mtlView.trailingAnchor constant:0],
                [m_view.bottomAnchor constraintEqualToAnchor:mtlView.bottomAnchor constant:0],
            ];
            [NSLayoutConstraint activateConstraints:_renderViewConstraints];
        } else {
            gl_view_controller.view.autoresizesSubviews=true;
            gl_view_controller.view.clipsToBounds=true;
            [gl_view_controller.view addSubview:m_view];
            _renderViewConstraints = @[
                [m_view.widthAnchor constraintGreaterThanOrEqualToAnchor:gl_view_controller.view.widthAnchor],
                [m_view.heightAnchor constraintGreaterThanOrEqualToAnchor:gl_view_controller.view.heightAnchor constant: 0],
                [m_view.topAnchor constraintEqualToAnchor:gl_view_controller.view.topAnchor constant:0],
                [m_view.leadingAnchor constraintEqualToAnchor:gl_view_controller.view.leadingAnchor constant:0],
                [m_view.trailingAnchor constraintEqualToAnchor:gl_view_controller.view.trailingAnchor constant:0],
                [m_view.bottomAnchor constraintEqualToAnchor:gl_view_controller.view.bottomAnchor constant:0],
            ];
            [NSLayoutConstraint activateConstraints:_renderViewConstraints];
        }
    }

    // A skin can be laid out before the core starts. Move the render view into place now,
    // before its first layout pass: the Vulkan/Metal view controller only boots the VM on a
    // non-empty layout, so it must never see a zero-size frame.
    if (_useCustomRenderViewLayout) {
        [self layoutRenderViewForSkin];
    }
}

#pragma mark - DeltaSkin viewport (EmulatorCoreViewportPositioning)

static BOOL PVDolphinIsUsableFrame(CGRect frame) {
    return !CGRectIsNull(frame) && !CGRectIsInfinite(frame) &&
           std::isfinite(frame.origin.x) && std::isfinite(frame.origin.y) &&
           std::isfinite(frame.size.width) && std::isfinite(frame.size.height) &&
           frame.size.width > 0 && frame.size.height > 0;
}

/// Pixel-aligns `frame` so the drawable maps 1:1 onto screen pixels.
static CGRect PVDolphinPixelAlignedFrame(CGRect frame, CGFloat scale) {
    return CGRectMake(floor(frame.origin.x * scale) / scale,
                      floor(frame.origin.y * scale) / scale,
                      floor(frame.size.width * scale) / scale,
                      floor(frame.size.height * scale) / scale);
}

/// The view a skinned render view lives in: the GPU view controller's Metal view (or its
/// root view). Hosting there, rather than in `touchViewController.view`, is what keeps the
/// game visible under a skin: the emulator VC re-stacks its GPU view directly below the
/// skin, which would cover a sibling render view, and its skin-swap cleanup removes every
/// other child view controller and subview.
- (UIView *)renderViewHost {
    UIViewController *renderVC = (UIViewController *)self.renderDelegate;
    if (![renderVC isKindOfClass:[UIViewController class]]) {
        return nil;
    }
    UIView *mtlView = [renderVC respondsToSelector:@selector(mtlView)] ? [(id)renderVC mtlView] : nil;
    return mtlView ?: renderVC.view;
}

/// Moves the render view (and its view controller) into `host`, dropping the full-screen
/// constraints `setupView` installed.
- (void)attachRenderViewToHost:(UIView *)host {
    if (_renderViewConstraints.count > 0) {
        [NSLayoutConstraint deactivateConstraints:_renderViewConstraints];
        _renderViewConstraints = nil;
    }
    m_view.translatesAutoresizingMaskIntoConstraints = YES;
    if (m_view.superview == host) {
        return;
    }

    UIViewController *renderVC = (UIViewController *)self.renderDelegate;
    if (m_view_controller && m_view_controller.parentViewController != renderVC) {
        [m_view_controller willMoveToParentViewController:nil];
        [m_view removeFromSuperview];
        [m_view_controller removeFromParentViewController];
        [renderVC addChildViewController:m_view_controller];
        [host addSubview:m_view];
        [m_view_controller didMoveToParentViewController:renderVC];
    } else {
        [host addSubview:m_view];
    }
    ILOG(@"Dolphin: render view now hosted in %@", host);
}

/// Converts a frame from the GPU view's superview (the space PVUI's skin frames use) into
/// `host` coordinates.
- (CGRect)hostFrameForSkinFrame:(CGRect)frame inHost:(UIView *)host {
    UIViewController *renderVC = (UIViewController *)self.renderDelegate;
    UIView *reference = renderVC.view.superview ?: renderVC.view;
    if (!reference || reference == host) {
        return frame;
    }
    return [host convertRect:frame fromView:reference];
}

/// Places the render view at the pending skin frame, or fills its host until one arrives.
- (void)layoutRenderViewForSkin {
    if (!m_view) {
        return;
    }
    UIView *host = [self renderViewHost];
    if (!host) {
        WLOG(@"Dolphin: no render host yet, keeping skin frame %@ pending", NSStringFromCGRect(_pendingCustomFrame));
        return;
    }
    [self attachRenderViewToHost:host];

    CGRect target;
    if (PVDolphinIsUsableFrame(_pendingCustomFrame)) {
        CGFloat scale = host.window.screen.scale ?: UIScreen.mainScreen.scale;
        target = PVDolphinPixelAlignedFrame([self hostFrameForSkinFrame:_pendingCustomFrame inHost:host], scale);
        m_view.autoresizingMask = UIViewAutoresizingNone;
    } else {
        target = host.bounds;
        m_view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    if (!PVDolphinIsUsableFrame(target)) {
        return;
    }
    [self setRenderViewFrame:target];
}

/// Applies `frame`. The Vulkan/Metal view controller resizes its layer and drawable, and
/// tells Dolphin to rebuild the surface, in `viewDidLayoutSubviews` on the next layout pass
/// (deliberately not forced here: the first pass is also what boots the VM). The GL view
/// has no such hook, so it is refreshed once that pass has run.
- (void)setRenderViewFrame:(CGRect)frame {
    m_view.hidden = NO;
    if (CGRectEqualToRect(m_view.frame, frame)) {
        return;
    }
    m_view.frame = frame;
    [m_view setNeedsLayout];
    if (self.gsPreference == 1) {
        __weak __typeof__(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf refreshScreenSize];
        });
    }
    ILOG(@"Dolphin: render view frame -> %@", NSStringFromCGRect(frame));
}

- (void)setUseCustomRenderViewLayout:(BOOL)enabled {
    if (_isShuttingDownForViewport) {
        return;
    }
    BOOL wasEnabled = _useCustomRenderViewLayout;
    _useCustomRenderViewLayout = enabled;
    if (!m_view) {
        // setupView reads the flag and the pending frame once the render view exists.
        return;
    }
    if (enabled) {
        if (!wasEnabled) {
            [self layoutRenderViewForSkin];
        }
        return;
    }

    // Skin removed: fill the render host again. The view stays in the host (re-attached if
    // a skin swap detached it), under the restored on-screen controller.
    _pendingCustomFrame = CGRectZero;
    UIView *host = [self renderViewHost];
    if (!host) {
        return;
    }
    [self attachRenderViewToHost:host];
    m_view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self setRenderViewFrame:host.bounds];
}

- (void)applyRenderViewFrameInTouchView:(CGRect)frame {
    if (_isShuttingDownForViewport) {
        return;
    }
    if (!PVDolphinIsUsableFrame(frame)) {
        WLOG(@"Dolphin: ignoring unusable skin frame %@", NSStringFromCGRect(frame));
        return;
    }
    _pendingCustomFrame = frame;
    if (_useCustomRenderViewLayout) {
        [self layoutRenderViewForSkin];
    }
}

- (BOOL)isShuttingDownForViewportUpdates {
    return _isShuttingDownForViewport;
}
-(void)optionUpdated:(NSNotification *)notification {
    NSDictionary *info = notification.userInfo;
    for (NSString* key in info.allKeys) {
        NSString *value=[info valueForKey:key];
        [self processOption:key value:value];
        printf("Received Option key:%s value:%s\n",key.UTF8String, value.UTF8String);
    }
}
-(void)processOption:(NSString *)key value:(NSString*)value {
    // Re-read ALL options into the bridge properties, then re-apply them to Dolphin Config.
    // This used to special-case exactly two keys (Multiplayer, Audio Volume) and silently DROP
    // every other change — nothing applied until the next game boot. (The volume path was also
    // stale: it re-applied without re-parsing.) Dolphin's config-changed callbacks pick up
    // live-applicable settings (FPS counter, graphics hacks, scale, ...) immediately;
    // requiresRestart options still land in config and take effect at next boot, as labeled.
    // Layer::Set is change-detecting, so unchanged keys don't spam OnConfigChanged.
    // Guard on a live core: with no game running, Dolphin's config layers may not exist yet
    // (boot applies options itself), and Config::SetBase would touch uninitialized state.
    if (!Core::IsRunning(Core::System::GetInstance()))
        return;
    [self parseOptions];
    [self setOptionValues];

    if ([key isEqualToString:@MAP_MULTIPLAYER]) {
        self.multiPlayer = [value isEqualToString:@"true"];
        [self setupControllers];  // port count changed — regenerate pad config
    }
}

@end

#pragma mark - Netplay reboot (PVDolphinCore+NetplayBoot.h)

@implementation PVDolphinCoreBridge (NetplayBoot)

- (dispatch_queue_t)netplayBootQueue {
    return _netplayBootQueue;
}

- (nullable NSString *)netplayROMPath {
    return _romPath;
}

- (BOOL)netplayRebootInProgress {
    return _netplayRebootInProgress.load();
}

- (void)performOnNetplayBootQueueAndWait:(dispatch_block_t)block {
    if (dispatch_get_specific(&kPVDolphinNetplayBootQueueKey) == &kPVDolphinNetplayBootQueueKey) {
        block();
    } else {
        dispatch_sync(_netplayBootQueue, block);
    }
}

// Stop and wait the way startVM does, without stopEmulation's teardown: the
// host loop in startDolphin keeps running (it only exits when _isInitialized
// drops), the render view and its layer stay, and Core::Init joins the old
// emu thread when the next game boots.
- (BOOL)netplayStopRunningGame {
    {
        std::lock_guard<std::mutex> lock(_netplayBootMutex);
        if (_emulationShuttingDown.load() || !_hasBootWSI.load()) {
            return NO;
        }
        _netplayRebootInProgress.store(true);
    }

    Core::System &system = Core::System::GetInstance();
    if (!Core::IsUninitialized(system)) {
        // The host usually starts from the pause menu. Mirror stopEmulation:
        // leave the paused state before stopping.
        if (Core::GetState(system) == Core::State::Paused) {
            Core::SetState(system, Core::State::Running);
        }
        Core::Stop(system);
    }

    const auto deadline = std::chrono::steady_clock::now() + kPVDolphinNetplayStopTimeout;
    while (!Core::IsUninitialized(system)) {
        if (_emulationShuttingDown.load()) {
            _netplayRebootInProgress.store(false);
            return NO;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            ELOG(@"[Dolphin Netplay] The running game didn't stop within %lld s.",
                 (long long)kPVDolphinNetplayStopTimeout.count());
            _netplayRebootInProgress.store(false);
            return NO;
        }
        Common::SleepCurrentThread(10);
    }
    return YES;
}

- (BOOL)netplayBootGameAtPath:(const std::string &)path
                      session:(std::unique_ptr<BootSessionData>)session {
    _netplayGameBooted = [self _bootGameAtPath:path session:std::move(session)];
    return _netplayGameBooted;
}

/// Boots on the original surface and lowers `netplayRebootInProgress`.
- (BOOL)_bootGameAtPath:(const std::string &)path
                session:(std::unique_ptr<BootSessionData>)session {
    BOOL booted = NO;
    {
        std::lock_guard<std::mutex> lock(_netplayBootMutex);
        if (!_emulationShuttingDown.load() && _hasBootWSI.load()) {
            Core::System &system = Core::System::GetInstance();
            BootSessionData data = session ? std::move(*session) : BootSessionData();
            booted = BootManager::BootCore(system, BootParameters::GenerateFromFile(path, std::move(data)),
                                           _bootWSI);
            if (booted) {
                AudioCommon::SetSoundStreamRunning(system, true);
            }
        }
    }
    _netplayRebootInProgress.store(false);
    if (booted) {
        [self restoreRuntimeStateAfterReboot];
    } else {
        ELOG(@"[Dolphin Netplay] Couldn't boot %s.", path.c_str());
        [PVOSDNotification postMessage:@"Dolphin couldn't boot the game" type:PVOSDTypeError duration:5.0];
    }
    return booted;
}

/// Waits (bounded) until `predicate` holds or the emulator starts shutting down.
- (BOOL)waitForNetplayCondition:(bool (^)(void))predicate {
    const auto deadline = std::chrono::steady_clock::now() + kPVDolphinNetplayStopTimeout;
    while (!predicate()) {
        if (_emulationShuttingDown.load() || std::chrono::steady_clock::now() >= deadline) {
            return NO;
        }
        Common::SleepCurrentThread(10);
    }
    return YES;
}

/// The reboot's stop ran RestoreConfig, which cleared the CurrentRun layer the
/// game speed and aspect ratio live in, and the new game boots running. Put
/// both back, and pause again if the frontend still has the game paused (the
/// host usually starts from the pause menu), so the menu never sits over a
/// running game; resuming from it unpauses Dolphin as usual.
- (void)restoreRuntimeStateAfterReboot {
    [self refreshNativeEffects];
    [self applyAspectRatioSetting];
    [self setGameSpeed:self.gameSpeed];
    if (!self.isEmulationPaused) {
        return;
    }
    if ([self waitForNetplayCondition:^bool { return Core::IsRunning(Core::System::GetInstance()); }]) {
        Core::SetState(Core::System::GetInstance(), Core::State::Paused);
    }
}

- (void)netplayEndGame {
    if (!_netplayGameBooted) {
        return;
    }
    _netplayGameBooted = NO;
    if (_emulationShuttingDown.load()) {
        return;
    }
    ILOG(@"[Dolphin Netplay] Netplay game ended; restarting the game locally.");
    [PVOSDNotification postMessage:@"Netplay game ended" type:PVOSDTypeInfo duration:4.0];
    [self netplayRebootLocalGame];
}

- (void)netplayRebootLocalGame {
    _netplayGameBooted = NO;
    NSString *romPath = _romPath;
    if (romPath.length == 0 || ![self netplayStopRunningGame]) {
        return;
    }
    // BootCore refuses a boot without netplay settings while netplay input is
    // enabled. Every path here ends the client's game first (NetPlayClient::
    // StopGame disables it); wait in case that is still in flight.
    if (![self waitForNetplayCondition:^bool { return !NetPlay::IsNetPlayRunning(); }]) {
        ELOG(@"[Dolphin Netplay] Netplay input is still enabled; not restarting the game locally.");
        _netplayRebootInProgress.store(false);
        return;
    }
    [self _bootGameAtPath:std::string(romPath.fileSystemRepresentation)
                  session:std::make_unique<BootSessionData>()];
}

@end

/* Dolphin Host (Required by Core) */
void Host_NotifyMapLoaded()
{
}
void Host_RefreshDSPDebuggerWindow()
{
}

bool Host_UIBlocksControllerState()
{
  return false;
}

void Host_Message(HostMessageID id)
{
    DLOG(@"message id: %i\n", (int)id);
    if (id == HostMessageID::WMUserJobDispatch) {
        // Use async dispatch like original Dolphin iOS
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            Core::HostDispatchJobs(Core::System::GetInstance());
        });
        // Also signal the event for our existing loop (for compatibility)
        s_update_main_frame_event.Set();
    } else if (id == HostMessageID::WMUserStop) {
        s_have_wm_user_stop = true;
        if (Core::IsRunning(Core::System::GetInstance()))
            Core::QueueHostJob([](Core::System& system) { Core::Stop(system); });
    }
}

void Host_UpdateTitle(const std::string &title) {
  DLOG(@"Update Title called: %s\n", title.c_str());
}

void Host_UpdateDisasmDialog() {
  DLOG(@"Update Disasm Dialog called\n");
}

void Host_UpdateMainFrame() {
  DLOG(@"UpdateMainFrame called\n");
}

void Host_RequestRenderWindowSize(int width, int height) {
    DLOG(@"Requested Render Window Size %d %d\n",width,height);
	UpdateWiiPointer();
}

void Host_TargetRectangleWasUpdated()
{
	UpdateWiiPointer();
}

bool Host_UINeedsControllerState()
{
	return false;
}

bool Host_RendererHasFocus()
{
	return true;
}

bool Host_RendererIsFullscreen()
{
	return true;
}

void Host_YieldToUI()
{
}

void Host_UpdateProgressDialog(const char* caption, int position, int total)
{
    if (!caption || !*caption) { return; }
    // Only show at start (position==0) and completion (position==total) to avoid toast spam.
    if (position == 0 && total > 0) {
        NSString *message = [NSString stringWithFormat:@"%s…", caption];
        [PVOSDNotification postMessage:message type:PVOSDTypeInfo duration:4.0];
    } else if (position == total && total > 0) {
        NSString *message = [NSString stringWithFormat:@"%s — done", caption];
        [PVOSDNotification postMessage:message type:PVOSDTypeSuccess duration:3.0];
    }
}

void Host_TitleChanged()
{
}

std::vector<std::string> Host_GetPreferredLocales()
{
  NSArray<NSString *> *preferredLanguages = [NSLocale preferredLanguages];
  std::vector<std::string> locales;
  locales.reserve(preferredLanguages.count);
  for (NSString *lang in preferredLanguages) {
    locales.emplace_back([lang UTF8String]);
  }
  return locales;
}

bool Host_RendererHasFullFocus()
{
  return true;
}

bool MsgAlert(const char* caption, const char* text, bool yes_no, Common::MsgType style)
{
    ILOG(@"Message %s %s\n", caption, text);
    if (text && *text) {
        NSString *message = nil;
        if (caption && *caption) {
            message = [NSString stringWithFormat:@"%s: %s", caption, text];
        } else {
            // Try UTF-8 first; this can return nil for invalid UTF-8.
            message = [NSString stringWithUTF8String:text];
            if (!message && text) {
                // Fallback to a different encoding to avoid passing nil to PVOSDNotification.
                message = [[NSString alloc] initWithCString:text encoding:NSISOLatin1StringEncoding];
            }
        }
        if (!message) {
            message = @"";
        }
        PVOSDType osdType = (style == Common::MsgType::Warning) ? PVOSDTypeWarning : PVOSDTypeError;
        [PVOSDNotification postMessage:message type:osdType duration:5.0];
    }
	return true;
}

void UpdateWiiPointer()
{
    DLOG(@"Update Wii Pointer\n");
    if (Core::IsRunningOrStarting(Core::System::GetInstance()) && g_presenter) {
        g_presenter->ResizeSurface();
//        ciface::iOS::StateManager::GetInstance()->SetButtonPressed(4, ciface::iOS::ButtonType::WIIMOTE_IR_RECENTER, true);
    }
}
