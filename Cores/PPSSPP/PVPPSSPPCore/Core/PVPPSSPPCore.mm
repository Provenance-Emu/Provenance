//
//  PVPPSSPPCore.m
//  PVPPSSPP
//
//  Created by Joseph Mattiello on 4/6/18.
//  Copyright © 2021 Provenance. All rights reserved.
//
#import "PVPPSSPPCore+Controls.h"
#import "PVPPSSPPCore+Audio.h"
#import "PVPPSSPPCore+Video.h"
#import "PPSSPPSwiftInterop.h"

#import <UIKit/UIKit.h>
#import <GLKit/GLKit.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>

@import Foundation;
@import PVSupport;
@import PVLoggingObjC;
@import PVEmulatorCore;
@import PVCoreBridge;
@import PVCoreObjCBridge;
@import PVSettings;
#import "OGLGraphicsContext.h"
#import "VulkanGraphicsContext.h"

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

//#include "Common/Common.h"
//#include "Common/MemoryUtil.h"
//#include "Common/Profiler/Profiler.h"
//#include "Common/CPUDetect.h"
//#include "Common/Log.h"
//#include "Common/LogManager.h"
//#include "Common/TimeUtil.h"
//#include "Common/File/FileUtil.h"
//#include "Common/Serialize/Serializer.h"
//#include "Common/ConsoleListener.h"
//#include "Common/Input/InputState.h"
//#include "Common/Input/KeyCodes.h"
//#include "Common/Thread/ThreadUtil.h"
//#include "Common/Thread/ThreadManager.h"
//#include "Common/File/VFS/VFS.h"
//#include "Common/Data/Text/I18n.h"
//#include "Common/StringUtils.h"
//#include "Common/System/System.h"
//#include "Common/System/Request.h"
//#include "Common/System/Display.h"
//#include "Common/System/NativeApp.h"
//#include "Common/GraphicsContext.h"
//#include "Common/Net/Resolve.h"
//#include "Common/UI/Screen.h"
//#include "Common/GPU/thin3d.h"
//#include "Common/GPU/thin3d_create.h"
//#include "Common/GPU/OpenGL/GLRenderManager.h"
//#include "Common/GPU/OpenGL/GLFeatures.h"
//#include "Common/System/NativeApp.h"
//#include "Common/File/VFS/VFS.h"
//#include "Common/Log.h"
//#include "Common/TimeUtil.h"
//#include "Common/GraphicsContext.h"
//
//#include "GPU/GPUState.h"
//#include "GPU/GPUInterface.h"
//
#include "Core/Config.h"
#include "Core/ConfigValues.h"
#include "Core/ConfigSettings.h"
#include "Core/Core.h"
#include "Core/CoreParameter.h"
#include "Core/HW/MemoryStick.h"
#include "Core/MemMap.h"
#include "Core/System.h"
#include "Core/CoreTiming.h"
#include "Core/HW/Display.h"
#include "Core/CwCheat.h"
#include "Core/ELF/ParamSFO.h"
#include "Core/SaveState.h"
#include "Core/System.h"
#include "iOSCoreAudio.h"
#define IS_IPHONE() ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPhone)

#pragma mark - Private
@interface PVPPSSPPCoreBridge() {
}
@end
#pragma mark - PVPPSSPPCore Begin
// NativeFrame and BOOT_DONE run on the emulation thread.
static thread_local bool gameBootCompleted;

static void handleBootLifecycle(CoreLifecycle stage) {
    if (stage == CoreLifecycle::STARTING) gameBootCompleted = false;
}

@implementation PVPPSSPPCoreBridge
{
	CoreParameter _coreParam;
	float _frameInterval;
	bool loggingEnabled;
	NSString *_romPath;
}

