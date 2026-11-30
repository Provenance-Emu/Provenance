// Provenance prefix header for fceux's core build, passed with `-include` to
// every C++ file of the `fceux` / `libfceu` target.
//
// fceux/src/fceu.cpp gets its driver declarations (driver.h and the globals
// below) from a driver header, and upstream only includes one for the Windows
// and Qt drivers. Provenance is neither, so this header supplies them. The
// globals are defined in PVFCEUEmulatorCore.mm.
#pragma once

#ifdef __cplusplus
#include "driver.h"

extern int dendy;
extern int pal_emulation;
extern bool swapDuty;
#endif
