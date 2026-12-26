use super::*;
use std::slice;

#[repr(C)]
struct Entry {
    name: *const u8,
    length: usize,
    kind: Kind,
}

// The paths' allocations back the name pointers. Neither the paths nor
// the entries move or mutate after the listing is handed to Swift.
struct Handle {
    items: Vec<Item>,
    entries: Vec<Entry>,
    rows: Option<Vec<Row>>,
}

#[repr(C)]
struct Listing {
    handle: *mut Handle,
    entries: *const Entry,
    count: usize,
}

#[repr(C)]
struct ScanResult {
    rows: *const Row,
    count: usize,
    rating_count: usize,
}

#[no_mangle]
unsafe extern "C" fn sid_scan_list(
    path: *const u8,
    length: usize,
    cancel: Option<Cancel>,
    out: *mut Listing,
) -> i32 {
    crate::guarded(|| {
        let Some(cancel) = cancel else { return 0 };
        if out.is_null() || path.is_null() || length == 0 || length > isize::MAX as usize {
            return 0;
        }
        if cancel() != 0 {
            return CANCELLED;
        }
        let bytes = unsafe { slice::from_raw_parts(path, length) };
        let Ok(folder) = std::str::from_utf8(bytes) else {
            return 0;
        };
        if folder.contains('\0') {
            return 0;
        }
        let items = match enumerate(Path::new(folder), cancel) {
            Ok(items) => items,
            Err(status) => return status,
        };
        let entries = items
            .iter()
            .map(|item| {
                let name = item.path.file_name().unwrap().as_bytes();
                Entry {
                    name: name.as_ptr(),
                    length: name.len(),
                    kind: item.kind,
                }
            })
            .collect();
        let handle = Box::new(Handle {
            items,
            entries,
            rows: None,
        });
        unsafe {
            out.write(Listing {
                entries: handle.entries.as_ptr(),
                count: handle.entries.len(),
                handle: Box::into_raw(handle),
            })
        };
        OK
    })
}

#[no_mangle]
unsafe extern "C" fn sid_scan_run(
    handle: *mut Handle,
    keys: *const usize,
    count: usize,
    cancel: Option<Cancel>,
    out: *mut ScanResult,
) -> i32 {
    crate::guarded(|| {
        let Some(cancel) = cancel else { return 0 };
        let Some(handle) = (unsafe { handle.as_mut() }) else {
            return 0;
        };
        if out.is_null()
            || handle.rows.is_some()
            || count != handle.items.len()
            || (count > 0 && keys.is_null())
        {
            return 0;
        }
        let keys = if count == 0 {
            &[]
        } else {
            unsafe { slice::from_raw_parts(keys, count) }
        };
        let rows = match scan(&handle.items, keys, cancel) {
            Ok(rows) => rows,
            Err(status) => return status,
        };
        let rows = handle.rows.insert(rows);
        unsafe {
            out.write(ScanResult {
                rows: rows.as_ptr(),
                count: rows.len(),
                rating_count: rows.iter().filter(|r| r.rating >= 0).count(),
            })
        };
        OK
    })
}

#[no_mangle]
unsafe extern "C" fn sid_scan_free(handle: *mut Handle) {
    if !handle.is_null() {
        crate::guarded(|| drop(unsafe { Box::from_raw(handle) }));
    }
}

#[test]
fn invalid_arguments_cancellation_and_single_use() {
    use std::{mem::MaybeUninit, ptr::null};
    extern "C" fn running() -> u8 {
        0
    }
    extern "C" fn cancelled() -> u8 {
        1
    }
    let mut listing = MaybeUninit::uninit();
    let mut result = MaybeUninit::uninit();
    unsafe {
        assert_eq!(
            sid_scan_list(null(), 1, Some(running), listing.as_mut_ptr()),
            0
        );
        assert_eq!(
            sid_scan_list(b"x\0y".as_ptr(), 3, Some(running), listing.as_mut_ptr()),
            0
        );
        let handle = Box::into_raw(Box::new(Handle {
            items: vec![],
            entries: vec![],
            rows: None,
        }));
        assert_eq!(
            sid_scan_run(handle, null(), 1, Some(running), result.as_mut_ptr()),
            0
        );
        assert_eq!(
            sid_scan_run(handle, null(), 0, Some(cancelled), result.as_mut_ptr()),
            CANCELLED
        );
        assert_eq!(
            sid_scan_run(handle, null(), 0, Some(running), result.as_mut_ptr()),
            OK
        );
        assert_eq!(
            sid_scan_run(handle, null(), 0, Some(running), result.as_mut_ptr()),
            0
        );
        sid_scan_free(handle);
    }
}
