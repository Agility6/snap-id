use super::{candidates, metadata, Candidate, HEADER_LIMIT};
use crate::guarded;
use std::{ptr, slice};

#[repr(C)]
pub struct Metadata {
    seconds: i64,
    has_date: u32,
    orientation: u32,
}

impl Default for Metadata {
    fn default() -> Self {
        Self {
            seconds: 0,
            has_date: 0,
            orientation: 1,
        }
    }
}

#[repr(C)]
#[derive(Default)]
pub struct Candidates {
    data: *const Candidate,
    count: usize,
}

// The caller lends readable bytes until the call returns. Never retain them.
unsafe fn with_header<T: Default>(data: *const u8, len: usize, f: impl FnOnce(&[u8]) -> T) -> T {
    if data.is_null() || len > HEADER_LIMIT {
        return T::default();
    }
    guarded(|| f(unsafe { slice::from_raw_parts(data, len) }))
}

#[no_mangle]
pub unsafe extern "C" fn sid_nef_metadata(data: *const u8, len: usize) -> Metadata {
    unsafe {
        with_header(data, len, |header| {
            let (date, orientation) = metadata(header);
            Metadata {
                seconds: date.unwrap_or_default(),
                has_date: date.is_some().into(),
                orientation,
            }
        })
    }
}

#[no_mangle]
pub unsafe extern "C" fn sid_nef_candidates(
    data: *const u8,
    len: usize,
    file_size: u64,
) -> Candidates {
    unsafe {
        with_header(data, len, |header| {
            let ranges = candidates(header, file_size).into_boxed_slice();
            let count = ranges.len();
            if count == 0 {
                return Candidates::default();
            }
            Candidates {
                data: Box::into_raw(ranges).cast::<Candidate>(),
                count,
            }
        })
    }
}

#[no_mangle]
pub unsafe extern "C" fn sid_nef_candidates_free(ranges: Candidates) {
    guarded(|| {
        if !ranges.data.is_null() {
            // The caller returns an unchanged allocation exactly once.
            let raw = ptr::slice_from_raw_parts_mut(ranges.data.cast_mut(), ranges.count);
            unsafe { drop(Box::from_raw(raw)) };
        }
    });
}
