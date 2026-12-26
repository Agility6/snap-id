#ifndef SID_CACHE_H
#define SID_CACHE_H
#include <stdint.h>
#include <stddef.h>

// One handle per folder and browse size. Zero IDs mean no handle, task or image.
// The actor serializes all calls except claim, which runs on Dispatch workers.
typedef struct { uint8_t accepted, cancel_waiters; uint64_t image; } sid_cache_selection;
typedef struct { uint8_t accepted, delivery; uint64_t image; } sid_cache_response;
typedef struct { uint64_t task; size_t index; uint8_t full; } sid_cache_job;
typedef struct {
    size_t width, height, stride;
    double pixel_width, pixel_height;
    uint8_t success;
} sid_cache_metadata;
typedef struct { uint8_t stored, publish, full; } sid_cache_completion;
typedef struct { size_t resident, peak; } sid_cache_usage;

uint64_t sid_cache_create(size_t count, size_t budget, size_t workers);
void sid_cache_destroy(uint64_t handle);
sid_cache_selection sid_cache_select(uint64_t handle, size_t index);
// An accepted request with neither delivery nor image must wait for publication.
sid_cache_response sid_cache_request(uint64_t handle, size_t index, uint8_t full);
// Call claim once per reservation, then finish once per nonzero task. A stored
// result uses the task number as image ID. Drain evictions after select/finish.
size_t sid_cache_reserve(uint64_t handle);
sid_cache_job sid_cache_claim(uint64_t handle);
sid_cache_completion sid_cache_finish(uint64_t handle, uint64_t task, sid_cache_metadata metadata);
uint64_t sid_cache_eviction(uint64_t handle);
sid_cache_usage sid_cache_stats(uint64_t handle);
// Cancel releases all cached IDs at once. Claimed tasks can still finish.
void sid_cache_cancel(uint64_t handle);
#endif