@synthesize videoWidth = videoWidth;
@synthesize videoHeight = videoHeight;
@synthesize videoBitDepth = videoBitDepth;
@synthesize gsPreference = gsPreference;
@synthesize resFactor = resFactor;
@synthesize cpuType = cpuType;
@synthesize taOption = taOption;
@synthesize tuOption = tuOption;
@synthesize tutypeOption = tutypeOption;
@synthesize tfOption = tfOption;
@synthesize volume = volume;
@synthesize stretchOption = stretchOption;
@synthesize msaa = msaa;
@synthesize fastMemory = fastMemory;
@synthesize hardwareTransform = hardwareTransform;
@synthesize softwareSkinning = softwareSkinning;
@synthesize lazyTextureCaching = lazyTextureCaching;
@synthesize separateSASThread = separateSASThread;
@synthesize cacheFullIsoInRam = cacheFullIsoInRam;
@synthesize isPaused = isPaused;

- (instancetype)init {
	if (self = [super init]) {
        self.alwaysUseMetal = true;
        self.skipLayout = true;
		if (IS_IPHONE()) {
            videoWidth  = 480;
			videoHeight = 272;
		} else {
			videoWidth  = 640;
			videoHeight = 480;
		}
        isPaused = true;
        sampleRate = 44100;
		isNTSC = YES;
		hardwareTransform = true;
		softwareSkinning = false;
		lazyTextureCaching = false;
		separateSASThread = true;
		cacheFullIsoInRam = false;
		dispatch_queue_attr_t queueAttributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
		_callbackQueue = dispatch_queue_create("org.provenance-emu.PPSSPP.CallbackHandlerQueue", queueAttributes);
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(optionUpdated:) name:@"OptionUpdated" object:nil];
	}
    _current = self;
	return self;
}

- (void)dealloc {
}

#pragma mark - PVEmulatorCore
- (BOOL)loadFileAtPath:(NSString *)path error:(NSError**)error {
    if (!path.length || ![[NSFileManager defaultManager] isReadableFileAtPath:path]) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError
                                            userInfo:@{NSFilePathErrorKey: path ?: @""}];
        return NO;
    }
	NSBundle *coreBundle = SWIFTPM_MODULE_BUNDLE;
	const char *dataPath;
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
	[self setOptionValues];
	return YES;
}

#pragma mark - Running
- (BOOL)gameBootCompleted {
    return gameBootCompleted;
}

- (void)setupEmulation {
    gameBootCompleted = false;
    Core_ListenLifecycle(handleBootLifecycle);
    PSP_CoreParameter().errorString.clear();
    VLOG(@"Setup Emulation");
    [self setOptionValues];
	int argc = 2;
	const char* argv[] = { "" ,[_romPath UTF8String], NULL };
	NSString* saveDirectory = [self.batterySavesPath stringByAppendingPathComponent:@"/saves/"];
	std::string user_dir = std::string([saveDirectory UTF8String]);
#if TARGET_OS_TV
    NSString *documentsPath = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) objectAtIndex:0];
#else
    NSString *documentsPath = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0];
#endif
	NSString *resourcePath = [[SWIFTPM_MODULE_BUNDLE  resourcePath] stringByAppendingString:@"/assets/"];
	NSLog(@"Bundle Path is at %s\n", [resourcePath UTF8String]);
	// Copy over font files if needed
	NSString *fontSourceDirectory = [resourcePath stringByAppendingPathComponent:@"flash0"];
	g_Config.flash0Directory = Path([fontSourceDirectory UTF8String]);
	g_Config.internalDataDirectory = Path([saveDirectory UTF8String]);
	g_Config.memStickDirectory = g_Config.internalDataDirectory;
	g_Config.defaultCurrentDirectory = g_Config.internalDataDirectory;
    NSLog(@"PSP Init");
    NativeInit(argc, argv, documentsPath.UTF8String, resourcePath.UTF8String, NULL);
    [self setOptionValues];
    // NativeInit passes the ROM path to EmuScreen, which drives asynchronous boot from NativeFrame.

}

