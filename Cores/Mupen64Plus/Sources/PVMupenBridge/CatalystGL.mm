#include <TargetConditionals.h>
#if TARGET_OS_MACCATALYST
// Use the same offscreen CGL implementation as the desktop Play! renderer.
#include "../../../../PVCoreBridgeRetro/Sources/PVLibRetro/PVCatalystPlayGL.hpp"

extern "C" void *PVMupenCreateGL(int width, int height) {
    auto *gl = new PVCatalystPlayGL();
    if (gl->open() && gl->prepare(width, height)) return gl;
    delete gl;
    return nullptr;
}

extern "C" bool PVMupenResizeGL(void *renderer, int width, int height) {
    return renderer && static_cast<PVCatalystPlayGL *>(renderer)->prepare(width, height);
}

extern "C" void PVMupenDestroyGL(void *renderer) {
    delete static_cast<PVCatalystPlayGL *>(renderer);
}

extern "C" uint32_t PVMupenFBO(void *renderer) {
    return renderer ? static_cast<PVCatalystPlayGL *>(renderer)->framebuffer() : 0;
}

extern "C" const void *PVMupenReadGL(void *renderer, int width, int height) {
    return renderer ? static_cast<PVCatalystPlayGL *>(renderer)->read(width, height, true) : nullptr;
}
#endif
