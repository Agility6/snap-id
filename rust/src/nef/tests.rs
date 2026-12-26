use super::*;

#[test]
fn strict_utc_dates() {
    for (date, seconds) in [
        (b"0001:01:01 00:00:00\0", -62135769600),
        (b"1582:10:15 00:00:00\0", -12219292800),
        (b"1969:12:31 23:59:59\0", -1),
        (b"1970:01:01 00:00:00\0", 0),
        (b"2000:02:29 00:00:00\0", 951782400),
    ] {
        assert_eq!(timestamp(date), Some(seconds));
    }
    for date in [
        b"0000:01:01 00:00:00\0",
        b"1900:02:29 00:00:00\0",
        b"2020:04:31 00:00:00\0",
        b"1582:10:10 00:00:00\0",
        b"2020:01:01 24:00:00\0",
        b"2020:01:01 00:60:00\0",
        b"2020:01:01 00:00:60\0",
        b"2020-01-01 00:00:00\0",
        b"2020:01:01 00:00:00x",
    ] {
        assert_eq!(timestamp(date), None);
    }
}

#[test]
fn scanner_reads_big_endian_orientation_and_date() {
    let bytes = b"MM\0*\0\0\0\x08\0\x02\x01\x12\0\x03\0\0\0\x01\0\x08\0\0\x01\x32\0\x02\0\0\0\x14\0\0\0\x26\0\0\0\x001969:12:31 23:59:59\0";
    assert_eq!(metadata(bytes), (Some(-1), 8));
    for end in 0..bytes.len() {
        assert_eq!(
            metadata(&bytes[..end]),
            (None, if end < 38 { 1 } else { 8 })
        );
    }
}

#[test]
fn reused_pointer_arrays_charge_budget_before_next_directory() {
    let mut bytes = vec![0; HEADER_LIMIT];
    bytes[..10].copy_from_slice(b"II*\0\x08\0\0\0\x02\0");
    let count = (HEADER_LIMIT - 30) / (2 * 4);
    for start in [10, 22] {
        bytes[start..start + 4].copy_from_slice(b"J\x01\x04\0");
        bytes[start + 4..start + 8].copy_from_slice(&(count as u32).to_le_bytes());
        bytes[start + 8] = 128;
    }
    bytes[34] = 64;
    bytes[64..90].copy_from_slice(
        b"\x02\0\x01\x02\x04\0\x01\0\0\0\x80\0\0\0\x02\x02\x04\0\x01\0\0\0\x10\0\0\0",
    );
    assert!(candidates(&bytes, 600000).is_empty());
    bytes[22] = 0;
    assert_eq!(
        candidates(&bytes, 600000),
        [Candidate {
            start: 128,
            length: 16
        }]
    );
}
