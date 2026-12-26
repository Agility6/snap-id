//! One handle per immutable (folder, browse size) generation. Dispatch claims
//! jobs concurrently with actor calls. No decoding or callbacks under the lock.
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{LazyLock, Mutex};

mod abi;
use abi::{Completion, Job, Metadata, Request, Selection};

static CACHES: LazyLock<Mutex<HashMap<u64, Cache>>> = LazyLock::new(Default::default);

// Task numbers also identify the returned images. Never recycle an identifier.
fn next_id() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
        .expect("cache identifier exhausted")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
struct Key {
    index: usize,
    full: bool,
}

struct Entry {
    image: u64,
    native: bool,
    bytes: usize,
    stamp: u64,
}

#[derive(Clone, Copy, PartialEq)]
enum Delivery {
    Pending,
    Failed,
    Native,
    Scaled,
}

struct Cache {
    count: usize,
    budget: usize,
    workers: usize,
    stopped: bool,
    forward: bool,
    window: Vec<usize>,
    pending: VecDeque<Key>,
    reserved: usize,
    running: HashMap<u64, Key>,
    delivery: Delivery,
    entries: HashMap<Key, Entry>,
    lru: BTreeMap<u64, Key>,
    evictions: VecDeque<u64>,
    resident: usize,
    peak: usize,
}

impl Cache {
    fn new(count: usize, budget: usize, workers: usize) -> Self {
        Self {
            count,
            budget,
            workers: workers.clamp(1, 4),
            stopped: false,
            forward: true,
            window: Vec::new(),
            pending: VecDeque::new(),
            reserved: 0,
            running: HashMap::new(),
            delivery: Delivery::Pending,
            entries: HashMap::new(),
            lru: BTreeMap::new(),
            evictions: VecDeque::new(),
            resident: 0,
            peak: 0,
        }
    }

    fn current(&self) -> Option<usize> {
        self.window.first().copied()
    }

    fn select(&mut self, index: usize) -> Selection {
        if self.stopped || index >= self.count {
            return Selection::default();
        }
        let previous = self.current();
        if let Some(old) = previous.filter(|&old| old != index) {
            self.forward = index > old;
            self.remove(Key {
                index: old,
                full: true,
            });
        }
        let hit = self.hit(Key { index, full: false });
        self.delivery = match hit {
            None => Delivery::Pending,
            Some((_, true)) => Delivery::Native,
            Some((_, false)) => Delivery::Scaled,
        };
        self.window.clear();
        let step = if self.forward { 1 } else { -1 };
        self.window.extend(
            [0, 1, 2, 3, 4, 5, -1]
                .into_iter()
                .filter_map(|delta| index.checked_add_signed(delta * step))
                .filter(|&i| i < self.count),
        );
        self.pending.retain(|key| key.full && key.index == index);
        for &i in &self.window {
            let key = Key {
                index: i,
                full: false,
            };
            if !self.entries.contains_key(&key) && !self.running.values().any(|&k| k == key) {
                self.pending.push_back(key);
            }
        }
        Selection {
            accepted: 1,
            cancel_waiters: u8::from(previous != Some(index)),
            image: hit.map_or(0, |h| h.0),
        }
    }

    fn request(&mut self, key: Key) -> Request {
        if self.current() != Some(key.index) {
            return Request::default();
        }
        // A completed browse result is also retained for the current selection
        // outside the LRU, including errors and images larger than the budget.
        if matches!(self.delivery, Delivery::Failed | Delivery::Native)
            || (!key.full && self.delivery == Delivery::Scaled)
        {
            return Request {
                accepted: 1,
                delivery: 1,
                image: 0,
            };
        }
        if key.full {
            if let Some((image, _)) = self.hit(key) {
                return Request {
                    accepted: 1,
                    delivery: 0,
                    image,
                };
            }
            if !self.pending.contains(&key) && !self.running.values().any(|&k| k == key) {
                self.pending.push_front(key);
            }
        }
        Request {
            accepted: 1,
            delivery: 0,
            image: 0,
        }
    }

    // Reserve anonymous Dispatch blocks. Selection changes can reprioritize or
    // discard any unclaimed key without racing a block already on the queue.
    fn reserve(&mut self) -> usize {
        let wanted = self.pending.len().min(self.workers - self.running.len());
        let additional = wanted.saturating_sub(self.reserved);
        self.reserved += additional;
        additional
    }

    fn claim(&mut self) -> Job {
        if self.reserved == 0 {
            return Job::default();
        }
        self.reserved -= 1;
        let Some(key) = self.pending.pop_front() else {
            return Job::default();
        };
        let task = next_id();
        self.running.insert(task, key);
        Job {
            task,
            index: key.index,
            full: key.full.into(),
        }
    }

    fn finish(&mut self, task: u64, meta: Metadata) -> Completion {
        let Some(key) = self.running.remove(&task) else {
            return Completion::default();
        };
        let current = self.current() == Some(key.index);
        if !current && (key.full || !self.window.contains(&key.index)) {
            return Completion::default();
        }
        let native = meta.width as f64 == meta.pixel_width.trunc()
            && meta.height as f64 == meta.pixel_height.trunc();
        let success = meta.success == 1 && meta.width > 0 && meta.height > 0 && meta.stride > 0;
        let mut stored = false;
        if success {
            if let Some(bytes) = meta
                .stride
                .checked_mul(meta.height)
                .filter(|&n| n <= self.budget)
            {
                self.store(key, task, native, bytes);
                stored = true;
            }
        }
        if current && !key.full {
            self.delivery = if !success {
                Delivery::Failed
            } else if native {
                Delivery::Native
            } else {
                Delivery::Scaled
            };
        }
        Completion {
            stored: stored.into(),
            publish: current.into(),
            full: key.full.into(),
        }
    }

    fn hit(&mut self, key: Key) -> Option<(u64, bool)> {
        let entry = self.entries.get_mut(&key)?;
        self.lru.remove(&entry.stamp);
        entry.stamp = next_id();
        self.lru.insert(entry.stamp, key);
        Some((entry.image, entry.native))
    }

    fn remove(&mut self, key: Key) {
        if let Some(entry) = self.entries.remove(&key) {
            self.resident -= entry.bytes;
            self.lru.remove(&entry.stamp);
            self.evictions.push_back(entry.image);
        }
    }

    fn store(&mut self, key: Key, image: u64, native: bool, bytes: usize) {
        self.remove(key);
        while self.resident > self.budget - bytes {
            let (_, &oldest) = self.lru.first_key_value().expect("resident entry");
            self.remove(oldest);
        }
        let stamp = next_id();
        self.lru.insert(stamp, key);
        self.entries.insert(
            key,
            Entry {
                image,
                native,
                bytes,
                stamp,
            },
        );
        self.resident += bytes;
        self.peak = self.peak.max(self.resident);
    }

    fn cancel(&mut self) {
        self.stopped = true;
        self.pending.clear();
        self.window.clear();
        self.delivery = Delivery::Pending;
        self.entries.clear();
        self.lru.clear();
        self.evictions.clear();
        self.resident = 0;
    }
}

#[cfg(test)]
mod tests;
