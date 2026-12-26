use super::*;
use std::os::unix::fs::symlink;

struct Album(PathBuf);
impl Album {
    fn create() -> Self {
        let mut random = 0u128;
        unsafe { arc4random_buf((&mut random as *mut u128).cast(), 16) };
        let dir = std::env::temp_dir().join(format!("snapid-save-{random:x}"));
        fs::create_dir(&dir).unwrap();
        fs::write(dir.join("a.NEF"), b"original RAW").unwrap();
        Self(dir)
    }
    fn path(&self) -> PathBuf {
        self.0.join("a.xmp")
    }
    fn check(&self, expected: &[u8]) {
        assert_eq!(fs::read(self.0.join("a.NEF")).unwrap(), b"original RAW");
        assert_eq!(fs::read(self.path()).unwrap(), expected);
        assert_eq!(fs::read_dir(&self.0).unwrap().count(), 2);
    }
}
impl Drop for Album {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn every_commit_failure_cleans_up_and_preserves_original() {
    let album = Album::create();
    let path = album.path();
    fs::write(&path, b"old").unwrap();
    let original = identity(&path.metadata().unwrap());
    for failure in [Stage::Write, Stage::Sync, Stage::Verify, Stage::Rename] {
        let result = replace(&path, Some(b"old"), b"new", |stage| {
            if stage == failure {
                Err(WRITE)
            } else {
                Ok(())
            }
        });
        assert_eq!(result, Err(WRITE));
        album.check(b"old");
        assert_eq!(identity(&path.metadata().unwrap()), original);
    }
}

#[test]
fn verify_rereads_bytes_and_creation_cannot_clobber() {
    let album = Album::create();
    let path = album.path();
    let result = replace(&path, None, b"new", |stage| {
        if stage == Stage::Rename {
            fs::write(&path, b"one").unwrap();
        }
        Ok(())
    });
    assert_eq!(result, Err(CHANGED));
    album.check(b"one");
    let result = replace(&path, Some(b"one"), b"new", |stage| {
        if stage == Stage::Verify {
            fs::write(&path, b"two").unwrap();
        }
        Ok(())
    });
    assert_eq!(result, Err(CHANGED));
    album.check(b"two");
    fs::set_permissions(&path, Permissions::from_mode(0o640)).unwrap();
    replace(&path, Some(b"two"), b"new", |_| Ok(())).unwrap();
    album.check(b"new");
    assert_eq!(path.metadata().unwrap().mode() & 0o777, 0o640);
}

#[test]
fn unsafe_destinations_and_oversize_reads() {
    let album = Album::create();
    let path = album.path();
    let raw = album.0.join("a.NEF");
    let attempt = |path: &Path| replace(path, Some(b"original RAW"), b"new", |_| Ok(()));
    assert_eq!(attempt(&raw), Err(UNSAFE));
    fs::hard_link(&raw, &path).unwrap();
    assert_eq!(attempt(&path), Err(UNSAFE));
    album.check(b"original RAW");
    fs::remove_file(&path).unwrap();
    symlink(&raw, &path).unwrap();
    assert!(read(&path).is_err());
    assert_eq!(attempt(&path), Err(UNSAFE));
    album.check(b"original RAW");
    fs::remove_file(&path).unwrap();
    assert_eq!(read(&album.0), Err(UNSAFE));
    File::create(&path)
        .unwrap()
        .set_len(LIMIT as u64 + 1)
        .unwrap();
    assert_eq!(read(&path), Err(UNSAFE));
}

#[test]
fn canonical_stems_are_case_sensitive() {
    let raw = Path::new("Café.NEF");
    assert!(same_stem(raw, Path::new("Cafe\u{301}.XMP")));
    assert!(!same_stem(raw, Path::new("café.XMP")));
}
