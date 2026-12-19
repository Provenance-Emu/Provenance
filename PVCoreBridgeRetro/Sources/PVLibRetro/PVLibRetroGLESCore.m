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
#import "PVLibRetroGLESCore.h"

#include "dynamic.h"
#include "video_driver.h"

#include "core.h"
#include "runloop.h"
@import PVLoggingObjC;
@import PVCoreBridge;

#include <dlfcn.h>
#include <string.h>
#include "dynamic.h"
#include <dynamic/dylib.h>

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
@import IOSurface;
@import OpenGLES.EAGLIOSurface;

/// Private SPI for binding an IOSurface to a GL texture on iOS/tvOS.
/// See: https://developer.apple.com/documentation/opengles/eaglcontext/2890259-teximageiosurface
@interface EAGLContext (IOSurfaceTexImage)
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

#pragma clang diagnostic push
#pragma clang diagnostic error "-Wall"

bool inside_loop     = true;
//static bool first_run = true;
volatile bool has_init = false;

extern bool core_frame(retro_ctx_frame_info_t *info);
extern bool runloop_ctl(enum runloop_ctl_state state, void *data);

#include <mach/mach.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <pthread.h>
#include <assert.h>
#include <poll.h>
#include <termios.h>
#include <fcntl.h>
#include <semaphore.h>
#include <stdarg.h>
#include <signal.h>
#include <sys/param.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <unistd.h>

// Real-time threading functions are defined in PVSupport - using external declarations
extern void move_pthread_to_realtime_scheduling_class(pthread_t pthread);
extern void MakeCurrentThreadRealTime(void);

#include "libretro_vulkan.h"

@interface PVLibRetroGLESCoreBridge ()
{
    dispatch_semaphore_t glesWaitToBeginFrameSemaphore;
    dispatch_semaphore_t coreWaitToEndFrameSemaphore;
    dispatch_semaphore_t coreWaitForExitSemaphore;

    /// Signaled when runGLESRenderThread fully exits its loop
    dispatch_semaphore_t _renderThreadExitSemaphore;

    dispatch_queue_t _callbackQueue;
    NSMutableDictionary *_callbackHandlers;

    /// Hardware rendering state
    struct retro_hw_render_callback *hw_render_callback;
    enum retro_hw_context_type current_context_type;
    BOOL hardware_context_active;

    /// Core-provided callbacks — stored here because the frontend must not
    /// overwrite the struct fields the core set (per libretro.h spec).
    retro_hw_context_reset_t _coreContextReset;
    retro_hw_context_reset_t _coreContextDestroy;

    /// Tracks whether context_reset has been deferred until FBO is ready
    BOOL _pendingContextReset;

    /// FBO + texture created in hardware_context (emu thread) backed by the
    /// same IOSurface as the render delegate. GL FBOs are per-context so
    /// we must create our own rather than reusing the delegate's FBO name.
    GLuint _emuThreadFBO;
    GLuint _emuThreadColorTexture;
    GLuint _emuThreadDepthRenderbuffer;

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    EAGLContext *hardware_context;
#else
    NSOpenGLContext *hardware_context;
#endif

    // Vulkan state (when using MoltenVK)
    void *vulkan_library;
    VkInstance vulkan_instance;
    VkDevice vulkan_device;
    VkQueue vulkan_queue;
    VkPhysicalDevice vulkan_physical_device;
    struct retro_hw_render_interface_vulkan vulkan_render_interface;
    os_unfair_lock vulkan_queue_lock;

    // Vulkan function pointers
    PFN_vkVoidFunction (*vkGetInstanceProcAddr)(VkInstance instance, const char* pName);
    PFN_vkVoidFunction (*vkGetDeviceProcAddr)(VkDevice device, const char* pName);
    VkResult (*vkCreateInstance)(const void* pCreateInfo, const void* pAllocator, VkInstance* pInstance);
    void (*vkDestroyInstance)(VkInstance instance, const void* pAllocator);
    VkResult (*vkEnumeratePhysicalDevices)(VkInstance instance, uint32_t* pPhysicalDeviceCount, VkPhysicalDevice* pPhysicalDevices);
    VkResult (*vkCreateDevice)(VkPhysicalDevice physicalDevice, const void* pCreateInfo, const void* pAllocator, VkDevice* pDevice);
    void (*vkDestroyDevice)(VkDevice device, const void* pAllocator);
    void (*vkGetDeviceQueue)(VkDevice device, uint32_t queueFamilyIndex, uint32_t queueIndex, VkQueue* pQueue);
}
@end

void input_poll(void);

void gl_swap(void) {
    GET_CURRENT_OR_RETURN();
    [current swapBuffers];
}

// Forward declarations for hardware rendering callbacks (frontend-owned fields)
static uintptr_t hw_get_current_framebuffer(void);
static void* hw_get_proc_address(const char *symbol);
static void pv_vulkan_set_image(void *handle, const struct retro_vulkan_image *image, uint32_t num_semaphores, const VkSemaphore *semaphores, uint32_t src_queue_family);
static uint32_t pv_vulkan_get_sync_index(void *handle);
static uint32_t pv_vulkan_get_sync_index_mask(void *handle);
static void pv_vulkan_set_command_buffers(void *handle, uint32_t num_cmd, const VkCommandBuffer *cmd);
static void pv_vulkan_wait_sync_index(void *handle);
static void pv_vulkan_lock_queue(void *handle);
static void pv_vulkan_unlock_queue(void *handle);
static void pv_vulkan_set_signal_semaphore(void *handle, VkSemaphore semaphore);

@implementation PVLibRetroGLESCoreBridge

- (instancetype)init {
    if (self = [super init]) {
        glesWaitToBeginFrameSemaphore = dispatch_semaphore_create(0);
        coreWaitToEndFrameSemaphore    = dispatch_semaphore_create(0);
        coreWaitForExitSemaphore       = dispatch_semaphore_create(0);
        _renderThreadExitSemaphore     = dispatch_semaphore_create(0);

        hw_render_callback = NULL;
        current_context_type = RETRO_HW_CONTEXT_NONE;
        hardware_context_active = NO;
        hardware_context = nil;
        _coreContextReset = NULL;
        _coreContextDestroy = NULL;
        _pendingContextReset = NO;
        _emuThreadFBO = 0;
        _emuThreadColorTexture = 0;
        _emuThreadDepthRenderbuffer = 0;

        vulkan_library = NULL;
        vulkan_instance = NULL;
        vulkan_device = NULL;
        vulkan_queue = NULL;
        vulkan_physical_device = NULL;
        memset(&vulkan_render_interface, 0, sizeof(vulkan_render_interface));
        vulkan_queue_lock = OS_UNFAIR_LOCK_INIT;

        vkGetInstanceProcAddr = NULL;
        vkGetDeviceProcAddr = NULL;
        vkCreateInstance = NULL;
        vkDestroyInstance = NULL;
        vkEnumeratePhysicalDevices = NULL;
        vkCreateDevice = NULL;
        vkDestroyDevice = NULL;
        vkGetDeviceQueue = NULL;
    }
    return self;
}

