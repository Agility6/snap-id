use super::*;
use std::os::unix::fs::symlink;

extern "C" fn running() -> u8 {
    0
}

struct Fixture(PathBuf);
impl Fixture {
    fn new() -> Self {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let root = std::env::temp_dir().join(format!(
            "snapid-scan-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Relaxed)
        ));
        fs::create_dir(&root).unwrap();
        Self(root)
    }
    fn item(&self, name: &str, kind: Kind) -> Item {
        let path = self.0.join(name);
        fs::write(&path, []).unwrap();
        Item {
            path,
            kind,
            regular: true,
        }
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn duplicate_stems_are_blocked_even_on_case_insensitive_volumes() {
    let f = Fixture::new();
    let items = [
        f.item("a.NEF", Kind::Raw),
        f.item("a.nef", Kind::Raw),
        f.item("a.XMP", Kind::Xmp),
        f.item("b.NEF", Kind::Raw),
        f.item("b.XMP", Kind::Xmp),
        f.item("b.xmp", Kind::Xmp),
    ];
    let rows = scan(&items, &[1, 1, 1, 2, 2, 2], running).unwrap();
    assert_eq!(rows.len(), 3);
    assert!(rows.iter().all(|row| row.state == State::Ambiguous));
    assert_eq!(
        rows.iter().map(|row| row.sidecar).collect::<Vec<_>>(),
        [2, 2, 3]
    );
}

#[test]
fn unreadable_and_replaced_raw_are_issues_and_reads_are_bounded() {
    let f = Fixture::new();
    let items = [
        f.item("absent.NEF", Kind::Raw),
        f.item("changed.NEF", Kind::Raw),
        f.item("ok.NEF", Kind::Raw),
    ];
    fs::remove_file(&items[0].path).unwrap();
    fs::remove_file(&items[1].path).unwrap();
    symlink(&items[2].path, &items[1].path).unwrap();
    let bytes = vec![42; 100_000];
    fs::write(&items[2].path, &bytes).unwrap();
    let mut buffer = Vec::new();
    header(&items[2].path, &mut buffer).unwrap();
    assert_eq!(buffer.len(), 65536);
    let rows = scan(&items, &[1, 2, 3], running).unwrap();
    assert_eq!(
        rows.iter().map(|r| r.state).collect::<Vec<_>>(),
        [State::RawError, State::RawError, State::Missing]
    );
    assert_eq!(fs::read(&items[2].path).unwrap(), bytes);
}

#[test]
fn cancellation_during_read_phase_discards_results() {
    static CALLS: AtomicUsize = AtomicUsize::new(0);
    extern "C" fn cancelled() -> u8 {
        (CALLS.fetch_add(1, Relaxed) > 0) as u8
    }
    let f = Fixture::new();
    let items = [f.item("a.NEF", Kind::Raw)];
    assert!(matches!(scan(&items, &[1], cancelled), Err(CANCELLED)));
    assert_eq!(scan(&items, &[1], running).unwrap().len(), 1);
}
