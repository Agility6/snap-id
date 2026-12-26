use super::Cull;
use std::{
    collections::{HashMap, VecDeque},
    sync::{LazyLock, Mutex},
    time::{Duration, Instant},
};

#[derive(Default, Copy, Clone)]
#[repr(C)]
pub struct Step {
    kind: u32,
    before: Cull,
    after: Cull,
    id: u64,
    wait_ns: u64,
}
const DRAINED: u32 = 1;
const WAIT: u32 = 2;
const WRITE: u32 = 3;
const SKIP: u32 = 4;
const FAILED: u32 = 5;

const RELEASE: i32 = 1;
const SUPERSEDED: i32 = 2;
const RETAIN_FOR_RETRY: i32 = 3;

#[derive(Default)]
struct Queue {
    start: Option<Instant>,
    order: VecDeque<u64>,
    pending: HashMap<u64, Step>,
    writing: Option<Step>,
    failed: HashMap<u64, Step>,
}
impl Queue {
    fn enqueue(&mut self, id: u64, before: Cull, after: Cull, now: Instant) -> bool {
        if id == 0 || !before.valid() || !after.valid() {
            return false;
        }
        self.start.get_or_insert(now + Duration::from_millis(60));
        if let Some(step) = self.pending.get_mut(&id) {
            step.after = after;
            return true;
        }
        let before = if let Some(step) = self.failed.remove(&id) {
            step.before
        } else if let Some(step) = self.writing.filter(|w| w.id == id) {
            step.after
        } else {
            before
        };
        self.order.push_back(id);
        self.pending.insert(
            id,
            Step {
                kind: WRITE,
                id,
                before,
                after,
                wait_ns: 0,
            },
        );
        true
    }
    fn next(&mut self, now: Instant) -> Step {
        if self.writing.is_some() {
            return Step::default();
        }
        if let Some(delay) = self
            .start
            .and_then(|at| at.checked_duration_since(now))
            .filter(|d| !d.is_zero())
        {
            return Step {
                kind: WAIT,
                wait_ns: delay.as_nanos() as u64,
                ..Step::default()
            };
        }
        let Some(id) = self.order.pop_front() else {
            self.start = None;
            return Step {
                kind: if self.failed.is_empty() {
                    DRAINED
                } else {
                    FAILED
                },
                ..Step::default()
            };
        };
        let Some(mut step) = self.pending.remove(&id) else {
            return Step::default();
        };
        if step.before == step.after {
            step.kind = SKIP;
        } else {
            self.writing = Some(step);
        }
        step
    }
    fn finish(&mut self, id: u64, ok: bool) -> i32 {
        let Some(step) = self.writing.filter(|w| w.id == id) else {
            return 0;
        };
        self.writing = None;
        if let Some(next) = self.pending.get_mut(&id) {
            next.before = if ok { step.after } else { step.before };
            SUPERSEDED
        } else if ok {
            RELEASE
        } else {
            self.failed.insert(id, step);
            RETAIN_FOR_RETRY
        }
    }
    fn retry(&mut self, now: Instant) -> bool {
        let failed = std::mem::take(&mut self.failed);
        for (_, step) in failed {
            self.enqueue(step.id, step.before, step.after, now);
        }
        self.start.is_some()
    }
}

// Integer handles keep stale or duplicated releases away from Rust allocations.
#[derive(Default)]
struct Registry {
    last: u64,
    queues: HashMap<u64, Queue>,
}
static REGISTRY: LazyLock<Mutex<Registry>> = LazyLock::new(Default::default);
fn with<T: Default>(handle: u64, f: impl FnOnce(&mut Queue) -> T) -> T {
    crate::guarded(|| {
        REGISTRY
            .lock()
            .ok()
            .and_then(|mut r| r.queues.get_mut(&handle).map(f))
            .unwrap_or_default()
    })
}
#[no_mangle]
pub extern "C" fn sid_save_new() -> u64 {
    crate::guarded(|| {
        let Ok(mut r) = REGISTRY.lock() else { return 0 };
        let Some(id) = r.last.checked_add(1) else {
            return 0;
        };
        r.last = id;
        r.queues.insert(id, Queue::default());
        id
    })
}
#[no_mangle]
pub extern "C" fn sid_save_drop(h: u64) {
    crate::guarded(|| {
        if let Ok(mut r) = REGISTRY.lock() {
            r.queues.remove(&h);
        }
    });
}
#[no_mangle]
pub extern "C" fn sid_save_enqueue(h: u64, id: u64, before: Cull, after: Cull) -> bool {
    with(h, |q| q.enqueue(id, before, after, Instant::now()))
}
#[no_mangle]
pub extern "C" fn sid_save_next(h: u64) -> Step {
    with(h, |q| q.next(Instant::now()))
}
#[no_mangle]
pub extern "C" fn sid_save_finish(h: u64, id: u64, ok: bool) -> i32 {
    with(h, |q| q.finish(id, ok))
}
#[no_mangle]
pub extern "C" fn sid_save_retry(h: u64) -> bool {
    with(h, |q| q.retry(Instant::now()))
}
#[no_mangle]
pub extern "C" fn sid_save_discard(h: u64) {
    with(h, |q| q.failed.clear());
}

#[cfg(test)]
mod tests {
    use super::*;
    fn c(rating: u8) -> Cull {
        Cull { rating, flag: 0 }
    }
    #[test]
    fn coalesce_serialize_and_undo() {
        let mut q = Queue::default();
        let now = Instant::now();
        let ready = now + Duration::from_millis(60);
        q.enqueue(1, c(0), c(1), now);
        q.enqueue(1, c(1), c(4), now);
        assert_eq!(q.next(now).wait_ns, 60_000_000);
        let w = q.next(ready);
        assert_eq!((w.before, w.after), (c(0), c(4)));
        q.enqueue(1, c(4), c(0), ready);
        q.enqueue(2, c(0), c(3), ready);
        assert_eq!(q.next(ready).kind, 0);
        assert_eq!(q.finish(2, true), 0);
        assert_eq!(q.finish(1, false), 2);
        assert_eq!(q.next(ready).kind, SKIP);
        assert_eq!(q.next(ready).id, 2);
        assert_eq!(q.finish(2, true), 1);
        assert_eq!(q.next(ready).kind, DRAINED);
    }
    #[test]
    fn retry_uses_last_confirmed_value() {
        let mut q = Queue::default();
        let now = Instant::now();
        let ready = now + Duration::from_millis(60);
        q.enqueue(1, c(1), c(2), now);
        q.next(ready);
        q.enqueue(1, c(2), c(3), ready);
        q.finish(1, true);
        q.next(ready);
        q.enqueue(1, c(3), c(4), ready);
        q.finish(1, false);
        let w = q.next(ready);
        assert_eq!((w.before, w.after), (c(2), c(4)));
        assert_eq!(q.finish(1, false), 3);
        assert_eq!(q.next(ready).kind, FAILED);
        assert!(q.retry(ready));
        let w = q.next(ready + Duration::from_millis(60));
        assert_eq!((w.before, w.after), (c(2), c(4)));
    }
}