#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
-(EAGLContext*)bestContext {
    EAGLContext* context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    self.glesVersion = GLESVersion3;
    if (context == nil)
    {
        context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
        self.glesVersion = GLESVersion2;
    }

    return context;
}
#endif

//- (BOOL)loadFileAtPath:(NSString *)path error:(NSError * _Nullable __autoreleasing *)error {
//#if !TARGET_OS_MACCATALYST
//    EAGLContext* context = [self bestContext];
//    ILOG(@"%i", context.API);
//#endif
//
//    return [super loadFileAtPath:path error:error];
//}

- (BOOL)rendersToOpenGL { return YES; }
- (BOOL)isDoubleBuffered { return YES; }
/// Frames reach the render delegate from runGLESRenderThread (and the core's own
/// swap callback), never from the emulation loop. The loop would call
/// -swapBuffers while holding frontBufferLock, and the delegate's
/// didRenderFrameOnAlternateThread takes that same non-recursive NSLock, which
/// deadlocks the "PV Emulation" thread (and then the main thread in draw).
- (BOOL)presentsFramesOffEmulationLoop { return YES; }
// Use dynamic pixel format from base class instead of hardcoded values
// This allows the GLES core to adapt to different pixel formats (RGB565, XRGB8888, etc.)
- (GLenum)pixelFormat { return [super pixelFormat]; }
- (GLenum)pixelType { return [super pixelType]; }
- (GLenum)internalPixelFormat { return GL_RGBA; }
- (GLenum)depthFormat {
        // 0, GL_DEPTH_COMPONENT16, GL_DEPTH_COMPONENT24
    return GL_DEPTH_COMPONENT16;
}
- (const void *)videoBuffer {
    // For hardware rendering, return NULL (core renders directly to OpenGL)
    // For software rendering, delegate to base class to get the actual video buffer
    if (current_context_type != RETRO_HW_CONTEXT_NONE) {
        return NULL; // Hardware rendering
    } else {
        return [super videoBuffer]; // Software rendering
    }
}

- (dispatch_time_t)frameTime {
    float frameTime = 1.0/[self frameInterval];
//    __block BOOL expired = NO;
    dispatch_time_t killTime = dispatch_time(DISPATCH_TIME_NOW, frameTime * NSEC_PER_SEC);
    return killTime;
}

- (void)videoInterrupt {
//    dispatch_semaphore_signal(coreWaitToEndFrameSemaphore);
//
//    dispatch_semaphore_wait(glesWaitToBeginFrameSemaphore, [self frameTime]);
}

- (void)swapBuffers {
    [self.renderDelegate didRenderFrameOnAlternateThread];
}

- (void)executeFrameSkippingFrame:(BOOL)skip {
//    dispatch_semaphore_signal(glesWaitToBeginFrameSemaphore);
//
//    dispatch_semaphore_wait(coreWaitToEndFrameSemaphore, [self frameTime]);
}

- (void)executeFrame {
    [self executeFrameSkippingFrame:NO];
}

- (void)setPauseEmulation:(BOOL)flag
{
    [super setPauseEmulation:flag];

    if (flag)
    {
        dispatch_semaphore_signal(glesWaitToBeginFrameSemaphore);
        [self.frontBufferCondition lock];
        [self.frontBufferCondition signal];
        [self.frontBufferCondition unlock];
    }
}

- (void)stopEmulation {
    has_init = false;

    self.shouldStop = YES;
    dispatch_semaphore_signal(glesWaitToBeginFrameSemaphore);

    /// Wake the render thread from frontBufferCondition so it can see shouldStop
    /// and exit. The emu thread waits for the render thread to exit before
    /// calling contextDestroy, so the render thread must not be blocked here.
    [self.frontBufferCondition lock];
    [self.frontBufferCondition signal];
    [self.frontBufferCondition unlock];

    /// Wait for the emu thread to exit — it waits for the render thread,
    /// then calls contextDestroy on the emu thread, then signals this.
    dispatch_semaphore_wait(coreWaitForExitSemaphore, DISPATCH_TIME_FOREVER);

    [super stopEmulation];
}

- (void)resetEmulation {
    [super resetEmulation];
    dispatch_semaphore_signal(glesWaitToBeginFrameSemaphore);
    [self.frontBufferCondition lock];
    [self.frontBufferCondition signal];
    [self.frontBufferCondition unlock];
}


- (void)startEmulation {
    if(!self.isRunning) {
        [super startEmulation];
        [NSThread detachNewThreadSelector:@selector(runGLESRenderThread) toTarget:self withObject:nil];
    }
}


void *libPvr_GetRenderTarget(void) {
    return 0;
}

void *libPvr_GetRenderSurface(void) {
    return 0;

}

bool gl_init(void *renderTarget, void *renderSurface) {
    (void)renderTarget;
    (void)renderSurface;
    return true;
}

bool gles_init(void)
{

    if (!gl_init((void*)libPvr_GetRenderTarget(),
                 (void*)libPvr_GetRenderSurface()))
            return false;

#if defined(GLES) && HOST_OS != OS_DARWIN && !defined(TARGET_NACL32)
    #ifdef TARGET_PANDORA
    fbdev=open("/dev/fb0", O_RDONLY);
    #else
    eglSwapInterval(gl.setup.display,1);
    #endif
#endif

    //clean up all buffers ...
    for (int i=0;i<10;i++)
    {
        glClearColor(0.f, 0.f, 0.f, 0.f);
        glClear(GL_COLOR_BUFFER_BIT);
        gl_swap();
    }

    return true;
}

static bool video_driver_cached_frame(void)
{
   retro_ctx_frame_info_t info;
//   void *recording  = recording_driver_get_data_ptr();

   if (runloop_ctl(RUNLOOP_CTL_IS_IDLE, NULL))
      return false; /* Maybe return false here for indication of idleness? */

   /* Cannot allow recording when pushing duped frames. */
//   recording_driver_clear_data_ptr();

   /* Not 100% safe, since the library might have
    * freed the memory, but no known implementations do this.
    * It would be really stupid at any rate ...
    */
   info.data        = NULL;
   info.width       = video_driver_state.frame_cache.width;
   info.height      = video_driver_state.frame_cache.height;
   info.pitch       = video_driver_state.frame_cache.pitch;

   if (video_driver_state.frame_cache.data != RETRO_HW_FRAME_BUFFER_VALID)
      info.data = video_driver_state.frame_cache.data;

   core_frame(&info);

//   recording_driver_set_data_ptr(recording);

   return true;
}

