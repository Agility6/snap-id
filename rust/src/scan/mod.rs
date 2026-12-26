use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{self, Read};
use std::os::unix::{ffi::OsStrExt, fs::OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::{
    atomic::{AtomicBool, AtomicUsize, Ordering::Relaxed},
    mpsc,
};
use std::time::Duration;

const OK: i32 = 1;
const CANCELLED: i32 = 2;
const UNREADABLE: i32 = 3;
type Cancel = extern "C" fn() -> u8;

#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Raw = 1,
    Xmp,
    Folder,
    StatError,
}

struct Item {
    path: PathBuf,
    kind: Kind,
    regular: bool,
}

fn enumerate(folder: &Path, cancel: Cancel) -> Result<Vec<Item>, i32> {
    if !fs::symlink_metadata(folder).is_ok_and(|m| m.is_dir()) {
        return Err(UNREADABLE);
    }
    let mut items = Vec::new();
    for (index, entry) in fs::read_dir(folder).map_err(|_| UNREADABLE)?.enumerate() {
        if index % 32 == 0 && cancel() != 0 {
            return Err(CANCELLED);
        }
        let entry = entry.map_err(|_| UNREADABLE)?;
        if entry.file_name().as_bytes().first() == Some(&b'.') {
            continue;
        }
        let path = entry.path();
        let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
        let xmp = ext.eq_ignore_ascii_case("xmp");
        let nef = ext.eq_ignore_ascii_case("nef");
        let ty = entry.file_type(); // Does not follow links.
        let regular = ty.as_ref().is_ok_and(|t| t.is_file());
        let kind = match ty {
            _ if xmp => Kind::Xmp, // Non-regular matches must block edits.
            Ok(t) if t.is_dir() => Kind::Folder,
            Ok(_) if regular && nef => Kind::Raw,
            Err(_) => Kind::StatError,
            _ => continue,
        };
        items.push(Item {
            path,
            kind,
            regular,
        });
    }
    items.sort_unstable_by(|a, b| a.path.as_os_str().cmp(b.path.as_os_str()));
    Ok(items)
}

#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum State {
    Missing = 1,
    Existing,
    Ambiguous,
    Unsafe,
    ReadError,
    InvalidXmp,
    RawError,
    Directory,
    EntryError,
}

#[repr(C)]
struct Row {
    index: usize,
    sidecar: usize,
    seconds: i64,
    orientation: u32,
    state: State,
    detail: i32,
    rating: i8,
    flag: i8,
}

impl Row {
    fn new(index: usize, state: State) -> Self {
        Self {
            index,
            sidecar: index,
            seconds: i64::MIN,
            orientation: 1,
            state,
            detail: 0,
            rating: -1,
            flag: 0,
        }
    }
}

#[derive(Default)]
struct Group {
    raws: usize,
    matches: usize,
    sidecar: usize,
}

fn header(path: &Path, buffer: &mut Vec<u8>) -> io::Result<()> {
    // Darwin open(2). A link or FIFO substituted since enumeration must
    // neither redirect this read nor leave a worker blocked on open.
    const O_NOFOLLOW: i32 = 0x100;
    const O_NONBLOCK: i32 = 4;
    let file = File::options()
        .read(true)
        .custom_flags(O_NOFOLLOW | O_NONBLOCK)
        .open(path)?;
    if !file.metadata()?.is_file() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    buffer.clear();
    file.take(64 * 1024).read_to_end(buffer)?;
    Ok(())
}

fn read_raw(items: &[Item], index: usize, group: &Group, buffer: &mut Vec<u8>) -> Row {
    let mut row = Row::new(index, State::Missing);
    if header(&items[index].path, buffer).is_err() {
        row.state = State::RawError;
        return row;
    }
    let (seconds, orientation) = crate::nef::metadata(buffer);
    row.seconds = seconds.unwrap_or(i64::MIN);
    row.orientation = orientation;
    if group.matches == 1 {
        row.sidecar = group.sidecar;
    }
    if group.raws > 1 || group.matches > 1 {
        row.state = State::Ambiguous;
    } else if group.matches == 1 {
        let xmp = &items[group.sidecar];
        if !xmp.regular {
            row.state = State::Unsafe;
            return row;
        }
        row.state = match crate::save::read(&xmp.path) {
            Ok(Some(bytes)) => match crate::xmp::parse(&bytes) {
                Ok((rating, flag)) => {
                    row.rating = rating.map_or(-1, |r| r as i8);
                    row.flag = flag;
                    State::Existing
                }
                Err(code) => {
                    row.detail = code;
                    State::InvalidXmp
                }
            },
            Ok(None) => State::ReadError,
            Err(code) => {
                row.detail = code;
                State::ReadError
            }
        };
    }
    row
}

fn scan(items: &[Item], keys: &[usize], cancel: Cancel) -> Result<Vec<Row>, i32> {
    let mut groups = HashMap::<usize, Group>::new();
    let mut jobs = Vec::new();
    let mut rows = Vec::new();
    for (i, (&key, item)) in keys.iter().zip(items).enumerate() {
        if i % 128 == 0 && cancel() != 0 {
            return Err(CANCELLED);
        }
        if key == 0 {
            continue;
        }
        match item.kind {
            Kind::Folder => rows.push(Row::new(i, State::Directory)),
            Kind::StatError => rows.push(Row::new(i, State::EntryError)),
            Kind::Raw => {
                groups.entry(key).or_default().raws += 1;
                jobs.push(i);
            }
            Kind::Xmp => {
                let group = groups.entry(key).or_default();
                group.matches += 1;
                group.sidecar = i;
            }
        }
    }
    // Only the Swift task thread can observe Task.isCancelled. Poll it even
    // during slow reads, then join all in-flight workers before returning.
    let stop = AtomicBool::new(false);
    let next = AtomicUsize::new(0);
    std::thread::scope(|scope| {
        let (tx, rx) = mpsc::channel();
        for _ in 0..jobs.len().min(4) {
            let tx = tx.clone();
            let (jobs, next, groups, stop) = (&jobs, &next, &groups, &stop);
            scope.spawn(move || {
                let mut buffer = Vec::with_capacity(64 * 1024);
                while !stop.load(Relaxed) {
                    let Some(&i) = jobs.get(next.fetch_add(1, Relaxed)) else {
                        break;
                    };
                    if tx
                        .send(read_raw(items, i, &groups[&keys[i]], &mut buffer))
                        .is_err()
                    {
                        break;
                    }
                }
            });
        }
        drop(tx);
        loop {
            if cancel() != 0 {
                stop.store(true, Relaxed);
                return Err(CANCELLED);
            }
            match rx.recv_timeout(Duration::from_millis(10)) {
                Ok(row) => {
                    rows.push(row);
                    rows.extend(rx.try_iter());
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
            }
        }
        rows.sort_unstable_by_key(|row| row.index);
        Ok(rows)
    })
}

mod ffi;
#[cfg(test)]
mod tests;
