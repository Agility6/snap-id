#ifndef SID_SAVE_H
#define SID_SAVE_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

typedef struct { const uint8_t *ptr; size_t len; } SidSaveBytes;
typedef struct { uint8_t rating; int8_t flag; } SidSaveCull;
// Inputs borrowed for the duration of the call. State 0 missing, 1 existing.
// 0 internal failure, -1 unsafe, -2 changed, -3 packet, -4 read, -5 write.
// write returns 1 unchanged or 2 committed, replace returns 1 committed.
int32_t sid_save_write(SidSaveBytes raw, SidSaveBytes path, uint8_t state, SidSaveCull before, SidSaveCull after);
int32_t sid_save_replace(SidSaveBytes path, uint8_t present, SidSaveBytes original, SidSaveBytes output);
// 1 absent, 2 present. Only on 2, release the unmodified result exactly once.
int32_t sid_save_read(SidSaveBytes path, SidSaveBytes *out);
void sid_save_free(SidSaveBytes bytes);

typedef struct { uint32_t kind; SidSaveCull before, after; uint64_t id, wait_ns; } SidSaveStep;
uint64_t sid_save_new(void);
void sid_save_drop(uint64_t queue);
bool sid_save_enqueue(uint64_t queue, uint64_t id, SidSaveCull before, SidSaveCull after);
enum { SID_SAVE_DRAINED = 1, SID_SAVE_WAIT, SID_SAVE_SUBMIT, SID_SAVE_SKIP, SID_SAVE_FAILED };
SidSaveStep sid_save_next(uint64_t queue);
enum { SID_SAVE_RELEASE = 1, SID_SAVE_SUPERSEDED, SID_SAVE_RETAIN_FOR_RETRY };
int32_t sid_save_finish(uint64_t queue, uint64_t id, bool success);
bool sid_save_retry(uint64_t queue);
void sid_save_discard(uint64_t queue);
#endif
