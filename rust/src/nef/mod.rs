use std::cmp::Reverse;
use std::collections::HashSet;

mod ffi;
#[cfg(test)]
mod tests;

const HEADER_LIMIT: usize = 512 * 1024;

struct Tiff<'a> {
    bytes: &'a [u8],
    little: bool,
}

struct Directory<'a> {
    entries: &'a [u8],
    next: u32,
}

impl<'a> Tiff<'a> {
    fn new(bytes: &'a [u8]) -> Option<Self> {
        let little = match bytes.get(..8)? {
            [b'I', b'I', 42, 0, ..] => true,
            [b'M', b'M', 0, 42, ..] => false,
            _ => return None,
        };
        Some(Self { bytes, little })
    }

    // Called only on the validated header, complete directory entries or pointer words.
    fn short(&self, bytes: &[u8]) -> u16 {
        let word = [bytes[0], bytes[1]];
        if self.little {
            u16::from_le_bytes(word)
        } else {
            u16::from_be_bytes(word)
        }
    }

    fn long(&self, bytes: &[u8]) -> u32 {
        let word = [bytes[0], bytes[1], bytes[2], bytes[3]];
        if self.little {
            u32::from_le_bytes(word)
        } else {
            u32::from_be_bytes(word)
        }
    }

    fn at(&self, offset: u32) -> Option<&'a [u8]> {
        if offset < 8 {
            return None;
        }
        self.bytes.get(offset as usize..)
    }

    fn directory(&self, offset: u32) -> Option<Directory<'a>> {
        let data = self.at(offset)?;
        let size = usize::from(self.short(data.get(..2)?)) * 12;
        let entries = data.get(2..2 + size)?;
        let next = self.long(data.get(2 + size..6 + size)?);
        Some(Directory { entries, next })
    }

    fn date(&self, entry: &[u8]) -> Option<i64> {
        if self.short(&entry[2..]) != 2 || self.long(&entry[4..]) != 20 {
            return None;
        }
        timestamp(self.at(self.long(&entry[8..]))?.get(..20)?)
    }
}

// Encode EXIF wall time as UTC. Match Foundation's Julian/Gregorian cutover.
fn timestamp(s: &[u8]) -> Option<i64> {
    if s.len() != 20 || [s[4], s[7], s[10], s[13], s[16], s[19]] != *b":: ::\0" {
        return None;
    }
    fn number(bytes: &[u8]) -> Option<i64> {
        bytes.iter().try_fold(0, |n, &b| {
            b.is_ascii_digit().then(|| 10 * n + i64::from(b - b'0'))
        })
    }
    let year = number(&s[..4])?;
    let month = number(&s[5..7])?;
    let day = number(&s[8..10])?;
    let hour = number(&s[11..13])?;
    let minute = number(&s[14..16])?;
    let second = number(&s[17..19])?;
    if year == 0
        || !(1..=12).contains(&month)
        || hour > 23
        || minute > 59
        || second > 59
        || (year == 1582 && month == 10 && (5..15).contains(&day))
    {
        return None;
    }
    let gregorian = (year, month, day) >= (1582, 10, 15);
    let leap = year % 4 == 0 && (!gregorian || year % 100 != 0 || year % 400 == 0);
    let months = [
        31,
        28 + i64::from(leap),
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    ];
    let index = month as usize - 1;
    if !(1..=months[index]).contains(&day) {
        return None;
    }
    let y = year - 1;
    let before_year = 365 * y + y / 4 + if gregorian { y / 400 - y / 100 } else { -2 };
    const DAYS_BEFORE_UNIX_EPOCH: i64 = 719_162;
    let days = before_year + months[..index].iter().sum::<i64>() + day - 1 - DAYS_BEFORE_UNIX_EPOCH;
    Some(days * 86400 + hour * 3600 + minute * 60 + second)
}

pub(crate) fn metadata(header: &[u8]) -> (Option<i64>, u32) {
    let Some(tiff) = Tiff::new(header) else {
        return (None, 1);
    };
    let Some(root) = tiff.directory(tiff.long(&header[4..])) else {
        return (None, 1);
    };
    let mut orientation = 1;
    let mut exif = None;
    let mut fallback = None;
    for entry in root.entries.chunks_exact(12) {
        match (
            tiff.short(entry),
            tiff.short(&entry[2..]),
            tiff.long(&entry[4..]),
        ) {
            (0x0112, 3, 1) => {
                orientation = match tiff.short(&entry[8..]) {
                    v @ 1..=8 => u32::from(v),
                    _ => 1,
                }
            }
            (0x8769, 4, 1) => exif = Some(tiff.long(&entry[8..])),
            (0x0132, _, _) => fallback = Some(entry),
            _ => (),
        }
    }
    let date = exif
        .and_then(|offset| tiff.directory(offset))
        .and_then(|dir| {
            dir.entries
                .chunks_exact(12)
                .find(|entry| tiff.short(entry) == 0x9003)
        })
        .and_then(|entry| tiff.date(entry))
        .or_else(|| fallback.and_then(|entry| tiff.date(entry)));
    (date, orientation)
}

#[repr(C)]
#[derive(Debug, PartialEq, Eq)]
struct Candidate {
    start: u32,
    length: u32,
}

fn candidates(header: &[u8], file_size: u64) -> Vec<Candidate> {
    let limit = file_size.min(HEADER_LIMIT as u64) as usize;
    let Some(tiff) = Tiff::new(&header[..header.len().min(limit)]) else {
        return vec![];
    };
    let mut pending = vec![tiff.long(&header[4..])];
    let mut visited = HashSet::new();
    let mut ranges = Vec::new();
    // Charge overlapping directories and reused pointer arrays each time they are walked.
    let mut budget = HEADER_LIMIT;
    while let Some(offset) = pending.pop() {
        if !visited.insert(offset) {
            continue;
        }
        let Some(dir) = tiff.directory(offset) else {
            continue;
        };
        let size = dir.entries.len() + 6;
        if size > budget {
            continue;
        }
        budget -= size;
        if dir.next != 0 {
            pending.push(dir.next);
        }
        let (mut start, mut length) = (0, 0);
        for entry in dir.entries.chunks_exact(12) {
            let value = tiff.long(&entry[8..]);
            match (
                tiff.short(entry),
                tiff.short(&entry[2..]),
                tiff.long(&entry[4..]),
            ) {
                (0x0201, 4, 1) => start = value,
                (0x0202, 4, 1) => length = value,
                (0x014a, 4 | 13, 1) => pending.push(value),
                (0x014a, 4 | 13, count) if count > 1 && count as usize <= budget / 4 => {
                    let bytes = count as usize * 4;
                    if let Some(array) = tiff.at(value).and_then(|s| s.get(..bytes)) {
                        budget -= bytes;
                        pending.extend(array.chunks_exact(4).map(|word| tiff.long(word)));
                    }
                }
                _ => (),
            }
        }
        if start >= 8 && length > 0 && u64::from(start) + u64::from(length) <= file_size {
            ranges.push(Candidate { start, length });
        }
    }
    ranges.sort_unstable_by_key(|r| (Reverse(r.length), r.start));
    ranges.dedup();
    ranges
}
