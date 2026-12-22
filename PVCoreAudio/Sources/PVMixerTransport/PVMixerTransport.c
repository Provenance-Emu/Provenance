#include "PVMixerTransport.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <unistd.h>
#include <math.h>

enum { Capacity = 65536 };
typedef union { float pcm[2]; uint64_t packed; } Frame;
typedef struct {
    _Atomic uint64_t end;
    _Atomic uint32_t rate, block;
    _Atomic uint64_t frames[Capacity];
} Shared;

struct PVMixer {
    int fd, writer;
    Shared *data;
    double position;
    uint64_t initial;
};

PVMixer *PVMixerOpen(const char *path, int writer) {
    int fd = open(path, O_RDWR | O_CREAT, 0600);
    if (fd < 0) return NULL;
    if ((writer && flock(fd, LOCK_EX | LOCK_NB)) || ftruncate(fd, sizeof(Shared))) {
        close(fd);
        return NULL;
    }
    Shared *data = mmap(NULL, sizeof(Shared), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) { close(fd); return NULL; }
    PVMixer *stream = calloc(1, sizeof(PVMixer));
    if (!stream) { munmap(data, sizeof(Shared)); close(fd); return NULL; }
    stream->data = data;
    stream->fd = fd;
    stream->writer = writer;
    stream->initial = atomic_load(&data->end);
    if (writer) atomic_store(&data->rate, 0);
    return stream;
}

void PVMixerClose(PVMixer *stream) {
    if (!stream) return;
    if (stream->writer) atomic_store(&stream->data->rate, 0);
    munmap(stream->data, sizeof(Shared));
    close(stream->fd);
    free(stream);
}

void PVMixerWrite(PVMixer *stream, const float *left, const float *right, uint32_t count, double rate) {
    if (!count || count > Capacity / 4 || !(rate >= 8000 && rate <= 384000)) return;
    Shared *data = stream->data;
    uint64_t end = atomic_load_explicit(&data->end, memory_order_relaxed);
    for (uint32_t i = 0; i < count; ++i) {
        Frame frame = { .pcm = {left[i], right[i]} };
        atomic_store_explicit(&data->frames[(end+i) % Capacity], frame.packed, memory_order_relaxed);
    }
    atomic_store_explicit(&data->block, count, memory_order_relaxed);
    atomic_store_explicit(&data->rate, (uint32_t)rate, memory_order_relaxed);
    atomic_store_explicit(&data->end, end + count, memory_order_release);
}

void PVMixerRead(PVMixer *stream, float *left, float *right, uint32_t count, double rate) {
    Shared *data = stream->data;
    uint64_t end = atomic_load_explicit(&data->end, memory_order_acquire);
    uint32_t source = atomic_load_explicit(&data->rate, memory_order_relaxed);
    uint32_t block = atomic_load_explicit(&data->block, memory_order_relaxed);
    uint32_t i = 0;
    // Never play retained samples when opening a session without a live producer.
    if (source && block && block <= Capacity / 4 && rate > 0 && end > stream->initial) {
        double position = stream->position;
        if (position < stream->initial || position == 0 || end - position > 3 * block + count)
            position = fmax(stream->initial, (double)end - block);
        double step = source / rate;
        for (; i < count && position < end; ++i, position += step) {
            uint64_t index = (uint64_t)position;
            Frame a = { .packed = atomic_load_explicit(&data->frames[index % Capacity], memory_order_relaxed) };
            Frame b = a;
            if (index + 1 < end)
                b.packed = atomic_load_explicit(&data->frames[(index + 1) % Capacity], memory_order_relaxed);
            float t = position - index;
            left[i] = a.pcm[0] + (b.pcm[0] - a.pcm[0]) * t;
            right[i] = a.pcm[1] + (b.pcm[1] - a.pcm[1]) * t;
        }
        stream->position = position;
    } else {
        stream->initial = end;
        stream->position = 0;
    }
    for (; i < count; ++i) left[i] = right[i] = 0;
}