- (void)runGLESRenderThread {
    @autoreleasepool
    {
        [[NSThread currentThread] setName:@"runGLESRenderThread"];

        /// Ask the render delegate to create the IOSurface-backed FBO and GL contexts
        if ([self.renderDelegate respondsToSelector:@selector(startRenderingOnAlternateThread)]) {
            [self.renderDelegate startRenderingOnAlternateThread];
        } else {
            ELOG(@"PVLibRetroGLESCore: renderDelegate does not implement optional startRenderingOnAlternateThread; failing hardware-render setup.");

            /// Treat this as a hard failure: mark emulation as stopping so any
            /// waiters (e.g., -stopEmulation) can bail out instead of deadlocking.
            self.shouldStop = YES;

            /// Unblock any thread waiting for the emu thread to exit. Normally
            /// coreWaitForExitSemaphore is signaled at the end of libretroMain
            /// on the emu thread; in this failure path the emu thread never
            /// starts, so we must signal it here instead.
            if (coreWaitForExitSemaphore != NULL) {
                dispatch_semaphore_signal(coreWaitForExitSemaphore);
            }

            /// Signal that the render thread is exiting so any emu-thread logic
            /// waiting on the render thread can continue.
            dispatch_semaphore_signal(_renderThreadExitSemaphore);
            return;
        }

        /// context_reset is NOT fired here — it must run on the emu thread
        /// because cores assume context_reset and retro_run share the same thread/context.
        /// libretroMain will fire it after making hardware_context current.

        [NSThread detachNewThreadSelector:@selector(runGLESEmuThread) toTarget:self withObject:nil];

        /// Wait for the emu thread to signal initialization. Yield CPU to avoid
        /// pegging a core at 100%. Bail early if shouldStop is set.
        while (!has_init && !self.shouldStop) { usleep(1000); }
        while ( !self.shouldStop )
        {
            [self.frontBufferCondition lock];
            while (!self.shouldStop && self.isFrontBufferReady) [self.frontBufferCondition wait];
            [self.frontBufferCondition unlock];

            if (self.shouldStop) break;

            while ( !self.shouldStop
                   && !video_driver_cached_frame()
                   ) { usleep(500); }

            if (!self.shouldStop) {
                [self swapBuffers];
            }
        }

        /// Signal that the render thread has fully exited its loop.
        /// The emu thread waits on this before calling contextDestroy.
        dispatch_semaphore_signal(_renderThreadExitSemaphore);
    }
}



- (void)runGLESEmuThread {
    @autoreleasepool
    {
        [[NSThread currentThread] setName:@"runGLESEmuThread"];
        [self libretroMain];
        // Core returns

        // Unlock rendering thread
        dispatch_semaphore_signal(coreWaitToEndFrameSemaphore);

        [super stopEmulation];
    }
}


