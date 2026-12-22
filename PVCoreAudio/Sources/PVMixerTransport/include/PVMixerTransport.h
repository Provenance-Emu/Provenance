#pragma once
#include <stdint.h>

// One writer per app group. Each host instance has an independent read cursor.
typedef struct PVMixer PVMixer;
PVMixer *PVMixerOpen(const char *path, int writer);
void PVMixerClose(PVMixer *stream);
void PVMixerWrite(PVMixer *stream, const float *left, const float *right, uint32_t count, double rate);
void PVMixerRead(PVMixer *stream, float *left, float *right, uint32_t count, double rate);
