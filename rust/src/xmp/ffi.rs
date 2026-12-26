use super::*;
use crate::guarded;

#[repr(C)]
#[derive(Default)]
pub struct ResultData {
    pub(super) status: i32,
    pub(super) rating: i8,
    pub(super) flag: i8,
    pub(super) bytes: *mut u8,
    pub(super) len: usize,
}
impl ResultData {
    fn error(status: i32) -> Self {
        Self {
            status,
            ..Self::default()
        }
    }
}
unsafe fn input<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], i32> {
    if len > LIMIT {
        return Err(UNSUPPORTED);
    }
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() {
        return Err(MALFORMED);
    }
    // The caller borrows this buffer to us for the duration of the call.
    Ok(unsafe { std::slice::from_raw_parts(ptr, len) })
}
#[no_mangle]
pub unsafe extern "C" fn sid_xmp_parse(ptr: *const u8, len: usize) -> ResultData {
    guarded(|| match unsafe { input(ptr, len) }.and_then(parse) {
        Ok((rating, flag)) => ResultData {
            status: 1,
            rating: rating.map_or(-1, |r| r as i8),
            flag,
            ..Default::default()
        },
        Err(e) => ResultData::error(e),
    })
}
#[no_mangle]
pub unsafe extern "C" fn sid_xmp_patch(
    ptr: *const u8,
    len: usize,
    rating: u8,
    flag: i8,
) -> ResultData {
    guarded(
        || match unsafe { input(ptr, len) }.and_then(|data| patch(data, rating, flag)) {
            Ok(output) => ResultData {
                status: 1,
                len: output.len(),
                bytes: Box::into_raw(output.into_boxed_slice()).cast(),
                ..Default::default()
            },
            Err(e) => ResultData::error(e),
        },
    )
}
#[no_mangle]
pub unsafe extern "C" fn sid_xmp_free(bytes: *mut u8, len: usize) {
    if !bytes.is_null() && (1..=LIMIT).contains(&len) {
        // The caller returns exactly the pair produced by sid_xmp_patch once.
        unsafe {
            drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(
                bytes, len,
            )))
        };
    }
}
