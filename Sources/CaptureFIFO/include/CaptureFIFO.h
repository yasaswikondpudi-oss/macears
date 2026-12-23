// A single-producer, single-consumer queue that carries audio from the
// real-time thread to the recorder without locks or memory allocation.

#ifndef CAPTURE_FIFO_H
#define CAPTURE_FIFO_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct capture_fifo capture_fifo;

enum {
    CAPTURE_HOST_TIME_VALID = 1u << 0,
    CAPTURE_SAMPLE_TIME_VALID = 1u << 1,
};

/// One audio callback's worth of stereo sound.
typedef struct {
    uint32_t frames;
    uint32_t flags;
    /// When the first frame happened, in the machine's own clock ticks.
    uint64_t hostTime;
    /// Position of the first frame on the device's sample clock.
    double sampleTime;
} capture_block;

/// Interleaved 32-bit float audio from one device stream.
typedef struct {
    const float *_Nullable samples;
    uint32_t channels;
    uint32_t frames;
} capture_source;

capture_fifo *_Nullable capture_fifo_create(uint32_t capacity_frames, uint32_t capacity_blocks);
void capture_fifo_destroy(capture_fifo *_Nullable fifo);

/// Real-time safe. Folds every channel down to stereo at full level: channels
/// 1, 3, 5… add up to the left side, 2, 4, 6… to the right. An app plays into
/// one pair and leaves the others at zero, so this returns that pair untouched,
/// whichever outputs of a big interface it is routed to. A single channel goes
/// to both sides. Returns false, and counts a drop, if the reader fell behind.
bool capture_fifo_write(capture_fifo *_Nonnull fifo,
                        const capture_source *_Nonnull sources, uint32_t source_count,
                        uint64_t host_time, double sample_time, uint32_t flags);

/// Describes the oldest unread block without removing it. False if there is none.
bool capture_fifo_peek(capture_fifo *_Nonnull fifo, capture_block *_Nonnull block);

/// Copies the block that `capture_fifo_peek` described and removes it.
/// `left` and `right` need room for `block.frames` samples each.
void capture_fifo_read(capture_fifo *_Nonnull fifo, float *_Nonnull left, float *_Nonnull right);

/// Blocks lost because the reader fell behind, since creation.
uint64_t capture_fifo_dropped(const capture_fifo *_Nonnull fifo);

/// Audio callbacks so far. If this stops growing, macOS stopped calling.
uint64_t capture_fifo_callbacks(const capture_fifo *_Nonnull fifo);

#ifdef __cplusplus
}
#endif

#if defined(__APPLE__)
#include <CoreAudio/CoreAudio.h>

/// Registers a real-time callback on `device` that writes everything it
/// captures into `fifo`. The first call on a device containing a process tap
/// makes macOS ask for permission, and does not return until that is answered.
OSStatus capture_fifo_attach(capture_fifo *_Nonnull fifo, AudioObjectID device,
                             AudioDeviceIOProcID _Nullable *_Nonnull out_proc);
#endif

#endif
