#ifndef SID_XMP_H
#define SID_XMP_H
#include <stdint.h>
#include <stddef.h>

enum {
    SID_XMP_OK = 1,
    SID_XMP_FAILURE = 0,
    SID_XMP_DTD = -1,
    SID_XMP_RATING = -2,
    SID_XMP_FLAG = -3,
    SID_XMP_MALFORMED = -4,
    SID_XMP_UNSUPPORTED = -5
};
typedef struct {
    int32_t status;
    int8_t rating; // parse only, -1 when absent
    int8_t flag;   // parse only, -1 reject, 0 none, 1 pick
    uint8_t *bytes;
    size_t len;
} sid_xmp_result;

// Inputs are borrowed for one call. Return successful patch bytes exactly once
// with sid_xmp_free, passing the original length. Other results own no storage.
sid_xmp_result sid_xmp_parse(const uint8_t *data, size_t len);
sid_xmp_result sid_xmp_patch(const uint8_t *data, size_t len, uint8_t rating, int8_t flag);
void sid_xmp_free(uint8_t *bytes, size_t len);
#endif