/* Config */
/// PPSSPP fits its framebuffer into whatever rect it is given, so Stretch and
/// Integer Scale have to be applied with its own display flags. It reads them
/// every frame, so this also takes effect mid-game.
- (void)applyDisplayScalingSetting {
	g_Config.displayLayoutLandscape.bDisplayStretch = g_Config.displayLayoutPortrait.bDisplayStretch = self.stretchOption || PVSettingsWrapper.useStretchScale;
	g_Config.displayLayoutLandscape.bDisplayIntegerScale = g_Config.displayLayoutPortrait.bDisplayIntegerScale = PVSettingsWrapper.useIntegerScale;
}

- (void)setVolume {
//    [self parseOptions];
    g_Config.iGameVolume = self.volume * 10;
    g_Config.bEnableSound = self.volume != 0;
    PSP_CoreParameter().enableSound = self.volume != 0;
}
- (void)setOptionValues {
    NSLog(@"Set Option Values");
//	[self parseOptions];
	// Option Interface
	g_Config.iMultiSampleLevel = self.msaa;
	g_Config.iInternalResolution = self.resFactor;
	g_Config.iCpuCore = self.cpuType;
	g_Config.iAnisotropyLevel = self.taOption;
	g_Config.iTexScalingType = self.tutypeOption;
	g_Config.iTexScalingLevel = self.tuOption;
	g_Config.iTexFiltering = self.tfOption;
	g_Config.bFastMemory = self.fastMemory;
	g_Config.iGPUBackend = self.gsPreference;
	[self applyDisplayScalingSetting];
    g_Config.iButtonPreference = self.buttonPref;
	g_Config.bHardwareTransform = self.hardwareTransform;
	// Note: Buffered rendering is always enabled and not configurable in PPSSPP
	g_Config.bSoftwareSkinning = self.softwareSkinning;
	g_Config.bTextureBackoffCache = self.lazyTextureCaching;
	g_Config.bSeparateSASThread = self.separateSASThread;
	g_Config.bCacheFullIsoInRam = self.cacheFullIsoInRam;

	// User profile — set the PSP system nickname from Provenance settings
	g_Config.sNickName = std::string([PVSettingsWrapper.resolvedPlayerUsername UTF8String]);

	// System language — map from Provenance global setting to PSP language enum
	{
		NSInteger rawLang = PVSettingsWrapper.coreLanguageRawValue;
		if (rawLang < 0) {
			g_Config.iLanguage = (int)CoreLocaleMapper.currentPSPLanguageID;
		} else {
			g_Config.iLanguage = (int)[CoreLocaleMapper pspLanguageIDFromRetroArch:rawLang];
		}
	}

	// Internal Options
	g_Config.bEnableCheats = true;
	g_Config.bEnableNetworkChat = false;
	g_Config.bHideSlowWarnings = true;
	g_Config.bShowTouchControls = false;
	g_Config.bIgnoreBadMemAccess = true;
	g_Config.iScreenRotation = ROTATION_LOCKED_HORIZONTAL;
	g_Config.displayLayoutLandscape.iInternalScreenRotation = g_Config.displayLayoutPortrait.iInternalScreenRotation = ROTATION_LOCKED_HORIZONTAL;
	g_Config.bPauseOnLostFocus = true;
    g_Config.bEnableSound = true;

	// Ad hoc networking: boot-only settings plus any netplay session in progress.
	// Must run on every boot and restart, after NativeInit and before PSP_InitStart.
	[self applyAdhocBootConfig];

	// Core Options
	PSP_CoreParameter().fileToStart     = Path(std::string([_romPath UTF8String]));
	PSP_CoreParameter().mountIso.clear();
    PSP_CoreParameter().startBreak      = false;
	PSP_CoreParameter().enableSound     = true;
	PSP_CoreParameter().headLess        = false;
	PSP_CoreParameter().renderWidth  = self.videoWidth * self.resFactor;
	PSP_CoreParameter().renderHeight = self.videoHeight * self.resFactor;
	PSP_CoreParameter().renderScaleFactor = self.resFactor;
	PSP_CoreParameter().pixelWidth   = self.videoWidth * self.resFactor;
	PSP_CoreParameter().pixelHeight  = self.videoHeight * self.resFactor;
	PSP_CoreParameter().cpuCore  =     (CPUCore)self.cpuType;
	if (self.gsPreference == 0)
		PSP_CoreParameter().gpuCore  =   GPUCORE_GLES;
    else if (self.gsPreference == 3)
        PSP_CoreParameter().gpuCore  =   GPUCORE_VULKAN;
    [self setVolume];
    if (g_Config.bEnableSound) {
           iOSCoreAudioShutdown();
           iOSCoreAudioInit();
    }
}

