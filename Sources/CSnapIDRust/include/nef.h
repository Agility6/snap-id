#ifndef SID_NEF_H
#define SID_NEF_H
#include <stdint.h>
#include <stddef.h>

typedef struct {
    int64_t seconds;
    uint32_t has_date;
    uint32_t orientation;
} sid_nef_metadata_t;

typedef struct {
    uint32_t start;
    uint32_t length;
} sid_nef_candidate_t;

typedef struct {
    const sid_nef_candidate_t *data;
    size_t count;
} sid_nef_candidates_t;

// Header bytes (up to 512 KiB) are borrowed only for the duration of each call.
sid_nef_metadata_t sid_nef_metadata(const uint8_t *data, size_t len);
sid_nef_candidates_t sid_nef_candidates(const uint8_t *data, size_t len, uint64_t file_size);
// Return each result unchanged exactly once. Empty results are safe to free.
void sid_nef_candidates_free(sid_nef_candidates_t ranges);
#endif
