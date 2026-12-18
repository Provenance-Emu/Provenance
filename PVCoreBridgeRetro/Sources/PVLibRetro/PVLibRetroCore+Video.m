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

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wmacro-redefined"
#pragma clang diagnostic ignored "-Wdocumentation"
#pragma clang diagnostic ignored "-Wdocumentation-unknown-command"
#pragma clang diagnostic ignored "-Wstrict-prototypes"

#include "libretro.h"
#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include "dynamic.h"
#include <dynamic/dylib.h>
#include <string/stdstring.h>

#include "command.h"
#include "core_info.h"

#include "managers/state_manager.h"
//#include "audio/audio_driver.h"
//#include "camera/camera_driver.h"
//#include "location/location_driver.h"
//#include "record/record_driver.h"
#include "core.h"
#include "runloop.h"
#include "performance_counters.h"
#include "system.h"
#include "record/record_driver.h"
//#include "queues/message_queue.h"
#include "gfx/video_driver.h"
#include "gfx/video_context_driver.h"
#include "gfx/scaler/scaler.h"
//#include "gfx/video_frame.h"

#include <retro_assert.h>

#include "cores/internal_cores.h"
#include "frontend/frontend_driver.h"
#include "content.h"
#ifdef HAVE_CHEEVOS
#include "cheevos.h"
#endif
#include "retroarch.h"
#include "configuration.h"
#include "general.h"
#include "msg_hash.h"
#include "verbosity.h"

char rotation_lut[4][32] =
{
   "Normal",
   "90 deg",
   "180 deg",
   "270 deg"
};

struct aspect_ratio_elem aspectratio_lut[ASPECT_RATIO_END] = {
   { "4:3",           1.3333f },
   { "16:9",          1.7778f },
   { "16:10",         1.6f },
   { "16:15",         16.0f / 15.0f },
   { "1:1",           1.0f },
   { "2:1",           2.0f },
   { "3:2",           1.5f },
   { "3:4",           0.75f },
   { "4:1",           4.0f },
   { "4:4",           1.0f },
   { "5:4",           1.25f },
   { "6:5",           1.2f },
   { "7:9",           0.7777f },
   { "8:3",           2.6666f },
   { "8:7",           1.1428f },
   { "19:12",         1.5833f },
   { "19:14",         1.3571f },
   { "30:17",         1.7647f },
   { "32:9",          3.5555f },
   { "Config",        0.0f },
   { "Square pixel",  1.0f },
   { "Core provided", 1.0f },
   { "Custom",        0.0f }
};

@implementation PVLibRetroCoreBridge (Video)

# pragma mark - Video

- (NSTimeInterval)frameInterval {
    NSTimeInterval fps = av_info.timing.fps ?: 60;
    VLOG("%f", fps);
    return fps;
}

- (void)swapBuffers {
    if (videoBuffer == videoBufferA) {
        videoBuffer = videoBufferB;
    } else {
        videoBuffer = videoBufferA;
    }
}

-(BOOL)isDoubleBuffered {
    return YES;
}

- (CGFloat)videoWidth {
    return av_info.geometry.base_width;
}

- (CGFloat)videoHeight {
    return av_info.geometry.base_height;
}

- (const void *)videoBuffer {
    return videoBuffer;
}

- (CGRect)screenRect {
    /// Use cached av_info (updated by core_load_game and RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO)
    unsigned height = av_info.geometry.base_height;
    unsigned width = av_info.geometry.base_width;
    return CGRectMake(0, 0, width, height);
}

- (CGSize)aspectSize {
    /// Honour the core's reported aspect_ratio directly. The previous
    /// implementation binned the value into a small set of named ratios and
    /// fell through to 4:3 for anything outside the bins — this clamped 16:9
    /// (1.7778 > 1.7), ultrawide, and any per-core widescreen-hack output.
    /// Mirrors PVThinLibretroFrontend.mm -aspectSize.
    float aspect_ratio = av_info.geometry.aspect_ratio;
    if (aspect_ratio > 0.01f) {
        unsigned height = av_info.geometry.base_height ?: 240;
        return CGSizeMake((CGFloat)((CGFloat)height * aspect_ratio), (CGFloat)height);
    }
    unsigned width  = av_info.geometry.base_width  ?: 256;
    unsigned height = av_info.geometry.base_height ?: 240;
    return CGSizeMake((CGFloat)width, (CGFloat)height);
}

- (CGSize)bufferSize {
    /// Use cached av_info — avoids calling retro_get_system_av_info before core is ready
    unsigned height = av_info.geometry.max_height;
    unsigned width = av_info.geometry.max_width;
    return CGSizeMake(width, height);
}

- (GLenum)pixelFormat {
    // Returns the OpenGL base (unsized) format for the 'format' parameter of
    // glTexImage2D / glTexSubImage2D.  video_callback expands all pixel data
    // to 32-bit before writing to videoBuffer, so the upload format depends
    // only on the in-memory byte order after expansion.
    switch (pix_fmt)
    {
        case RETRO_PIXEL_FORMAT_0RGB1555:
        case RETRO_PIXEL_FORMAT_RGB565:
            // Both 16-bit formats are expanded to RGBA8 in video_callback.
            return GL_RGBA;
        case RETRO_PIXEL_FORMAT_XRGB8888:
            // Little-endian memory layout after copy: [B][G][R][A].
            // GL_BGRA_EXT maps byte[0]→B, byte[1]→G, byte[2]→R, byte[3]→A.
#if !TARGET_OS_OSX && !TARGET_OS_MACCATALYST
            return GL_BGRA_EXT;
#else
            return GL_BGRA;
#endif
        default:
            return GL_RGBA;
    }
}

- (GLenum)internalPixelFormat {
    // internalformat for glTexImage2D must be a sized or base internal format.
    //
    // GL_RGBA is universally valid on both OpenGL ES 2.0 (iOS/tvOS) and desktop
    // OpenGL (macOS).  EXT_texture_format_BGRA8888 allows GL_BGRA_EXT as
    // internalformat on some GLES 2.0 implementations, but using GL_RGBA is
    // always legal and avoids GL_INVALID_ENUM on implementations that don't
    // fully expose the extension.  The upload format (-pixelFormat) remains
    // GL_BGRA_EXT/GL_BGRA so the driver can do a zero-copy upload.
    // All pixel formats (including XRGB8888) use GL_RGBA as internal storage.
    (void)pix_fmt;
    return GL_RGBA;
}

- (GLenum)pixelType {
    // video_callback writes all formats as packed 8-bit-per-channel data.
    return GL_UNSIGNED_BYTE;
}

@end

#pragma clang diagnostic pop
#endif // !TARGET_OS_MACCATALYST
