mod cache;
mod nef;
mod save;
mod scan;
mod xmp;

use std::panic::{catch_unwind, AssertUnwindSafe};

#[no_mangle]
pub extern "C" fn sid_abi_version() -> u32 {
    1
}

fn guarded<T: Default>(f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    #[test]
    fn panic_becomes_failure() {
        assert_eq!(super::guarded::<u32>(|| panic!("test")), 0);
    }
}
