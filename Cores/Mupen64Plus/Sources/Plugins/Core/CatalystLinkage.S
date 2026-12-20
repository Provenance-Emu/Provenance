#include <TargetConditionals.h>
#if TARGET_OS_MACCATALYST && defined(__arm64__)
#include "Core/src/device/r4300/new_dynarec/arm64/linkage_arm64.S"
#endif