- (void)libretroMain {

    MakeCurrentThreadRealTime();

    BOOL isVulkan = (current_context_type == RETRO_HW_CONTEXT_VULKAN);

    if (!isVulkan) {
        /// Make the core's dedicated GL context current on the emu thread.
        /// Skipped for Vulkan: there is no GL context, and calling
        /// [EAGLContext setCurrentContext:nil] is harmless but confusing.
        [self makeGLContextCurrent];

        /// Create the emu thread's own FBO backed by the shared IOSurface.
        /// GL FBOs are per-context (not shareable across EAGLContexts), so we
        /// must create our own in hardware_context rather than reusing the
        /// render delegate's FBO name. The IOSurface bridge gives zero-copy.
        /// Skipped for Vulkan: the core manages its own render targets.
        [self setupEmuThreadFBO];
    }

    /// Fire any deferred context_reset on the emu thread — cores assume
    /// context_reset and retro_run share the same thread and GL context.
    if (_pendingContextReset && _coreContextReset) {
        if (isVulkan) {
            ILOG(@"Firing deferred Vulkan context_reset on emu thread");
        } else {
            ILOG(@"Firing deferred context_reset on emu thread (FBO=%u)", _emuThreadFBO);
        }
        [self contextReset];
        _pendingContextReset = NO;
    }

    has_init = true;

    do {
        switch (self->core_poll_type)
        {
            case POLL_TYPE_EARLY:
                input_poll();
                break;
            case POLL_TYPE_LATE:
                core_input_polled = false;
                break;
        }

        if (!isVulkan) {
            /// Ensure GL context is current before each retro_run()
            [self makeGLContextCurrent];

            /// Bind the emu thread's IOSurface-backed FBO
            if (_emuThreadFBO > 0) {
                glBindFramebuffer(GL_FRAMEBUFFER, _emuThreadFBO);
            }
        }

        if (core->retro_run)
            core->retro_run();
        if (core_poll_type == POLL_TYPE_LATE && !core_input_polled)
            input_poll();
    } while(!self.shouldStop);

    /// Wake the render thread from any frontBufferCondition wait so it can exit
    [self.frontBufferCondition lock];
    [self.frontBufferCondition signal];
    [self.frontBufferCondition unlock];

    /// Wait for the render thread to fully exit before tearing down GL resources.
    /// This prevents races where the render thread is mid-frame in
    /// video_driver_cached_frame() or swapBuffers while we destroy the context.
    long renderThreadWaitResult = dispatch_semaphore_wait(_renderThreadExitSemaphore,
                                      dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    if (renderThreadWaitResult != 0) {
        WLOG(@"Render thread did not exit within 2s — proceeding with context teardown anyway (may race)");
    }

    /// Tear down HW context on the emu thread that owns it, before signaling exit.
    [self contextDestroy];

    has_init = false;

    dispatch_semaphore_signal(coreWaitForExitSemaphore);
}

- (CGSize)bufferSize {
    return CGSizeMake(2048, 2048);
}

- (void)resetVulkanRenderInterface {
    memset(&vulkan_render_interface, 0, sizeof(vulkan_render_interface));
}

- (void)refreshVulkanRenderInterface {
    [self resetVulkanRenderInterface];

    if (!vulkan_instance || !vulkan_device || !vulkan_queue || !vkGetInstanceProcAddr || !vkGetDeviceProcAddr) {
        return;
    }

    vulkan_render_interface.interface_type = RETRO_HW_RENDER_INTERFACE_VULKAN;
    vulkan_render_interface.interface_version = RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION;
    vulkan_render_interface.handle = (__bridge void *)self;
    vulkan_render_interface.instance = vulkan_instance;
    vulkan_render_interface.gpu = vulkan_physical_device;
    vulkan_render_interface.device = vulkan_device;
    vulkan_render_interface.get_device_proc_addr = (PFN_vkGetDeviceProcAddr)vkGetDeviceProcAddr;
    vulkan_render_interface.get_instance_proc_addr = (PFN_vkGetInstanceProcAddr)vkGetInstanceProcAddr;
    vulkan_render_interface.queue = vulkan_queue;
    vulkan_render_interface.queue_index = 0;
    vulkan_render_interface.set_image = pv_vulkan_set_image;
    vulkan_render_interface.get_sync_index = pv_vulkan_get_sync_index;
    vulkan_render_interface.get_sync_index_mask = pv_vulkan_get_sync_index_mask;
    vulkan_render_interface.set_command_buffers = pv_vulkan_set_command_buffers;
    vulkan_render_interface.wait_sync_index = pv_vulkan_wait_sync_index;
    vulkan_render_interface.lock_queue = pv_vulkan_lock_queue;
    vulkan_render_interface.unlock_queue = pv_vulkan_unlock_queue;
    vulkan_render_interface.set_signal_semaphore = pv_vulkan_set_signal_semaphore;
}

#pragma mark - Hardware Rendering Support

/// Called from the environment callback when a core requests hardware rendering.
/// Per libretro.h, context_reset and context_destroy are set by the core and
/// invoked by the frontend — we must NOT overwrite them. We store the core's
/// callbacks and only set the frontend-owned fields (get_current_framebuffer,
/// get_proc_address). The core's context_reset is deferred until the render
/// delegate creates the FBO (in runGLESRenderThread).
- (BOOL)setHardwareRenderCallback:(NSValue *_Nonnull)callbackValue {
    if (!callbackValue) {
        ELOG(@"Hardware render callback value is NULL");
        return NO;
    }

    hw_render_callback = (struct retro_hw_render_callback *)[callbackValue pointerValue];
    if (!hw_render_callback) {
        ELOG(@"Hardware render callback pointer is NULL");
        return NO;
    }

    current_context_type = hw_render_callback->context_type;

    ILOG(@"Libretro core requesting hardware context type: %d (depth=%d, stencil=%d, bottom_left=%d)",
         current_context_type,
         hw_render_callback->depth,
         hw_render_callback->stencil,
         hw_render_callback->bottom_left_origin);

    /// Store core-provided callbacks before touching the struct
    _coreContextReset = hw_render_callback->context_reset;
    _coreContextDestroy = hw_render_callback->context_destroy;

    /// Only set the fields the frontend is responsible for providing
    hw_render_callback->get_current_framebuffer = hw_get_current_framebuffer;
    hw_render_callback->get_proc_address = (retro_hw_get_proc_address_t)hw_get_proc_address;

    [self setupHardwareContext:current_context_type];

    /// Defer context_reset: the FBO doesn't exist yet because
    /// startRenderingOnAlternateThread hasn't run.
    /// runGLESRenderThread will fire context_reset after the FBO is ready.
    if (hardware_context_active) {
        _pendingContextReset = YES;
        ILOG(@"Hardware context created; context_reset deferred until FBO is ready");
    }

    return YES;
}

- (void)setupHardwareContext:(enum retro_hw_context_type)contextType {
    switch (contextType) {
        case RETRO_HW_CONTEXT_OPENGLES2:
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
            [self setupOpenGLESContext:contextType];
            break;

        case RETRO_HW_CONTEXT_OPENGL:
        case RETRO_HW_CONTEXT_OPENGL_CORE:
#if TARGET_OS_MACCATALYST || TARGET_OS_OSX
            [self setupOpenGLContext:contextType];
#else
            ELOG(@"Desktop OpenGL not supported on iOS/tvOS");
#endif
            break;

        case RETRO_HW_CONTEXT_VULKAN:
            [self setupVulkanContext];
            break;

        case RETRO_HW_CONTEXT_NONE:
            ILOG(@"Using software rendering (RETRO_HW_CONTEXT_NONE)");
            // Software rendering - no special context setup needed
            // The core will render to the video buffer directly
            break;

        default:
            ELOG(@"Unsupported or unknown hardware context type: %d", contextType);
            break;
    }
}

/// Creates an EAGLContext for the requested GL ES version. If the render
/// delegate already has a GL context, share its sharegroup so the core's
/// GL objects are visible to the IOSurface-backed FBO context.
- (void)setupOpenGLESContext:(enum retro_hw_context_type)contextType {
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    EAGLRenderingAPI api;

    switch (contextType) {
        case RETRO_HW_CONTEXT_OPENGLES2:
            api = kEAGLRenderingAPIOpenGLES2;
            self.glesVersion = GLESVersion2;
            break;
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
        default:
            api = kEAGLRenderingAPIOpenGLES3;
            self.glesVersion = GLESVersion3;
            break;
    }

    ILOG(@"Attempting to create OpenGL ES context with API: %ld", (long)api);

    /// Try to share the render delegate's GL sharegroup so the core
    /// can render directly into the IOSurface-backed FBO
    EAGLContext *delegateContext = nil;
    if ([self.renderDelegate respondsToSelector:@selector(glContext)]) {
        delegateContext = [self.renderDelegate glContext];
    }

    if (delegateContext) {
        hardware_context = [[EAGLContext alloc] initWithAPI:api
                                                sharegroup:delegateContext.sharegroup];
        if (hardware_context) {
            ILOG(@"Created shared GL ES context with render delegate sharegroup");
        }
    }

    if (!hardware_context) {
        hardware_context = [[EAGLContext alloc] initWithAPI:api];
    }

    if (!hardware_context) {
        ELOG(@"Failed to create OpenGL ES context for API: %ld", (long)api);
        return;
    }

    hardware_context_active = YES;
    ILOG(@"OpenGL ES hardware context created successfully with API: %ld", (long)api);
#endif
}

#if TARGET_OS_MACCATALYST || TARGET_OS_OSX
- (void)setupOpenGLContext:(enum retro_hw_context_type)contextType {
    NSOpenGLPixelFormatAttribute attrs[] = {
        NSOpenGLPFADoubleBuffer,
        NSOpenGLPFAColorSize, 24,
        NSOpenGLPFAAlphaSize, 8,
        NSOpenGLPFADepthSize, 16,
        0
    };

    if (contextType == RETRO_HW_CONTEXT_OPENGL_CORE) {
        // Add core profile attributes for modern OpenGL
        NSOpenGLPixelFormatAttribute coreAttrs[] = {
            NSOpenGLPFADoubleBuffer,
            NSOpenGLPFAColorSize, 24,
            NSOpenGLPFAAlphaSize, 8,
            NSOpenGLPFADepthSize, 16,
            NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion3_2Core,
            0
        };
        memcpy(attrs, coreAttrs, sizeof(coreAttrs));
    }

    NSOpenGLPixelFormat *pixelFormat = [[NSOpenGLPixelFormat alloc] initWithAttributes:attrs];
    if (!pixelFormat) {
        ELOG(@"Failed to create OpenGL pixel format");
        return;
    }

    hardware_context = [[NSOpenGLContext alloc] initWithFormat:pixelFormat shareContext:nil];
    if (!hardware_context) {
        ELOG(@"Failed to create OpenGL context");
        return;
    }

    hardware_context_active = YES;
    ILOG(@"OpenGL hardware context created successfully");
}
#endif

- (void)setupVulkanContext {
    ILOG(@"Setting up Vulkan context via MoltenVK");

    // Load MoltenVK library with multiple fallback paths
    if (![self loadMoltenVKLibrary]) {
        ELOG(@"Failed to load MoltenVK library");
        return;
    }

    // Load essential Vulkan function pointers
    if (![self loadVulkanFunctions]) {
        ELOG(@"Failed to load Vulkan functions");
        [self unloadMoltenVKLibrary];
        return;
    }

    // Create Vulkan instance
    if (![self createVulkanInstance]) {
        ELOG(@"Failed to create Vulkan instance");
        [self unloadMoltenVKLibrary];
        return;
    }

    // Select physical device
    if (![self selectVulkanPhysicalDevice]) {
        ELOG(@"Failed to select Vulkan physical device");
        [self destroyVulkanInstance];
        [self unloadMoltenVKLibrary];
        return;
    }

    // Create logical device
    if (![self createVulkanDevice]) {
        ELOG(@"Failed to create Vulkan device");
        [self destroyVulkanInstance];
        [self unloadMoltenVKLibrary];
        return;
    }

    // Get device queue
    [self getVulkanDeviceQueue];
    [self refreshVulkanRenderInterface];

    hardware_context_active = YES;
    ILOG(@"Vulkan hardware context created successfully via MoltenVK");
}

- (void)destroyHardwareContext {
    if (!hardware_context_active) {
        return;
    }

    /// Delete the FBO while the GL context is still current and valid
    [self destroyEmuThreadFBO];

    switch (current_context_type) {
        case RETRO_HW_CONTEXT_OPENGLES2:
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
        case RETRO_HW_CONTEXT_OPENGL:
        case RETRO_HW_CONTEXT_OPENGL_CORE:
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
            [EAGLContext setCurrentContext:nil];
#endif
            hardware_context = nil;
            break;

        case RETRO_HW_CONTEXT_VULKAN:
            [self destroyVulkanDevice];
            [self destroyVulkanInstance];
            [self unloadMoltenVKLibrary];
            break;

        default:
            break;
    }

    hardware_context_active = NO;
    current_context_type = RETRO_HW_CONTEXT_NONE;
    hw_render_callback = NULL;
    _coreContextReset = NULL;
    _coreContextDestroy = NULL;
    _pendingContextReset = NO;
    [self resetVulkanRenderInterface];

    ILOG(@"Hardware context destroyed");
}

#pragma mark - Hardware Rendering Callbacks

// C callback functions set on the hw_render_callback struct (frontend-owned)
static uintptr_t hw_get_current_framebuffer(void) {
    GET_CURRENT_OR_RETURN(0);
    if ([current isKindOfClass:[PVLibRetroGLESCoreBridge class]]) {
        PVLibRetroGLESCoreBridge *glesCore = (PVLibRetroGLESCoreBridge *)current;
        return [glesCore getCurrentFramebuffer];
    }
    return 0;
}

static void* hw_get_proc_address(const char *symbol) {
    GET_CURRENT_OR_RETURN(NULL);
    if ([current isKindOfClass:[PVLibRetroGLESCoreBridge class]]) {
        PVLibRetroGLESCoreBridge *glesCore = (PVLibRetroGLESCoreBridge *)current;
        return [glesCore getProcAddress:symbol];
    }
    return NULL;
}

static PVLibRetroGLESCoreBridge *pv_vulkan_bridge(void *handle) {
    return (__bridge PVLibRetroGLESCoreBridge *)handle;
}

/// These callbacks intentionally expose a minimal Vulkan frontend surface:
/// cores can discover the shared device/proc-address interface today, while
/// explicit image handoff and frontend-driven queue submission remain future work.
static void pv_vulkan_set_image(void *handle, const struct retro_vulkan_image *image, uint32_t num_semaphores, const VkSemaphore *semaphores, uint32_t src_queue_family) {
    (void)image;
    (void)num_semaphores;
    (void)semaphores;
    (void)src_queue_family;
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return;
    }
}

