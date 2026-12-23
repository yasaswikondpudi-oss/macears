#include "CaptureFIFO.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct capture_fifo {
    float *left;
    float *right;
    capture_block *blocks;
    uint32_t capacity_frames;
    uint32_t capacity_blocks;
    // Running totals. They never wrap in practice, and the difference between
    // written and read is what is waiting in the queue.
    _Atomic uint64_t frames_read;
    _Atomic uint64_t blocks_written;
    _Atomic uint64_t blocks_read;
    _Atomic uint64_t dropped;
    uint64_t frames_written;  // producer only
};

capture_fifo *capture_fifo_create(uint32_t capacity_frames, uint32_t capacity_blocks) {
    if (capacity_frames == 0 || capacity_blocks == 0) return NULL;
    capture_fifo *fifo = calloc(1, sizeof *fifo);
    if (!fifo) return NULL;
    fifo->left = calloc(capacity_frames, sizeof(float));
    fifo->right = calloc(capacity_frames, sizeof(float));
    fifo->blocks = calloc(capacity_blocks, sizeof(capture_block));
    fifo->capacity_frames = capacity_frames;
    fifo->capacity_blocks = capacity_blocks;
    atomic_init(&fifo->frames_read, 0);
    atomic_init(&fifo->blocks_written, 0);
    atomic_init(&fifo->blocks_read, 0);
    atomic_init(&fifo->dropped, 0);
    if (!fifo->left || !fifo->right || !fifo->blocks) {
        capture_fifo_destroy(fifo);
        return NULL;
    }
    return fifo;
}

void capture_fifo_destroy(capture_fifo *fifo) {
    if (!fifo) return;
    free(fifo->left);
    free(fifo->right);
    free(fifo->blocks);
    free(fifo);
}

// Adds one interleaved channel into a stretch of a mono buffer.
static void mix_channel(float *restrict into, const float *restrict from, uint32_t stride, uint32_t frames) {
    for (uint32_t i = 0; i < frames; i++) into[i] += from[(size_t)i * stride];
}

static void fold_to_stereo(capture_fifo *fifo, uint32_t at, uint32_t skip, uint32_t frames,
                           const capture_source *sources, uint32_t source_count, uint32_t total_channels) {
    float *left = fifo->left + at;
    float *right = fifo->right + at;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    uint32_t channel = 0;
    for (uint32_t s = 0; s < source_count; s++) {
        const capture_source source = sources[s];
        for (uint32_t c = 0; c < source.channels; c++, channel++) {
            if (!source.samples) continue;
            const float *from = source.samples + (size_t)skip * source.channels + c;
            if (total_channels == 1) {
                mix_channel(left, from, source.channels, frames);
                mix_channel(right, from, source.channels, frames);
            } else {
                mix_channel(channel % 2 == 0 ? left : right, from, source.channels, frames);
            }
        }
    }
}

bool capture_fifo_write(capture_fifo *fifo, const capture_source *sources, uint32_t source_count,
                        uint64_t host_time, double sample_time, uint32_t flags) {
    uint32_t frames = 0, total_channels = 0;
    for (uint32_t s = 0; s < source_count; s++) {
        if (sources[s].channels == 0) continue;
        total_channels += sources[s].channels;
        if (frames == 0 || sources[s].frames < frames) frames = sources[s].frames;
    }
    if (frames == 0) return true;

    const uint64_t blocks_written = atomic_load_explicit(&fifo->blocks_written, memory_order_relaxed);
    const uint64_t blocks_read = atomic_load_explicit(&fifo->blocks_read, memory_order_acquire);
    const uint64_t frames_read = atomic_load_explicit(&fifo->frames_read, memory_order_acquire);
    const uint64_t waiting = fifo->frames_written - frames_read;
    if (blocks_written - blocks_read >= fifo->capacity_blocks || waiting + frames > fifo->capacity_frames) {
        atomic_fetch_add_explicit(&fifo->dropped, 1, memory_order_relaxed);
        return false;
    }

    const uint32_t at = (uint32_t)(fifo->frames_written % fifo->capacity_frames);
    const uint32_t room = fifo->capacity_frames - at;
    const uint32_t first = frames < room ? frames : room;
    fold_to_stereo(fifo, at, 0, first, sources, source_count, total_channels);
    if (first < frames) fold_to_stereo(fifo, 0, first, frames - first, sources, source_count, total_channels);
    fifo->frames_written += frames;

    capture_block *block = &fifo->blocks[blocks_written % fifo->capacity_blocks];
    block->frames = frames;
    block->flags = flags;
    block->hostTime = host_time;
    block->sampleTime = sample_time;
    atomic_store_explicit(&fifo->blocks_written, blocks_written + 1, memory_order_release);
    return true;
}

