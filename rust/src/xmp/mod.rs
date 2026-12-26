//! Inspect only top-level RDF descriptions. Expat resolves aliases and validates
//! the document, while edits use byte offsets into the original UTF-8 packet.
mod expat;
mod ffi;
#[cfg(test)]
mod tests;

use std::{collections::HashMap, ops::Range};

const LIMIT: usize = 8 * 1024 * 1024;
const RDF: &str = "http://www.w3.org/1999/02/22-rdf-syntax-ns#";
const XMP: &str = "http://ns.adobe.com/xap/1.0/";
const DM: &str = "http://ns.adobe.com/xmp/1.0/DynamicMedia/";
const DTD: i32 = -1;
const RATING: i32 = -2;
const FLAG: i32 = -3;
const MALFORMED: i32 = -4;
const UNSUPPORTED: i32 = -5;

#[derive(Clone, Copy)]
enum Field {
    Rating,
    Pick,
    Good,
}
use Field::*;
impl Field {
    fn from_name(name: (&str, &str)) -> Option<Self> {
        match name {
            (XMP, "Rating") => Some(Rating),
            (DM, "pick") => Some(Pick),
            (DM, "good") => Some(Good),
            _ => None,
        }
    }
}
struct Span {
    value: Range<usize>,
    whole: Range<usize>,
}
#[derive(Default)]
struct Packet {
    rating: Option<u8>,
    pick: Option<i8>,
    good: Option<i8>,
    fields: [Option<Span>; 3],
    insertion: Option<usize>,
    namespaces: HashMap<String, String>,
}
impl Packet {
    fn flag(&self) -> i8 {
        self.pick.or(self.good).unwrap_or(0)
    }
    fn record(&mut self, field: Field, span: Span, text: &str) -> Result<(), i32> {
        if self.fields[field as usize].replace(span).is_some() {
            return Err(match field {
                Rating => RATING,
                _ => FLAG,
            });
        }
        // Foundation's whitespacesAndNewlines also contains ZERO WIDTH SPACE.
        let v = text.trim_matches(|c: char| c.is_whitespace() || c == '\u{200b}');
        match field {
            Rating => {
                let n = v.parse::<i64>().map_err(|_| RATING)?;
                if !(0..=5).contains(&n) {
                    return Err(RATING);
                }
                self.rating = Some(n as u8);
            }
            Pick => {
                self.pick = Some(match v {
                    "1" => 1,
                    "0" => 0,
                    "-1" => -1,
                    _ => return Err(FLAG),
                })
            }
            Good => {
                self.good = Some(if v == "1" || v.eq_ignore_ascii_case("true") {
                    1
                } else if v == "0" || v.eq_ignore_ascii_case("false") {
                    -1
                } else {
                    return Err(FLAG);
                })
            }
        }
        Ok(())
    }
}

fn trim(bytes: &[u8], mut range: Range<usize>) -> Range<usize> {
    while !range.is_empty() && bytes[range.start].is_ascii_whitespace() {
        range.start += 1;
    }
    while !range.is_empty() && bytes[range.end - 1].is_ascii_whitespace() {
        range.end -= 1;
    }
    range
}

// Scan only a validated opening tag. Skip entire quoted values, including any
// occurrences of '>', '=' and strings that look like the requested attribute.
fn attribute(bytes: &[u8], tag: Range<usize>, qualified: &str) -> Option<Span> {
    let mut i = tag.start;
    while i < tag.end {
        let eq = i + bytes[i..tag.end].iter().position(|&b| b == b'=')?;
        let mut end = eq;
        while end > i && bytes[end - 1].is_ascii_whitespace() {
            end -= 1;
        }
        let mut start = end;
        while start > i && !bytes[start - 1].is_ascii_whitespace() {
            start -= 1;
        }
        let quote = eq
            + 1
            + bytes[eq + 1..tag.end]
                .iter()
                .position(|b| !b.is_ascii_whitespace())?;
        let close = quote
            + 1
            + bytes[quote + 1..tag.end]
                .iter()
                .position(|&b| b == bytes[quote])?;
        i = close + 1;
        if &bytes[start..end] == qualified.as_bytes() {
            if start > tag.start && bytes[start - 1] == b' ' {
                start -= 1;
            }
            return Some(Span {
                value: trim(bytes, quote + 1..close),
                whole: start..i,
            });
        }
    }
    None
}

pub(crate) fn parse(data: &[u8]) -> Result<(Option<u8>, i8), i32> {
    let packet = expat::read(data)?;
    Ok((packet.rating, packet.flag()))
}

pub(crate) fn patch(data: &[u8], rating: u8, flag: i8) -> Result<Vec<u8>, i32> {
    if rating > 5 {
        return Err(RATING);
    }
    if !(-1..=1).contains(&flag) {
        return Err(FLAG);
    }
    let mut packet = expat::read(data)?;
    let old_flag = packet.flag();
    let mut edits = Vec::new();
    let mut additions = String::new();
    let mut set = |field: Field, value: Option<&str>| {
        if let Some(span) = packet.fields[field as usize].take() {
            edits.push(match value {
                Some(s) => (span.value, s.to_owned()),
                None => (span.whole, String::new()),
            });
        } else if let Some(v) = value {
            let (base, uri, local) = match field {
                Rating => ("xmp", XMP, "Rating"),
                Pick => ("xmpDM", DM, "pick"),
                Good => ("xmpDM", DM, "good"),
            };
            let mut prefix = base.to_owned();
            let mut suffix = 0;
            while packet
                .namespaces
                .get(&prefix)
                .is_some_and(|bound| bound != uri)
            {
                suffix += 1;
                prefix = format!("{base}{suffix}");
            }
            if packet
                .namespaces
                .insert(prefix.clone(), uri.to_owned())
                .is_none()
            {
                additions.push_str(&format!(" xmlns:{prefix}=\"{uri}\""));
            }
            additions.push_str(&format!(" {prefix}:{local}=\"{v}\""));
        }
    };
    // A flag-only edit must leave a missing rating absent.
    if packet.rating.unwrap_or(0) != rating {
        set(Rating, Some(&rating.to_string()));
    }
    if old_flag != flag {
        set(Pick, Some(&flag.to_string()));
        set(
            Good,
            match flag {
                1 => Some("True"),
                -1 => Some("False"),
                _ => None,
            },
        );
    }
    if !additions.is_empty() {
        let i = packet.insertion.ok_or(UNSUPPORTED)?;
        edits.push((i..i, additions));
    }
    if edits.is_empty() {
        return Ok(data.to_vec());
    }
    edits.sort_by_key(|(range, _)| range.start);
    let mut output = Vec::with_capacity(data.len() + 256);
    let mut cursor = 0;
    for (range, value) in edits {
        output.extend_from_slice(data.get(cursor..range.start).ok_or(MALFORMED)?);
        output.extend_from_slice(value.as_bytes());
        cursor = range.end;
    }
    output.extend_from_slice(&data[cursor..]);
    let desired = if rating == 0 && packet.rating.is_none() {
        None
    } else {
        Some(rating)
    };
    if parse(&output)? != (desired, flag) {
        return Err(UNSUPPORTED);
    }
    Ok(output)
}
