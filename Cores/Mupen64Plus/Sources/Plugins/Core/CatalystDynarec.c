#include <TargetConditionals.h>
#if TARGET_OS_MACCATALYST && defined(__arm64__)
#include <dlfcn.h>
#include <pthread.h>

// Catalyst runs on macOS, but its SDK does not declare the macOS W^X
// switch as available. Require the host function before selecting dynarec.
static void (*setJITWriteProtection)(int);
int PVMupenHasJITSupport(void) {
    setJITWriteProtection = dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
    return setJITWriteProtection != NULL;
}

#define pthread_jit_write_protect_np setJITWriteProtection
#include "Core/src/device/r4300/new_dynarec/new_dynarec.c"
#endif