bool capture_fifo_peek(capture_fifo *fifo, capture_block *block) {
    const uint64_t read = atomic_load_explicit(&fifo->blocks_read, memory_order_relaxed);
    if (read == atomic_load_explicit(&fifo->blocks_written, memory_order_acquire)) return false;
    *block = fifo->blocks[read % fifo->capacity_blocks];
    return true;
}

void capture_fifo_read(capture_fifo *fifo, float *left, float *right) {
    capture_block block;
    if (!capture_fifo_peek(fifo, &block)) return;
    const uint64_t frames_read = atomic_load_explicit(&fifo->frames_read, memory_order_relaxed);
    const uint32_t at = (uint32_t)(frames_read % fifo->capacity_frames);
    const uint32_t room = fifo->capacity_frames - at;
    const uint32_t first = block.frames < room ? block.frames : room;
    memcpy(left, fifo->left + at, first * sizeof(float));
    memcpy(right, fifo->right + at, first * sizeof(float));
    memcpy(left + first, fifo->left, (block.frames - first) * sizeof(float));
    memcpy(right + first, fifo->right, (block.frames - first) * sizeof(float));
    atomic_store_explicit(&fifo->frames_read, frames_read + block.frames, memory_order_release);
    atomic_fetch_add_explicit(&fifo->blocks_read, 1, memory_order_release);
}

uint64_t capture_fifo_dropped(const capture_fifo *fifo) {
    return atomic_load_explicit(&((capture_fifo *)fifo)->dropped, memory_order_relaxed);
}

uint64_t capture_fifo_callbacks(const capture_fifo *fifo) {
    return atomic_load_explicit(&((capture_fifo *)fifo)->blocks_written, memory_order_relaxed)
         + capture_fifo_dropped(fifo);
}

#if defined(__APPLE__)

// More streams than any interface I know of; the rest would be ignored.
enum { MAX_SOURCES = 32 };

static OSStatus capture_callback(AudioObjectID device, const AudioTimeStamp *now,
                                 const AudioBufferList *input, const AudioTimeStamp *input_time,
                                 AudioBufferList *output, const AudioTimeStamp *output_time, void *client) {
    (void)device; (void)now; (void)output_time;
    capture_source sources[MAX_SOURCES];
    uint32_t count = 0;
    if (input) {
        for (uint32_t i = 0; i < input->mNumberBuffers && count < MAX_SOURCES; i++) {
            const AudioBuffer *buffer = &input->mBuffers[i];
            if (buffer->mNumberChannels == 0) continue;
            sources[count].samples = buffer->mData;
            sources[count].channels = buffer->mNumberChannels;
            sources[count].frames = buffer->mDataByteSize / (uint32_t)(sizeof(float) * buffer->mNumberChannels);
            count++;
        }
    }
    uint32_t flags = 0;
    if (input_time->mFlags & kAudioTimeStampHostTimeValid) flags |= CAPTURE_HOST_TIME_VALID;
    if (input_time->mFlags & kAudioTimeStampSampleTimeValid) flags |= CAPTURE_SAMPLE_TIME_VALID;
    if (count) capture_fifo_write(client, sources, count, input_time->mHostTime, input_time->mSampleTime, flags);

    // This device is only ever read, but whatever output it has must stay silent.
    if (output) {
        for (uint32_t i = 0; i < output->mNumberBuffers; i++) {
            if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
        }
    }
    return noErr;
}

OSStatus capture_fifo_attach(capture_fifo *fifo, AudioObjectID device, AudioDeviceIOProcID *out_proc) {
    return AudioDeviceCreateIOProcID(device, capture_callback, fifo, out_proc);
}

#endif
