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
#endif
