mod queue;
#[cfg(test)]
mod tests;

use std::{
    ffi::{c_char, c_void, CString, OsStr},
    fs::{self, File, Metadata, OpenOptions, Permissions},
    io::{ErrorKind, Read, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    },
    path::{Path, PathBuf},
};

const UNSAFE: i32 = -1;
const CHANGED: i32 = -2;
const PACKET: i32 = -3;
const READ: i32 = -4;
const WRITE: i32 = -5;
const LIMIT: usize = 8 * 1024 * 1024;
const BLANK: &[u8] = br#"<x:xmpmeta xmlns:x="adobe:ns:meta/">
  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about=""/>
  </rdf:RDF>
</x:xmpmeta>
"#;

// Darwin <sys/fcntl.h>, <sys/stdio.h> and <unistd.h>.
const O_NOFOLLOW: i32 = 0x100;
const O_NONBLOCK: i32 = 4;
const RENAME_EXCL: u32 = 4;
const W_OK: i32 = 2;
extern "C" {
    fn renamex_np(from: *const c_char, to: *const c_char, flags: u32) -> i32;
    fn access(path: *const c_char, mode: i32) -> i32;
    fn arc4random_buf(buf: *mut c_void, len: usize);
}

// Match the canonical equivalence used by Swift String for NEF/XMP pairing.
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFStringCreateWithCString(
        allocator: *const c_void,
        value: *const c_char,
        encoding: u32,
    ) -> *const c_void;
    fn CFStringCompare(a: *const c_void, b: *const c_void, options: usize) -> isize;
    fn CFRelease(value: *const c_void);
}
fn same_stem(a: &Path, b: &Path) -> bool {
    let (Some(a), Some(b)) = (a.file_stem(), b.file_stem()) else {
        return false;
    };
    if a == b {
        return true;
    }
    let (Ok(a), Ok(b)) = (CString::new(a.as_bytes()), CString::new(b.as_bytes())) else {
        return false;
    };
    unsafe {
        let string =
            |s: &CString| CFStringCreateWithCString(std::ptr::null(), s.as_ptr(), 0x08000100);
        let (a, b) = (string(&a), string(&b));
        let equal = !a.is_null() && !b.is_null() && CFStringCompare(a, b, 16) == 0;
        if !a.is_null() {
            CFRelease(a);
        }
        if !b.is_null() {
            CFRelease(b);
        }
        equal
    }
}
fn extension(path: &Path, ext: &str) -> bool {
    path.extension()
        .is_some_and(|s| s.eq_ignore_ascii_case(OsStr::new(ext)))
}
fn snapshot(path: &Path) -> Result<Option<(Vec<u8>, Metadata)>, i32> {
    let file = match OpenOptions::new()
        .read(true)
        .custom_flags(O_NOFOLLOW | O_NONBLOCK)
        .open(path)
    {
        Ok(f) => f,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
        Err(e) if e.raw_os_error() == Some(62) => return Err(UNSAFE), // Darwin ELOOP
        Err(_) => return Err(READ),
    };
    let info = file.metadata().map_err(|_| READ)?;
    if !info.is_file() || info.len() > LIMIT as u64 {
        return Err(UNSAFE);
    }
    let mut bytes = Vec::with_capacity(info.len() as usize);
    file.take(info.len() + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| READ)?;
    if bytes.len() as u64 != info.len() {
        return Err(CHANGED);
    }
    Ok(Some((bytes, info)))
}
pub(crate) fn read(path: &std::path::Path) -> Result<Option<Vec<u8>>, i32> {
    Ok(snapshot(path)?.map(|(bytes, _)| bytes))
}
fn writable(path: &CString, info: &Metadata) -> Result<u32, i32> {
    if !info.is_file()
        || info.nlink() != 1
        || info.mode() & 0o222 == 0
        || unsafe { access(path.as_ptr(), W_OK) } != 0
    {
        return Err(UNSAFE);
    }
    Ok(info.mode() & 0o777)
}
fn identity(info: &Metadata) -> (u64, u64) {
    (info.dev(), info.ino())
}
struct Temp(PathBuf, File);
impl Drop for Temp {
    fn drop(&mut self) {
        if let (Ok(named), Ok(open)) = (self.0.symlink_metadata(), self.1.metadata()) {
            if identity(&named) == identity(&open) {
                let _ = fs::remove_file(&self.0);
            }
        }
    }
}
#[derive(Clone, Copy, PartialEq)]
enum Stage {
    Write,
    Sync,
    Verify,
    Rename,
}
fn replace(
    path: &Path,
    original: Option<&[u8]>,
    output: &[u8],
    mut check: impl FnMut(Stage) -> Result<(), i32>,
) -> Result<(), i32> {
    if !extension(path, "xmp") || output.len() > LIMIT {
        return Err(UNSAFE);
    }
    let dst = CString::new(path.as_os_str().as_bytes()).map_err(|_| UNSAFE)?;
    let prior = if original.is_some() {
        let info = path.symlink_metadata().map_err(|_| CHANGED)?;
        Some((identity(&info), writable(&dst, &info)?))
    } else {
        None
    };
    let mut nonce = 0u128;
    unsafe {
        arc4random_buf((&mut nonce as *mut u128).cast(), 16);
    }
    let name = path.with_file_name(format!(".snapid-{nonce:032x}.tmp"));
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&name)
        .map_err(|_| WRITE)?;
    let mut temp = Temp(name, file);
    check(Stage::Write)?;
    temp.1.write_all(output).map_err(|_| WRITE)?;
    if let Some((_, mode)) = prior {
        temp.1
            .set_permissions(Permissions::from_mode(mode))
            .map_err(|_| WRITE)?;
    }
    check(Stage::Sync)?;
    temp.1.sync_all().map_err(|_| WRITE)?;
    check(Stage::Verify)?;
    let latest = snapshot(path)?;
    if latest.as_ref().map(|(data, _)| data.as_slice()) != original {
        return Err(CHANGED);
    }
    if let Some((_, info)) = latest {
        if Some((identity(&info), writable(&dst, &info)?)) != prior {
            return Err(CHANGED);
        }
    }
    let named = temp.0.symlink_metadata().map_err(|_| WRITE)?;
    if named.nlink() != 1 || identity(&named) != identity(&temp.1.metadata().map_err(|_| WRITE)?) {
        return Err(UNSAFE);
    }
    let src = CString::new(temp.0.as_os_str().as_bytes()).map_err(|_| UNSAFE)?;
    let flags = if original.is_none() { RENAME_EXCL } else { 0 };
    // Updates have a narrow cross-process race between the last check and rename.
    check(Stage::Rename)?;
    if unsafe { renamex_np(src.as_ptr(), dst.as_ptr(), flags) } != 0 {
        return Err(
            if std::io::Error::last_os_error().kind() == ErrorKind::AlreadyExists {
                CHANGED
            } else {
                WRITE
            },
        );
    }
    Ok(())
}

