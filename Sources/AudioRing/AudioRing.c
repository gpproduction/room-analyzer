#include "AudioRing.h"
#include <stdatomic.h>
#include <stdlib.h>

struct AudioRing {
    float *buf;
    uint32_t mask;
    _Atomic uint32_t head;   // next write position (writer owns)
    _Atomic uint32_t tail;   // next read position (reader owns)
    _Atomic uint64_t overruns;
};

AudioRing *audio_ring_create(uint32_t capacity) {
    uint32_t cap = 1;
    while (cap < capacity && cap < (1u << 30)) cap <<= 1;
    AudioRing *r = calloc(1, sizeof(AudioRing));
    if (!r) return NULL;
    r->buf = calloc(cap, sizeof(float));
    if (!r->buf) { free(r); return NULL; }
    r->mask = cap - 1;
    atomic_init(&r->head, 0);
    atomic_init(&r->tail, 0);
    atomic_init(&r->overruns, 0);
    return r;
}

void audio_ring_destroy(AudioRing *r) {
    if (!r) return;
    free(r->buf);
    free(r);
}

uint32_t audio_ring_write(AudioRing *r, const float *src, uint32_t count, uint32_t stride) {
    uint32_t head = atomic_load_explicit(&r->head, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&r->tail, memory_order_acquire);
    uint32_t space = (r->mask + 1) - (head - tail);
    uint32_t n = count < space ? count : space;
    if (stride == 0) stride = 1;
    for (uint32_t i = 0; i < n; i++) r->buf[(head + i) & r->mask] = src[(uint64_t)i * stride];
    atomic_store_explicit(&r->head, head + n, memory_order_release);
    if (n < count) atomic_fetch_add_explicit(&r->overruns, count - n, memory_order_relaxed);
    return n;
}

uint32_t audio_ring_read(AudioRing *r, float *dst, uint32_t count) {
    uint32_t tail = atomic_load_explicit(&r->tail, memory_order_relaxed);
    uint32_t head = atomic_load_explicit(&r->head, memory_order_acquire);
    uint32_t avail = head - tail;
    uint32_t n = count < avail ? count : avail;
    for (uint32_t i = 0; i < n; i++) dst[i] = r->buf[(tail + i) & r->mask];
    atomic_store_explicit(&r->tail, tail + n, memory_order_release);
    return n;
}

uint32_t audio_ring_available(const AudioRing *r) {
    return atomic_load_explicit(&((AudioRing *)r)->head, memory_order_acquire)
         - atomic_load_explicit(&((AudioRing *)r)->tail, memory_order_acquire);
}

uint64_t audio_ring_overruns(const AudioRing *r) {
    return atomic_load_explicit(&((AudioRing *)r)->overruns, memory_order_relaxed);
}