static uint32_t pv_vulkan_get_sync_index(void *handle) {
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return 0;
    }

    return 0;
}

static uint32_t pv_vulkan_get_sync_index_mask(void *handle) {
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return 0;
    }

    /// Single-queue placeholder until the standalone frontend owns a fuller
    /// Vulkan frame lifecycle with multiple in-flight images.
    return 1;
}

static void pv_vulkan_set_command_buffers(void *handle, uint32_t num_cmd, const VkCommandBuffer *cmd) {
    (void)num_cmd;
    (void)cmd;
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return;
    }
}

static void pv_vulkan_wait_sync_index(void *handle) {
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return;
    }
}

static void pv_vulkan_lock_queue(void *handle) {
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return;
    }

    os_unfair_lock_lock(&bridge->vulkan_queue_lock);
}

static void pv_vulkan_unlock_queue(void *handle) {
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return;
    }

    os_unfair_lock_unlock(&bridge->vulkan_queue_lock);
}

static void pv_vulkan_set_signal_semaphore(void *handle, VkSemaphore semaphore) {
    (void)semaphore;
    PVLibRetroGLESCoreBridge *bridge = pv_vulkan_bridge(handle);
    if (!bridge) {
        return;
    }
}

/// Called when the GL/Vulkan context has been created or recreated.
/// Performs frontend housekeeping (make context current, bind FBO) then
/// invokes the core's stored context_reset so it can create its GL resources.
- (void)contextReset {
    ILOG(@"Hardware context reset called (context_type=%d, FBO=%u)", current_context_type, _emuThreadFBO);

    switch (current_context_type) {
        case RETRO_HW_CONTEXT_OPENGLES2:
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
        case RETRO_HW_CONTEXT_OPENGL:
        case RETRO_HW_CONTEXT_OPENGL_CORE:
            [self makeGLContextCurrent];
            if (_emuThreadFBO > 0) {
                glBindFramebuffer(GL_FRAMEBUFFER, _emuThreadFBO);
            }
            break;

        case RETRO_HW_CONTEXT_VULKAN:
            ILOG(@"Vulkan context reset");
            [self refreshVulkanRenderInterface];
            break;

        default:
            break;
    }

    /// Invoke the core's context_reset so it can initialize its GL/Vulkan resources
    if (_coreContextReset) {
        ILOG(@"Invoking core's context_reset callback");
        _coreContextReset();
    }
}