#[repr(C)]
#[derive(Default, Clone, Copy, PartialEq, Debug)]
pub struct Cull {
    rating: u8,
    flag: i8,
}
impl Cull {
    fn valid(self) -> bool {
        self.rating <= 5 && (-1..=1).contains(&self.flag)
    }
}
fn save(raw: &Path, path: &Path, state: u8, before: Cull, after: Cull) -> Result<i32, i32> {
    if state > 1
        || !before.valid()
        || !after.valid()
        || !extension(raw, "nef")
        || !extension(path, "xmp")
        || raw.parent() != path.parent()
        || !same_stem(raw, path)
        || !raw.symlink_metadata().is_ok_and(|i| i.is_file())
    {
        return Err(UNSAFE);
    }
    let original = read(path)?;
    if original.is_none() && (state == 1 || before != Cull::default()) {
        return Err(CHANGED);
    }
    let input = original.as_deref().unwrap_or(BLANK);
    let (rating, flag) = crate::xmp::parse(input).map_err(|_| PACKET)?;
    let current = Cull {
        rating: rating.unwrap_or(0),
        flag,
    };
    if current == after {
        return Ok(1);
    }
    if current != before {
        return Err(CHANGED);
    }
    let output = crate::xmp::patch(input, after.rating, after.flag).map_err(|_| PACKET)?;
    replace(path, original.as_deref(), &output, |_| Ok(()))?;
    Ok(2)
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Bytes {
    ptr: *const u8,
    len: usize,
}
impl Bytes {
    unsafe fn slice(&self) -> Result<&[u8], i32> {
        if self.len == 0 {
            return Ok(&[]);
        }
        if self.ptr.is_null() || self.len > LIMIT {
            return Err(UNSAFE);
        }
        Ok(std::slice::from_raw_parts(self.ptr, self.len))
    }
    unsafe fn path(&self) -> Result<&Path, i32> {
        if self.len > 1024 {
            return Err(UNSAFE);
        }
        let data = self.slice()?;
        let path = Path::new(OsStr::from_bytes(data));
        if !path.is_absolute()
            || data.contains(&0)
            || data.ends_with(b"/")
            || path
                .components()
                .any(|c| c == std::path::Component::ParentDir)
        {
            return Err(UNSAFE);
        }
        Ok(path)
    }
}
#[no_mangle]
pub unsafe extern "C" fn sid_save_write(
    raw: Bytes,
    path: Bytes,
    state: u8,
    before: Cull,
    after: Cull,
) -> i32 {
    crate::guarded(|| {
        (|| save(raw.path()?, path.path()?, state, before, after))().unwrap_or_else(|e| e)
    })
}
#[no_mangle]
pub unsafe extern "C" fn sid_save_replace(
    path: Bytes,
    present: u8,
    original: Bytes,
    output: Bytes,
) -> i32 {
    crate::guarded(|| {
        (|| {
            let old = match present {
                0 if original.len == 0 => None,
                1 => Some(original.slice()?),
                _ => return Err(UNSAFE),
            };
            replace(path.path()?, old, output.slice()?, |_| Ok(()))?;
            Ok(1)
        })()
        .unwrap_or_else(|e| e)
    })
}
#[no_mangle]
pub unsafe extern "C" fn sid_save_read(path: Bytes, out: *mut Bytes) -> i32 {
    crate::guarded(|| {
        (|| {
            if out.is_null() || !out.is_aligned() {
                return Err(UNSAFE);
            }
            let Some(data) = read(path.path()?)? else {
                return Ok(1);
            };
            let len = data.len();
            out.write(Bytes {
                ptr: Box::into_raw(data.into_boxed_slice()).cast(),
                len,
            });
            Ok(2)
        })()
        .unwrap_or_else(|e| e)
    })
}
#[no_mangle]
pub unsafe extern "C" fn sid_save_free(bytes: Bytes) {
    crate::guarded(|| {
        if !bytes.ptr.is_null() && bytes.len <= LIMIT {
            drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(
                bytes.ptr.cast_mut(),
                bytes.len,
            )));
        }
    });
}
