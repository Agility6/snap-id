#ifndef SID_SCAN_H
#define SID_SCAN_H
#include <stdint.h>
#include <stddef.h>

typedef struct sid_scan_handle sid_scan_handle;
// Called synchronously on the caller's thread only. Nonzero cancels.
typedef uint8_t (*sid_scan_cancelled)(void);
enum { SID_SCAN_OK = 1, SID_SCAN_CANCELLED, SID_SCAN_UNREADABLE };
enum { SID_SCAN_RAW = 1, SID_SCAN_XMP, SID_SCAN_FOLDER, SID_SCAN_STAT_ERROR };
typedef struct {
    const uint8_t *name;
    size_t length;
    uint32_t kind;
} sid_scan_entry;
typedef struct {
    sid_scan_handle *handle;
    const sid_scan_entry *entries;
    size_t count;
} sid_scan_listing;

enum { SID_SCAN_MISSING = 1, SID_SCAN_EXISTING, SID_SCAN_AMBIGUOUS,
       SID_SCAN_UNSAFE, SID_SCAN_READ_ERROR, SID_SCAN_INVALID_XMP,
       SID_SCAN_RAW_ERROR, SID_SCAN_DIRECTORY, SID_SCAN_ENTRY_ERROR };
typedef struct {
    size_t index, sidecar; // sidecar == index for synthesized .xmp path
    int64_t seconds;        // INT64_MIN if undated
    uint32_t orientation, state;
    int32_t detail;         // underlying XMP parser or safe-read error
    int8_t rating, flag;    // rating -1 if absent
} sid_scan_row;
typedef struct {
    const sid_scan_row *rows;
    size_t count, rating_count;
} sid_scan_result;

// Zero status means invalid arguments or internal failure. Borrow path (UTF-8)
// and keys only for each call. On OK release listing.handle exactly once.
// Run once, exclusively. Both returned arrays live until sid_scan_free.
int32_t sid_scan_list(const uint8_t *path, size_t length, sid_scan_cancelled cancel, sid_scan_listing *out);
// One key per entry. Zero skips a hidden or package entry. Equal positive keys
// identify canonically equivalent, case-sensitive stems. Folders need any positive key.
int32_t sid_scan_run(sid_scan_handle *handle, const size_t *keys, size_t count,
                     sid_scan_cancelled cancel, sid_scan_result *out);
void sid_scan_free(sid_scan_handle *handle);
#endif