/// Invokes the core's context_destroy callback then tears down frontend resources.
- (void)contextDestroy {
    ILOG(@"Hardware context destroy called");

    if (_coreContextDestroy) {
        ILOG(@"Invoking core's context_destroy callback");
        _coreContextDestroy();
    }

    [self destroyHardwareContext];
}

/// Returns the FBO the core should render into. This is an FBO created in
/// hardware_context (emu thread) backed by the shared IOSurface, so the
/// rendered pixels are zero-copy visible to the Metal display path.
- (uintptr_t)getCurrentFramebuffer {
    switch (current_context_type) {
        case RETRO_HW_CONTEXT_OPENGLES2:
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
        case RETRO_HW_CONTEXT_OPENGL:
        case RETRO_HW_CONTEXT_OPENGL_CORE: {
            if (_emuThreadFBO > 0) {
                return (uintptr_t)_emuThreadFBO;
            }
            [self setupEmuThreadFBO];
            if (_emuThreadFBO > 0) {
                return (uintptr_t)_emuThreadFBO;
            }
            return 0;
        }

        case RETRO_HW_CONTEXT_VULKAN:
            return 0; // TODO: Implement Vulkan framebuffer handling (#2634)

        default:
            return 0;
    }
}

#pragma mark - GL Context Helpers

/// Makes the core's dedicated GL context current on the calling thread.
/// Uses hardware_context (sharegroup-linked to the render delegate) rather than
/// alternateThreadGLContext — each EAGLContext must only be current on one
/// thread at a time, and the render thread already owns alternateThreadGLContext.
- (void)makeGLContextCurrent {
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    EAGLContext *ctx = hardware_context;
    if (ctx && [EAGLContext currentContext] != ctx) {
        [EAGLContext setCurrentContext:ctx];
    }
#else
    NSOpenGLContext *ctx = hardware_context;
    if (ctx) {
        [ctx makeCurrentContext];
    }
#endif
}

/// Creates an FBO in the emu thread's hardware_context backed by the render
/// delegate's IOSurface. GL FBO names are per-context, so we cannot reuse
/// the delegate's FBO — but IOSurface is an OS-level shared resource, and
/// textures created from it via texImageIOSurface are visible across
/// sharegroup-linked EAGLContexts.
- (void)setupEmuThreadFBO {
#if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
    if (_emuThreadFBO > 0) return;

    IOSurfaceRef surface = NULL;
    CGSize surfaceSize = CGSizeZero;

    id delegate = self.renderDelegate;
    if ([delegate respondsToSelector:@selector(renderIOSurface)]) {
        surface = [delegate renderIOSurface];
    }
    if ([delegate respondsToSelector:@selector(renderIOSurfaceSize)]) {
        surfaceSize = [delegate renderIOSurfaceSize];
    }

    if (!surface || surfaceSize.width <= 0 || surfaceSize.height <= 0) {
        ELOG(@"Cannot create emu thread FBO: no IOSurface from render delegate");
        return;
    }

    GLint width = (GLint)surfaceSize.width;
    GLint height = (GLint)surfaceSize.height;

    [self makeGLContextCurrent];

    glGenTextures(1, &_emuThreadColorTexture);
    glBindTexture(GL_TEXTURE_2D, _emuThreadColorTexture);

    [EAGLContext.currentContext texImageIOSurface:surface
                                          target:GL_TEXTURE_2D
                                  internalFormat:GL_RGBA
                                           width:(uint32_t)width
                                          height:(uint32_t)height
                                          format:GL_RGBA
                                            type:GL_UNSIGNED_BYTE
                                           plane:0];

    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glBindTexture(GL_TEXTURE_2D, 0);

    glGenFramebuffers(1, &_emuThreadFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, _emuThreadFBO);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                           GL_TEXTURE_2D, _emuThreadColorTexture, 0);

    if (hw_render_callback && hw_render_callback->depth) {
        glGenRenderbuffers(1, &_emuThreadDepthRenderbuffer);
        glBindRenderbuffer(GL_RENDERBUFFER, _emuThreadDepthRenderbuffer);
        GLenum depthFormat = (hw_render_callback->stencil)
            ? GL_DEPTH24_STENCIL8_OES
            : GL_DEPTH_COMPONENT16;
        glRenderbufferStorage(GL_RENDERBUFFER, depthFormat, width, height);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT,
                                  GL_RENDERBUFFER, _emuThreadDepthRenderbuffer);
        if (hw_render_callback->stencil) {
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT,
                                      GL_RENDERBUFFER, _emuThreadDepthRenderbuffer);
        }
    }

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        ELOG(@"Emu thread FBO incomplete: 0x%x", status);
    } else {
        ILOG(@"Created emu thread FBO %u (%dx%d) backed by shared IOSurface", _emuThreadFBO, width, height);
    }

    glBindFramebuffer(GL_FRAMEBUFFER, 0);
#endif
}

/// Tears down the emu thread's FBO and associated GL objects.
/// Must be called while hardware_context is still valid and current.
- (void)destroyEmuThreadFBO {
    if (_emuThreadFBO == 0 && _emuThreadColorTexture == 0 && _emuThreadDepthRenderbuffer == 0) {
        return;
    }

    [self makeGLContextCurrent];

    if (_emuThreadDepthRenderbuffer > 0) {
        glDeleteRenderbuffers(1, &_emuThreadDepthRenderbuffer);
        _emuThreadDepthRenderbuffer = 0;
    }
    if (_emuThreadColorTexture > 0) {
        glDeleteTextures(1, &_emuThreadColorTexture);
        _emuThreadColorTexture = 0;
    }
    if (_emuThreadFBO > 0) {
        glDeleteFramebuffers(1, &_emuThreadFBO);
        _emuThreadFBO = 0;
    }
}