- (void)startVM:(UIView *)view {
	NSLog(@"Start VM (Initialization State %d)\n", _isInitialized);
	[self runVM];
	[self setupControllers];
	NSLog(@"VM Started\n");
}

-(void) prepareAudio {
    // TOOO: Why the fuck is this here?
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

- (void)startEmulation {
    NSLog(@"Start Emulation");
    [self prepareAudio];
    isPaused = false;
    self.isViewReady = false;
    self.isGFXReady = false;
    _isInitialized = false;
	[self startGame];
	[super startEmulation];
}

- (void)setPauseEmulation:(BOOL)flag {
    NSLog(@"We are right now Paused: %d %d -> %d\n", isPaused, self.isEmulationPaused, flag);
    if (flag == isPaused) return;
    if (flag != isPaused || flag != self.isEmulationPaused) {
        if (flag) Core_Break(BreakReason::UIPause);
        else if (Core_BreakReason() == BreakReason::UIPause) Core_Resume();
	}
    isPaused=flag;
    [super setPauseEmulation:flag];
}

- (void)stopEmulation {
    [self setPauseEmulation:true];
    self.shouldStop = true;
	[self stopGame:true];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
    [super stopEmulation];
}

- (void)startGame {
    NSLog(@"Start Game");
	self.skipEmulationLoop = true;
	[self setupView];
}

- (void)stopGame:(bool)deinitViews {
	[self stopVM:deinitViews];
}

- (void)resetEmulation {
    [self stopGame:false];
    sleep(3);
    [self startGame];
}

-(void)optionUpdated:(NSNotification *)notification {
    NSLog(@"Option Updated\n");
    NSDictionary *info = notification.userInfo;
    for (NSString* key in info.allKeys) {
        NSString *value=[info valueForKey:key];
        [self processOption:key value:value];
        NSLog(@"Received Option key:%s value:%s\n",key.UTF8String, value.UTF8String);
    }
}

-(void)processOption:(NSString *)key value:(NSString*)value {
    typedef void (^Process)();
    NSDictionary *actions = @{
        @"Audio Volume":
        ^{
            [self setVolume];
        },
    };
    Process action=[actions objectForKey:key];
    if (action)
        action();
}
@end


/* PPSSPP system messages (Required Handling) */
std::string System_GetProperty(SystemProperty prop);
std::vector<std::string> System_GetPropertyStringVec(SystemProperty prop);
int64_t System_GetPropertyInt(SystemProperty prop);
float System_GetPropertyFloat(SystemProperty prop);
bool System_GetPropertyBool(SystemProperty prop);
void System_SendMessage(const char *command, const char *parameter);
void System_Toast(std::string_view text);
void System_AskForPermission(SystemPermission permission);
PermissionStatus System_GetPermissionStatus(SystemPermission permission);
//FOUNDATION_EXTERN void AudioServicesPlaySystemSoundWithVibration(unsigned long, objc_object*, NSDictionary*);
BOOL SupportsTaptic();
void Vibrate(int mode);
bool get_debugged();
kern_return_t catch_exception_raise(mach_port_t exception_port,
									mach_port_t thread,
									mach_port_t task,
									exception_type_t exception,
									exception_data_t code,
									mach_msg_type_number_t code_count);
void *exception_handler(void *argument);

static int (*csops)(pid_t pid, unsigned int ops, void * useraddr, size_t usersize);
static boolean_t (*exc_server)(mach_msg_header_t *, mach_msg_header_t *);
static int (*ptrace)(int request, pid_t pid, caddr_t addr, int data);

#define CS_OPS_STATUS    0        /* return status */
#define CS_DEBUGGED    0x10000000    /* process is currently or has previously been debugged and allowed to run with invalid pages */
#define PT_ATTACHEXC    14        /* attach to running process with signal exception */
#define PT_DETACH    11        /* stop tracing a process */
#define ptrace(a, b, c, d) syscall(SYS_ptrace, a, b, c, d)

static float g_safeInsetLeft = 0.0;
static float g_safeInsetRight = 0.0;
static float g_safeInsetTop = 0.0;
static float g_safeInsetBottom = 0.0;

static int g_iosVersionMajor;
static std::string version;

kern_return_t catch_exception_raise(mach_port_t exception_port,
									mach_port_t thread,
									mach_port_t task,
									exception_type_t exception,
									exception_data_t code,
									mach_msg_type_number_t code_count) {
	return KERN_FAILURE;
}

void *exception_handler(void *argument) {
	auto port = *reinterpret_cast<mach_port_t *>(argument);
#if !TARGET_OS_TV
	mach_msg_server(exc_server, 2048, port, 0);
#endif
	return NULL;
}

std::string System_GetProperty(SystemProperty prop) {
	switch (prop) {
		case SYSPROP_NAME:
			version = [[[UIDevice currentDevice] systemVersion] UTF8String];
			return StringFromFormat("iOS %s", version.c_str());
		case SYSPROP_LANGREGION:
			return [[[NSLocale currentLocale] objectForKey:NSLocaleIdentifier] UTF8String];
		default:
			return "";
	}
}

std::vector<std::string> System_GetPropertyStringVec(SystemProperty prop) {
	switch (prop) {
	case SYSPROP_TEMP_DIRS:
	default:
		return std::vector<std::string>();
	}
}

int64_t System_GetPropertyInt(SystemProperty prop) {
	switch (prop) {
		case SYSPROP_AUDIO_SAMPLE_RATE:
			return 44100;
		case SYSPROP_DEVICE_TYPE:
			return DEVICE_TYPE_MOBILE;
		case SYSPROP_SYSTEMVERSION:
			return g_iosVersionMajor;
		default:
			return -1;
	}
}

float System_GetPropertyFloat(SystemProperty prop) {
	switch (prop) {
	case SYSPROP_DISPLAY_REFRESH_RATE:
		return 120.f;
	case SYSPROP_DISPLAY_SAFE_INSET_LEFT:
		return g_safeInsetLeft;
	case SYSPROP_DISPLAY_SAFE_INSET_RIGHT:
		return g_safeInsetRight;
	case SYSPROP_DISPLAY_SAFE_INSET_TOP:
		return g_safeInsetTop;
	case SYSPROP_DISPLAY_SAFE_INSET_BOTTOM:
		return g_safeInsetBottom;
	default:
		return -1;
	}
}

bool System_GetPropertyBool(SystemProperty prop) {
	switch (prop) {
		case SYSPROP_HAS_BACK_BUTTON:
			return false;
		case SYSPROP_APP_GOLD:
#ifdef GOLD
			return true;
#else
			return false;
#endif
		case SYSPROP_CAN_JIT:
			return true;
		default:
			return false;
	}
}

void System_SendMessage(const char *command, const char *parameter) {
	if (!strcmp(command, "finish")) {
	} else if (!strcmp(command, "sharetext")) {
		NSString *text = [NSString stringWithUTF8String:parameter];
		ILOG(@"Text %@\n", text);
	} else if (!strcmp(command, "camera_command")) {
	} else if (!strcmp(command, "gps_command")) {
	} else if (!strcmp(command, "safe_insets")) {
		float left, right, top, bottom;
		if (4 == sscanf(parameter, "%f:%f:%f:%f", &left, &right, &top, &bottom)) {
			g_safeInsetLeft = left;
			g_safeInsetRight = right;
			g_safeInsetTop = top;
			g_safeInsetBottom = bottom;
		}
	}
	NSLog(@"Command %s Received\n",command);
}

void System_Toast(std::string_view text) {
    if (!text.empty()) {
        NSString *message = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
        if (!message) {
            // Text was not valid UTF-8; avoid posting a toast with a nil message.
            return;
        }
        [PVOSDNotification postMessage:message type:PVOSDTypeInfo duration:3.0];
    }
}
void System_AskForPermission(SystemPermission permission) {}

PermissionStatus System_GetPermissionStatus(SystemPermission permission) { return PERMISSION_STATUS_GRANTED; }

//FOUNDATION_EXTERN void AudioServicesPlaySystemSoundWithVibration(unsigned long, objc_object*, NSDictionary*);

BOOL SupportsTaptic()
{
	return NO;
}

void Vibrate(int mode) {
	NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
	NSArray *pattern = @[@YES, @30, @NO, @2];

	dictionary[@"VibePattern"] = pattern;
	dictionary[@"Intensity"] = @2;

    // TODO: Rumble here
//	AudioServicesPlaySystemSoundWithVibration(kSystemSoundID_Vibrate, nil, dictionary);
}
void System_Vibrate(int mode) {
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
    NSArray *pattern = @[@YES, @30, @NO, @2];

    dictionary[@"VibePattern"] = pattern;
    dictionary[@"Intensity"] = @2;

    // TODO: Rumble here
//    AudioServicesPlaySystemSoundWithVibration(kSystemSoundID_Vibrate, nil, dictionary);
}

// Function that returns a vector of strings representing camera device names
std::vector<std::string> __cameraGetDeviceList() {
    std::vector<std::string> deviceList;

    // Here you should implement the logic to populate deviceList from
    // the actual camera system or relevant API
    // For example
    // bool success = fetchCameraDevices(deviceList);
    // if (!success) {
    //     return std::vector<std::string>();  // Returning an empty vector as a default value
    // }

    return deviceList;  // Return potentially filled or empty list based on camera API query
}

void OpenDirectory(const char *path) {
}

void LaunchBrowser(char const* url) {
}

void System_Notify(SystemNotification notification) {
        switch (notification) {
            case SystemNotification::UI:
                break;
            case SystemNotification::MEM_VIEW:
                break;
            case SystemNotification::DISASSEMBLY:
                break;
            case SystemNotification::DEBUG_MODE_CHANGE:
                break;
            case SystemNotification::BOOT_DONE:
                gameBootCompleted = true;
                break;
            case SystemNotification::SYMBOL_MAP_UPDATED:
                break;
            case SystemNotification::SWITCH_UMD_UPDATED:
                break;
            case SystemNotification::ROTATE_UPDATED:
                break;
            case SystemNotification::FORCE_RECREATE_ACTIVITY:
                break;
            case SystemNotification::IMMERSIVE_MODE_CHANGE:
                break;
            case SystemNotification::AUDIO_RESET_DEVICE:
                break;
            case SystemNotification::SUSTAINED_PERF_CHANGE:
                break;
            case SystemNotification::POLL_CONTROLLERS:
                break;
            case SystemNotification::TOGGLE_DEBUG_CONSOLE:
                break;
        }
}
bool System_MakeRequest(SystemRequestType type, int requestId, const std::string &param1, const std::string &param2, int64_t param3, int64_t param4) {
    return false;
}
void System_ShowFileInFolder(const char *path) {}
void System_LaunchUrl(LaunchUrlType urlType, std::string_view url) {}

// Core Audio pulls stereo frames directly from NativeMix.
AudioBackend *System_CreateAudioBackend() { return nullptr; }

// The frontend handles game deep links. SYSPROP_HAS_DEEP_LINKS is false here.
void copyDeepLinkForPath(std::string_view) {}

std::vector<std::string> System_GetCameraDeviceList() {
    std::vector<std::string> deviceList;
//    deviceList.empty();
    return deviceList;
}

#if TARGET_OS_TV
int getCurrentBatteryCapacity() {
    return 100;
}
void _powerSourceRunLoopCallback(void * __unused ctx) {
}
#endif
