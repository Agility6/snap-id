use super::abi::*;
use super::{Cache, Key};

fn preview() -> Metadata {
    Metadata {
        width: 5,
        height: 2,
        stride: 64,
        pixel_width: 10.,
        pixel_height: 4.,
        success: 1,
    }
}

#[test]
fn reverse_and_jump_replace_even_reserved_prefetch() {
    let mut c = Cache::new(40, 512, 20);
    c.select(0);
    assert_eq!(c.reserve(), 4);
    let first = c.claim();
    assert_eq!(first.index, 0);
    c.select(31);
    c.select(10);
    assert_eq!(c.window, [10, 9, 8, 7, 6, 5, 11]);
    assert_eq!(c.reserve(), 0);
    assert_eq!(
        [c.claim().index, c.claim().index, c.claim().index],
        [10, 9, 8]
    );
    assert_eq!(c.claim().task, 0);
    assert_eq!(c.finish(first.task, preview()).stored, 0);
    assert_eq!(c.reserve(), 1);
    assert_eq!(c.claim().index, 7);
}

#[test]
fn focus_preempts_reserved_prefetch_and_is_deduplicated() {
    let mut c = Cache::new(4, 256, 2);
    c.select(1);
    assert_eq!(c.reserve(), 2);
    let browse = c.claim();
    c.finish(browse.task, preview());
    let full = Key {
        index: 1,
        full: true,
    };
    c.request(full);
    c.request(full);
    let job = c.claim();
    assert_eq!((job.index, job.full), (1, 1));
    c.request(full);
    assert!(c.pending.iter().all(|k| !k.full));
    c.finish(job.task, preview());
    assert_eq!(c.request(full).image, job.task);
    c.select(2);
    assert_eq!(c.evictions.pop_front(), Some(job.task));
    assert_eq!(c.resident, 128);
}

#[test]
fn overflowing_row_cost_is_delivered_but_never_resident() {
    let mut c = Cache::new(1, usize::MAX, 1);
    c.select(0);
    c.reserve();
    let job = c.claim();
    let done = c.finish(
        job.task,
        Metadata {
            stride: usize::MAX,
            ..preview()
        },
    );
    assert_eq!(
        (done.publish, done.stored, c.peak, c.resident),
        (1, 0, 0, 0)
    );
    assert_eq!(
        c.request(Key {
            index: 0,
            full: false
        })
        .delivery,
        1
    );
}

#[test]
fn late_and_duplicate_completions_cannot_finish_another_task() {
    let a = sid_cache_create(1, 256, 1);
    let b = sid_cache_create(1, 256, 1);
    for h in [a, b] {
        assert_eq!(sid_cache_select(h, 0).accepted, 1);
        assert_eq!(sid_cache_request(h, 0, 2).accepted, 0);
        assert_eq!(sid_cache_reserve(h), 1);
    }
    let old = sid_cache_claim(a).task;
    let new = sid_cache_claim(b).task;
    assert_ne!(old, new);
    sid_cache_cancel(a);
    assert_eq!(sid_cache_finish(a, old, preview()).publish, 0);
    assert_eq!(sid_cache_finish(b, old, preview()).publish, 0);
    assert_eq!(sid_cache_finish(b, new, preview()).publish, 1);
    assert_eq!(sid_cache_finish(b, new, preview()).publish, 0);
    assert_eq!(sid_cache_select(b, 0).image, new);
    for h in [a, b] {
        sid_cache_destroy(h);
        sid_cache_destroy(h);
        assert_eq!(sid_cache_select(h, 0).accepted, 0);
    }
}

#[test]
fn cancellation_prevents_unclaimed_decodes() {
    let mut c = Cache::new(4, 512, 4);
    c.select(0);
    assert_eq!(c.reserve(), 4);
    c.cancel();
    for _ in 0..4 {
        assert_eq!(c.claim().task, 0);
    }
    assert_eq!(c.select(0).accepted, 0);
    assert_eq!(c.reserve(), 0);
}