/// Returns function pointers for the active rendering API.
/// For GL ES: statically linked symbols via dlsym.
/// For Vulkan: routes through vkGetInstanceProcAddr / vkGetDeviceProcAddr.
- (void *_Nullable)getProcAddress:(const char *_Nonnull)symbol {
    if (!symbol) {
        return NULL;
    }

    switch (current_context_type) {
        case RETRO_HW_CONTEXT_OPENGLES2:
        case RETRO_HW_CONTEXT_OPENGLES3:
        case RETRO_HW_CONTEXT_OPENGLES_VERSION:
        case RETRO_HW_CONTEXT_OPENGL:
        case RETRO_HW_CONTEXT_OPENGL_CORE:
            return dlsym(RTLD_DEFAULT, symbol);

        case RETRO_HW_CONTEXT_VULKAN:
            if (vkGetDeviceProcAddr && vulkan_device) {
                PFN_vkVoidFunction fn = vkGetDeviceProcAddr(vulkan_device, symbol);
                if (fn) return (void *)fn;
            }
            if (vkGetInstanceProcAddr && vulkan_instance) {
                PFN_vkVoidFunction fn = vkGetInstanceProcAddr(vulkan_instance, symbol);
                if (fn) return (void *)fn;
            }
            if (vkGetInstanceProcAddr) {
                PFN_vkVoidFunction fn = vkGetInstanceProcAddr(NULL, symbol);
                if (fn) return (void *)fn;
            }
            DLOG(@"Vulkan symbol not found: %s", symbol);
            return NULL;

        default:
            break;
    }

    return NULL;
}

- (BOOL)getHardwareRenderInterface:(const struct retro_hw_render_interface **)renderInterface {
    if (!renderInterface) {
        return NO;
    }

    *renderInterface = NULL;

    if (current_context_type != RETRO_HW_CONTEXT_VULKAN || !hardware_context_active) {
        return NO;
    }

    [self refreshVulkanRenderInterface];
    if (vulkan_render_interface.interface_version != RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION) {
        return NO;
    }

    *renderInterface = (const struct retro_hw_render_interface *)&vulkan_render_interface;
    return YES;
}

#pragma mark - MoltenVK/Vulkan Support Methods

- (BOOL)loadMoltenVKLibrary {
    // First: check if vkGetInstanceProcAddr is already in the process image.
    // This succeeds when MoltenVK is a dynamic framework linked into the app.
    {
        void *sym = dlsym(RTLD_DEFAULT, "vkGetInstanceProcAddr");
        if (sym) {
            vulkan_library = RTLD_DEFAULT;
            ILOG(@"MoltenVK symbols already available via RTLD_DEFAULT");
            return YES;
        }
    }

    // Try bundle-relative paths before hard-coded ones.
    NSBundle *mainBundle = NSBundle.mainBundle;
    NSString *fwPath = [mainBundle.privateFrameworksPath
                        stringByAppendingPathComponent:@"MoltenVK.framework/MoltenVK"];
    NSString *bundlePath = [[mainBundle bundlePath]
                             stringByAppendingPathComponent:@"Frameworks/MoltenVK.framework/MoltenVK"];

    NSMutableArray<NSString *> *bundlePaths = [NSMutableArray array];
    if (fwPath) {
        [bundlePaths addObject:fwPath];
    }
    if (bundlePath) {
        [bundlePaths addObject:bundlePath];
    }
    for (NSString *p in bundlePaths) {
        if (!p) continue;
        vulkan_library = dylib_load(p.UTF8String);
        if (vulkan_library) {
            ILOG(@"MoltenVK library loaded from bundle path: %@", p);
            return YES;
        }
        DLOG(@"Failed to load MoltenVK from %@", p);
    }

    const char* hardcodedPaths[] = {
        "@rpath/MoltenVK.framework/MoltenVK",
        "MoltenVK.framework/MoltenVK",
        "MoltenVK",
        "../Contents/MoltenVK.framework/MoltenVK",
        "/System/Library/Frameworks/MoltenVK.framework/MoltenVK",
        "/usr/local/lib/libMoltenVK.dylib",
        NULL
    };

    for (int i = 0; hardcodedPaths[i] != NULL; i++) {
        vulkan_library = dylib_load(hardcodedPaths[i]);
        if (vulkan_library) {
            ILOG(@"MoltenVK library loaded from: %s", hardcodedPaths[i]);
            return YES;
        }
        DLOG(@"Failed to load MoltenVK from: %s", hardcodedPaths[i]);
    }

    ELOG(@"Failed to load MoltenVK library from any known path");
    return NO;
}

- (void)unloadMoltenVKLibrary {
    if (vulkan_library && vulkan_library != RTLD_DEFAULT) {
        dylib_close(vulkan_library);
        vulkan_library = NULL;
        ILOG(@"MoltenVK library unloaded");
    } else if (vulkan_library == RTLD_DEFAULT) {
        vulkan_library = NULL;
        ILOG(@"MoltenVK (RTLD_DEFAULT) reference released");
    }
}

- (BOOL)loadVulkanFunctions {
    if (!vulkan_library) {
        ELOG(@"Cannot load Vulkan functions: MoltenVK library not loaded");
        return NO;
    }

    // When vulkan_library == RTLD_DEFAULT, use RTLD_DEFAULT for the initial
    // dlsym; otherwise use dylib_proc (which is a thin wrapper around dlsym).
    void *libHandle = (vulkan_library == RTLD_DEFAULT) ? RTLD_DEFAULT : vulkan_library;
    vkGetInstanceProcAddr = (PFN_vkVoidFunction (*)(VkInstance, const char*))dlsym(libHandle, "vkGetInstanceProcAddr");
    if (!vkGetInstanceProcAddr) {
        ELOG(@"Failed to load vkGetInstanceProcAddr");
        return NO;
    }

    // Load global functions (don't require instance)
    vkCreateInstance = (VkResult (*)(const void*, const void*, VkInstance*))vkGetInstanceProcAddr(NULL, "vkCreateInstance");
    if (!vkCreateInstance) {
        ELOG(@"Failed to load vkCreateInstance");
        return NO;
    }

    ILOG(@"Essential Vulkan functions loaded successfully");
    return YES;
}

