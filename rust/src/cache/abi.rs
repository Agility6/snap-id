use super::{next_id, Cache, Key, CACHES};
use crate::guarded;

#[repr(C)]
#[derive(Default)]
pub struct Selection {
    pub accepted: u8,
    pub cancel_waiters: u8,
    pub image: u64,
}
#[repr(C)]
#[derive(Default)]
pub struct Request {
    pub accepted: u8,
    pub delivery: u8,
    pub image: u64,
}
#[repr(C)]
#[derive(Default)]
pub struct Job {
    pub task: u64,
    pub index: usize,
    pub full: u8,
}
#[repr(C)]
#[derive(Default)]
pub struct Metadata {
    pub width: usize,
    pub height: usize,
    pub stride: usize,
    pub pixel_width: f64,
    pub pixel_height: f64,
    pub success: u8,
}
#[repr(C)]
#[derive(Default)]
pub struct Completion {
    pub stored: u8,
    pub publish: u8,
    pub full: u8,
}
#[repr(C)]
#[derive(Default)]
pub struct Stats {
    resident: usize,
    peak: usize,
}

fn with_cache<T: Default>(handle: u64, f: impl FnOnce(&mut Cache) -> T) -> T {
    guarded(|| {
        CACHES
            .lock()
            .unwrap()
            .get_mut(&handle)
            .map(f)
            .unwrap_or_default()
    })
}

#[no_mangle]
pub extern "C" fn sid_cache_create(count: usize, budget: usize, workers: usize) -> u64 {
    guarded(|| {
        if count > isize::MAX as usize || budget > isize::MAX as usize {
            return 0;
        }
        let handle = next_id();
        CACHES
            .lock()
            .unwrap()
            .insert(handle, Cache::new(count, budget, workers));
        handle
    })
}
#[no_mangle]
pub extern "C" fn sid_cache_destroy(handle: u64) {
    guarded(|| {
        CACHES.lock().unwrap().remove(&handle);
    });
}
#[no_mangle]
pub extern "C" fn sid_cache_select(handle: u64, index: usize) -> Selection {
    with_cache(handle, |cache| cache.select(index))
}
#[no_mangle]
pub extern "C" fn sid_cache_request(handle: u64, index: usize, full: u8) -> Request {
    with_cache(handle, |cache| match full {
        0 | 1 => cache.request(Key {
            index,
            full: full == 1,
        }),
        _ => Request::default(),
    })
}
#[no_mangle]
pub extern "C" fn sid_cache_reserve(handle: u64) -> usize {
    with_cache(handle, Cache::reserve)
}
#[no_mangle]
pub extern "C" fn sid_cache_claim(handle: u64) -> Job {
    with_cache(handle, Cache::claim)
}
#[no_mangle]
pub extern "C" fn sid_cache_finish(handle: u64, task: u64, meta: Metadata) -> Completion {
    with_cache(handle, |cache| cache.finish(task, meta))
}
#[no_mangle]
pub extern "C" fn sid_cache_eviction(handle: u64) -> u64 {
    with_cache(handle, |cache| {
        cache.evictions.pop_front().unwrap_or_default()
    })
}
#[no_mangle]
pub extern "C" fn sid_cache_stats(handle: u64) -> Stats {
    with_cache(handle, |cache| Stats {
        resident: cache.resident,
        peak: cache.peak,
    })
}
#[no_mangle]
pub extern "C" fn sid_cache_cancel(handle: u64) {
    with_cache(handle, Cache::cancel)
}
