#ifndef AUDIO_RING_H
#define AUDIO_RING_H

#include <stdint.h>

/// A single-producer, single-consumer ring of float samples. The audio tap writes, the
/// measuring queue reads; neither ever waits for the other or takes a lock.
typedef struct AudioRing AudioRing;

/// capacity is rounded up to a power of two. Returns NULL if memory can't be had.
AudioRing *audio_ring_create(uint32_t capacity);
void audio_ring_destroy(AudioRing *ring);

/// Writer side. Copies up to count samples (every `stride`th float from src) and returns how
/// many fit. Samples that don't fit are dropped and counted in audio_ring_overruns.
uint32_t audio_ring_write(AudioRing *ring, const float *src, uint32_t count, uint32_t stride);

/// Reader side. Copies up to count samples into dst and returns how many were read.
uint32_t audio_ring_read(AudioRing *ring, float *dst, uint32_t count);

uint32_t audio_ring_available(const AudioRing *ring);
uint64_t audio_ring_overruns(const AudioRing *ring);

#endif