- (BOOL)createVulkanInstance {
    // Minimal VkApplicationInfo structure
    struct {
        int sType;           // VK_STRUCTURE_TYPE_APPLICATION_INFO
        const void* pNext;
        const char* pApplicationName;
        uint32_t applicationVersion;
        const char* pEngineName;
        uint32_t engineVersion;
        uint32_t apiVersion;
    } appInfo = {
        .sType = 0, // VK_STRUCTURE_TYPE_APPLICATION_INFO
        .pNext = NULL,
        .pApplicationName = "PVLibRetro",
        .applicationVersion = 1,
        .pEngineName = "PVLibRetro",
        .engineVersion = 1,
        .apiVersion = 0x00400000 // VK_API_VERSION_1_0
    };

    // Minimal VkInstanceCreateInfo structure
    struct {
        int sType;           // VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
        const void* pNext;
        uint32_t flags;
        const void* pApplicationInfo;
        uint32_t enabledLayerCount;
        const char* const* ppEnabledLayerNames;
        uint32_t enabledExtensionCount;
        const char* const* ppEnabledExtensionNames;
    } createInfo = {
        .sType = 1, // VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
        .pNext = NULL,
        .flags = 0,
        .pApplicationInfo = &appInfo,
        .enabledLayerCount = 0,
        .ppEnabledLayerNames = NULL,
        .enabledExtensionCount = 0,
        .ppEnabledExtensionNames = NULL
    };

    VkResult result = vkCreateInstance(&createInfo, NULL, &vulkan_instance);
    if (result != 0) { // VK_SUCCESS = 0
        ELOG(@"Failed to create Vulkan instance, result: %d", result);
        return NO;
    }

    // Load instance-specific functions
    vkDestroyInstance = (void (*)(VkInstance, const void*))vkGetInstanceProcAddr(vulkan_instance, "vkDestroyInstance");
    vkEnumeratePhysicalDevices = (VkResult (*)(VkInstance, uint32_t*, VkPhysicalDevice*))vkGetInstanceProcAddr(vulkan_instance, "vkEnumeratePhysicalDevices");
    vkCreateDevice = (VkResult (*)(VkPhysicalDevice, const void*, const void*, VkDevice*))vkGetInstanceProcAddr(vulkan_instance, "vkCreateDevice");

    if (!vkDestroyInstance || !vkEnumeratePhysicalDevices || !vkCreateDevice) {
        ELOG(@"Failed to load instance-specific Vulkan functions");
        return NO;
    }

    ILOG(@"Vulkan instance created successfully");
    return YES;
}

- (void)destroyVulkanInstance {
    if (vulkan_instance && vkDestroyInstance) {
        vkDestroyInstance(vulkan_instance, NULL);
        vulkan_instance = NULL;
        ILOG(@"Vulkan instance destroyed");
    }
}

- (BOOL)selectVulkanPhysicalDevice {
    if (!vulkan_instance || !vkEnumeratePhysicalDevices) {
        ELOG(@"Cannot select physical device: Vulkan instance not created");
        return NO;
    }

    uint32_t deviceCount = 0;
    VkResult result = vkEnumeratePhysicalDevices(vulkan_instance, &deviceCount, NULL);
    if (result != 0 || deviceCount == 0) {
        ELOG(@"No Vulkan physical devices found, result: %d, count: %d", result, deviceCount);
        return NO;
    }

    // Just use the first available device for simplicity
    VkPhysicalDevice devices[1];
    uint32_t requestCount = 1;
    result = vkEnumeratePhysicalDevices(vulkan_instance, &requestCount, devices);
    if (result != 0 || requestCount == 0) {
        ELOG(@"Failed to get Vulkan physical device, result: %d", result);
        return NO;
    }

    vulkan_physical_device = devices[0];
    ILOG(@"Vulkan physical device selected");
    return YES;
}

- (BOOL)createVulkanDevice {
    if (!vulkan_physical_device || !vkCreateDevice) {
        ELOG(@"Cannot create device: Physical device not selected");
        return NO;
    }

    // Minimal queue create info
    float queuePriority = 1.0f;
    struct {
        int sType;           // VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
        const void* pNext;
        uint32_t flags;
        uint32_t queueFamilyIndex;
        uint32_t queueCount;
        const float* pQueuePriorities;
    } queueCreateInfo = {
        .sType = 2, // VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
        .pNext = NULL,
        .flags = 0,
        .queueFamilyIndex = 0, // Assume graphics queue family 0
        .queueCount = 1,
        .pQueuePriorities = &queuePriority
    };

    // Minimal device create info
    struct {
        int sType;           // VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
        const void* pNext;
        uint32_t flags;
        uint32_t queueCreateInfoCount;
        const void* pQueueCreateInfos;
        uint32_t enabledLayerCount;
        const char* const* ppEnabledLayerNames;
        uint32_t enabledExtensionCount;
        const char* const* ppEnabledExtensionNames;
        const void* pEnabledFeatures;
    } createInfo = {
        .sType = 3, // VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
        .pNext = NULL,
        .flags = 0,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queueCreateInfo,
        .enabledLayerCount = 0,
        .ppEnabledLayerNames = NULL,
        .enabledExtensionCount = 0,
        .ppEnabledExtensionNames = NULL,
        .pEnabledFeatures = NULL
    };

    VkResult result = vkCreateDevice(vulkan_physical_device, &createInfo, NULL, &vulkan_device);
    if (result != 0) {
        ELOG(@"Failed to create Vulkan device, result: %d", result);
        return NO;
    }

    // Load device-specific functions
    vkGetDeviceProcAddr = (PFN_vkVoidFunction (*)(VkDevice, const char*))vkGetInstanceProcAddr(vulkan_instance, "vkGetDeviceProcAddr");
    vkDestroyDevice = (void (*)(VkDevice, const void*))vkGetDeviceProcAddr(vulkan_device, "vkDestroyDevice");
    vkGetDeviceQueue = (void (*)(VkDevice, uint32_t, uint32_t, VkQueue*))vkGetDeviceProcAddr(vulkan_device, "vkGetDeviceQueue");

    if (!vkGetDeviceProcAddr || !vkDestroyDevice || !vkGetDeviceQueue) {
        ELOG(@"Failed to load device-specific Vulkan functions");
        return NO;
    }

    ILOG(@"Vulkan device created successfully");
    return YES;
}

- (void)destroyVulkanDevice {
    if (vulkan_device && vkDestroyDevice) {
        vkDestroyDevice(vulkan_device, NULL);
        vulkan_device = NULL;
        vulkan_queue = NULL;
        ILOG(@"Vulkan device destroyed");
    }
}

- (void)getVulkanDeviceQueue {
    if (vulkan_device && vkGetDeviceQueue) {
        vkGetDeviceQueue(vulkan_device, 0, 0, &vulkan_queue); // Queue family 0, queue index 0
        ILOG(@"Vulkan device queue obtained");
    }
}

@end

#pragma clang diagnostic pop
#endif // !TARGET_OS_MACCATALYST
