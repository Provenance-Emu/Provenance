#pragma once

// Play!'s Mac libretro renderer uses desktop GL on the retro_run thread.
// Read its offscreen framebuffer into the same BGRA stream as software cores.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include <cstdint>
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <vector>
#include <algorithm>

class PVCatalystPlayGL {
    CGLContextObj context = nullptr;
    GLuint fbo = 0, color = 0, depth = 0;
    unsigned width = 0, height = 0;
    std::vector<uint32_t> pixels;

    void attach(GLenum attachment, GLenum format) {
        GLuint &buffer = attachment == GL_COLOR_ATTACHMENT0 ? color : depth;
        if (!buffer) glGenRenderbuffers(1, &buffer);
        glBindRenderbuffer(GL_RENDERBUFFER, buffer);
        glRenderbufferStorage(GL_RENDERBUFFER, format, width, height);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, attachment, GL_RENDERBUFFER, buffer);
    }

public:
    ~PVCatalystPlayGL() { close(); }

    bool open() {
        close();
        CGLPixelFormatAttribute attributes[] = {
            kCGLPFAOpenGLProfile, static_cast<CGLPixelFormatAttribute>(kCGLOGLPVersion_GL4_Core),
            kCGLPFAAccelerated, static_cast<CGLPixelFormatAttribute>(0)
        };
        CGLPixelFormatObj pixelFormat = nullptr;
        GLint count = 0;
        if (CGLChoosePixelFormat(attributes, &pixelFormat, &count) != kCGLNoError || !pixelFormat) return false;
        CGLError result = CGLCreateContext(pixelFormat, nullptr, &context);
        CGLReleasePixelFormat(pixelFormat);
        return result == kCGLNoError && context;
    }

    bool active() const { return context != nullptr; }
    bool makeCurrent() const { return context && CGLSetCurrentContext(context) == kCGLNoError; }
    GLuint framebuffer() const { return fbo; }

    bool prepare(unsigned w, unsigned h) {
        if (!makeCurrent()) return false;
        GLint limit = 0;
        glGetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &limit);
        if (!w || !h || limit <= 0 || w > (unsigned)limit || h > (unsigned)limit) return false;
        // GLideN64 can change video modes after caching the presentation FBO.
        if (fbo && w == width && h == height) return true;
        width = w;
        height = h;
        if (!fbo) glGenFramebuffers(1, &fbo);
        glBindFramebuffer(GL_FRAMEBUFFER, fbo);
        attach(GL_COLOR_ATTACHMENT0, GL_RGBA8);
        attach(GL_DEPTH_ATTACHMENT, GL_DEPTH_COMPONENT24);
        glBindRenderbuffer(GL_RENDERBUFFER, 0);
        return glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    }

    const void *read(unsigned w, unsigned h, bool bottomLeft) {
        if (!fbo || !w || !h || w > width || h > height || CGLGetCurrentContext() != context) return nullptr;
        pixels.resize(size_t(w) * h);
        GLint previous, pack, row, skipRows, skipPixels, alignment;
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &previous);
        glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &pack);
        glGetIntegerv(GL_PACK_ROW_LENGTH, &row);
        glGetIntegerv(GL_PACK_SKIP_ROWS, &skipRows);
        glGetIntegerv(GL_PACK_SKIP_PIXELS, &skipPixels);
        glGetIntegerv(GL_PACK_ALIGNMENT, &alignment);
        glBindFramebuffer(GL_READ_FRAMEBUFFER, fbo);
        glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
        glPixelStorei(GL_PACK_ROW_LENGTH, 0);
        glPixelStorei(GL_PACK_SKIP_ROWS, 0);
        glPixelStorei(GL_PACK_SKIP_PIXELS, 0);
        glPixelStorei(GL_PACK_ALIGNMENT, 4);
        glReadPixels(0, 0, w, h, GL_BGRA, GL_UNSIGNED_BYTE, pixels.data());
        glPixelStorei(GL_PACK_ALIGNMENT, alignment);
        glPixelStorei(GL_PACK_SKIP_PIXELS, skipPixels);
        glPixelStorei(GL_PACK_SKIP_ROWS, skipRows);
        glPixelStorei(GL_PACK_ROW_LENGTH, row);
        glBindBuffer(GL_PIXEL_PACK_BUFFER, pack);
        glBindFramebuffer(GL_READ_FRAMEBUFFER, previous);
        if (bottomLeft) {
            for (size_t y = 0; y < h / 2; ++y) {
                auto first = pixels.begin() + y * w;
                std::swap_ranges(first, first + w, pixels.begin() + (h - y - 1) * w);
            }
        }
        return pixels.data();
    }

    void close() {
        if (!context) return;
        if (CGLGetCurrentContext() == context) CGLSetCurrentContext(nullptr);
        // The context is unshared. Releasing it frees the framebuffer and both attachments.
        CGLReleaseContext(context);
        context = nullptr;
        fbo = color = depth = 0;
        std::vector<uint32_t>().swap(pixels);
    }
};
#pragma clang diagnostic pop
