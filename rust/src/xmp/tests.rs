use super::*;

fn packet(body: &str) -> Vec<u8> {
    format!(r#"<r:RDF xmlns:r="{RDF}" xmlns:m="{XMP}" xmlns:d="{DM}">{body}</r:RDF>"#).into_bytes()
}

#[test]
fn accepts_foundation_whitespace_around_scalar_values() {
    let input =
        packet("<r:Description m:Rating='&#x200b;4' d:pick='1&#x200b;' d:good='&#x200b;True'/>");
    assert_eq!(parse(&input), Ok((Some(4), 1)));
    assert_eq!(patch(&input, 4, 1), Ok(input));
}

#[test]
fn preserves_unrelated_bytes() {
    let body = "<r:Description note=\"中文 > = m:Rating='1'\"><m:Thumb><r:Description m:Rating='2'/></m:Thumb></r:Description><r:Description m:Rating = '  3 '><d:pick>\r\n 1 </d:pick><d:good>True</d:good></r:Description>";
    let before = packet(body);
    assert_eq!(parse(&before), Ok((Some(3), 1)));
    let expected = body
        .replace("  3 ", "  5 ")
        .replace(" 1 ", " 0 ")
        .replace("<d:good>True</d:good>", "");
    assert_eq!(patch(&before, 5, 0), Ok(packet(&expected)));
    assert_eq!(patch(&before, 3, 1), Ok(before));
}
#[test]
fn scopes_prefixes_and_keeps_missing_distinct_from_zero() {
    let input = packet("<r:Description xmlns:xmp='other' xmlns:xmpDM='other' xmlns:xmpDM1='other' xmp:Rating='5'/><r:Description/>");
    let picked = patch(&input, 0, 1).unwrap();
    assert_eq!(parse(&picked), Ok((None, 1)));
    let rated = patch(&picked, 4, -1).unwrap();
    let s = std::str::from_utf8(&rated).unwrap();
    assert!(s.contains("xmpDM2:pick=\"-1\" xmpDM2:good=\"False\""));
    assert!(s.contains("xmp1:Rating=\"4\""));
    let clear = patch(&rated, 0, 0).unwrap();
    assert_eq!(parse(&clear), Ok((Some(0), 0)));
}
#[test]
fn rejects_unsafe_or_ambiguous_fields() {
    for (body, code) in [
        ("<r:Description m:Rating='-1'/>", RATING),
        (
            "<r:Description m:Rating='1'/><r:Description m:Rating='1'/>",
            RATING,
        ),
        ("<r:Description d:pick='0' d:good='0'/>", FLAG),
        (
            "<r:Description d:good='True'><d:good>True</d:good></r:Description>",
            FLAG,
        ),
        ("<r:Description r:about='other'/>", UNSUPPORTED),
        (
            "<r:Description><m:Rating><a/></m:Rating></r:Description>",
            UNSUPPORTED,
        ),
        (
            "<r:Description><m:Rating>1<!--x--></m:Rating></r:Description>",
            UNSUPPORTED,
        ),
        ("<r:Description/><?xpacket end = 'r'?>", UNSUPPORTED),
        ("<r:Description>", MALFORMED),
    ] {
        assert_eq!(patch(&packet(body), 3, 1), Err(code), "{body}");
    }
    assert_eq!(parse(b"<!DOCTYPE foo><foo/>"), Err(DTD));
    assert_eq!(
        parse(b"<?xml version='1.0' encoding='ISO-8859-1'?><foo/>"),
        Err(UNSUPPORTED)
    );
    assert_eq!(parse(b"<foo/>\0"), Err(UNSUPPORTED));
}
#[test]
fn bounds_input_and_rechecks_growing_output() {
    let nested = |n| {
        packet(&format!(
            "<r:Description>{}{}</r:Description>",
            "<a>".repeat(n),
            "</a>".repeat(n)
        ))
    };
    assert_eq!(parse(&nested(126)), Ok((None, 0)));
    assert_eq!(parse(&nested(127)), Err(UNSUPPORTED));
    let mut data = packet("<r:Description/>");
    data.resize(LIMIT, b' ');
    assert_eq!(parse(&data), Ok((None, 0)));
    assert_eq!(patch(&data, 5, 1), Err(UNSUPPORTED));
    data.push(b' ');
    assert_eq!(parse(&data), Err(UNSUPPORTED));
}
#[test]
fn bridge_validates_inputs_and_releases_patches() {
    use ffi::*;
    let data = packet("<r:Description/>");
    unsafe {
        assert_eq!(sid_xmp_parse(std::ptr::null(), 1).status, MALFORMED);
        assert_eq!(sid_xmp_parse(std::ptr::null(), 0).status, MALFORMED);
        assert_eq!(
            sid_xmp_patch(data.as_ptr(), data.len(), 6, 0).status,
            RATING
        );
        assert_eq!(sid_xmp_patch(data.as_ptr(), data.len(), 0, 2).status, FLAG);
        for _ in 0..10 {
            let result = sid_xmp_patch(data.as_ptr(), data.len(), 2, -1);
            assert_eq!(result.status, 1);
            let parsed = sid_xmp_parse(result.bytes, result.len);
            assert_eq!((parsed.status, parsed.rating, parsed.flag), (1, 2, -1));
            sid_xmp_free(result.bytes, result.len);
        }
    }
}
