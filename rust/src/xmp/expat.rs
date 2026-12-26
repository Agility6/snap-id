use super::*;
use std::ffi::{c_char, c_long, c_void, CStr};
use std::ptr;

type Handle = *mut c_void;
type Str = *const c_char;
type Attributes = *const Str;
#[link(name = "expat")]
extern "C" {
    fn XML_ParserCreateNS(encoding: Str, separator: c_char) -> Handle;
    fn XML_ParserFree(parser: Handle);
    fn XML_SetUserData(parser: Handle, data: Handle);
    fn XML_SetReturnNSTriplet(parser: Handle, enabled: i32);
    fn XML_SetElementHandler(
        parser: Handle,
        start: unsafe extern "C" fn(Handle, Str, Attributes),
        end: unsafe extern "C" fn(Handle, Str),
    );
    fn XML_SetStartDoctypeDeclHandler(
        parser: Handle,
        handler: unsafe extern "C" fn(Handle, Str, Str, Str, i32),
    );
    fn XML_SetProcessingInstructionHandler(
        parser: Handle,
        handler: unsafe extern "C" fn(Handle, Str, Str),
    );
    fn XML_SetXmlDeclHandler(parser: Handle, handler: unsafe extern "C" fn(Handle, Str, Str, i32));
    fn XML_SetNamespaceDeclHandler(
        parser: Handle,
        start: unsafe extern "C" fn(Handle, Str, Str),
        end: unsafe extern "C" fn(Handle, Str),
    );
    fn XML_GetCurrentByteIndex(parser: Handle) -> c_long;
    fn XML_GetCurrentByteCount(parser: Handle) -> i32;
    fn XML_StopParser(parser: Handle, resumable: u8) -> i32;
    fn XML_Parse(parser: Handle, data: Str, len: i32, final_chunk: i32) -> i32;
}
struct Parser(Handle);
impl Drop for Parser {
    fn drop(&mut self) {
        unsafe { XML_ParserFree(self.0) }
    }
}
struct State<'a> {
    parser: Handle,
    data: &'a [u8],
    packet: Packet,
    error: Option<i32>,
    depth: usize,
    rdf: Option<usize>,
    description: bool,
    scalar: Option<(Field, Range<usize>)>,
    // Until the first Description opens, track in-scope bindings in declaration order.
    bindings: Vec<(String, String)>,
}

pub(super) fn read(data: &[u8]) -> Result<Packet, i32> {
    if data.len() > LIMIT || data.contains(&0) {
        return Err(UNSUPPORTED);
    }
    // Expat calls the handlers synchronously, borrowing state and input until
    // XML_Parse returns. No external entity handler is installed.
    let parser = Parser(unsafe { XML_ParserCreateNS(ptr::null(), 31) });
    let p = parser.0;
    if p.is_null() {
        return Err(UNSUPPORTED);
    }
    let mut state = State {
        parser: p,
        data,
        packet: Packet::default(),
        error: None,
        depth: 0,
        rdf: None,
        description: false,
        scalar: None,
        bindings: Vec::new(),
    };
    let status = unsafe {
        XML_SetUserData(p, ptr::addr_of_mut!(state).cast());
        XML_SetReturnNSTriplet(p, 1);
        XML_SetStartDoctypeDeclHandler(p, doctype);
        XML_SetProcessingInstructionHandler(p, instruction);
        XML_SetXmlDeclHandler(p, declaration);
        XML_SetNamespaceDeclHandler(p, bind, unbind);
        XML_SetElementHandler(p, start, end);
        XML_Parse(p, data.as_ptr().cast(), data.len() as i32, 1)
    };
    if let Some(e) = state.error {
        return Err(e);
    }
    if status != 1 {
        return Err(MALFORMED);
    }
    let packet = state.packet;
    if packet.insertion.is_none() {
        return Err(UNSUPPORTED);
    }
    if matches!((packet.pick,packet.good),(Some(a),Some(b)) if a != b) {
        return Err(FLAG);
    }
    Ok(packet)
}

// Contain panics inside each callback, before crossing Expat's C stack frames.
unsafe fn event(ctx: Handle, f: impl FnOnce(&mut State<'_>) -> Result<(), i32>) {
    let state = unsafe { &mut *ctx.cast::<State<'_>>() };
    if state.error.is_some() {
        return;
    }
    if let Err(e) = crate::guarded(|| Some(f(state))).unwrap_or(Err(MALFORMED)) {
        state.error = Some(e);
        unsafe {
            XML_StopParser(state.parser, 0);
        }
    }
}
// Expat supplies UTF-8, NUL-terminated strings valid during the current callback.
unsafe fn text<'a>(s: Str) -> Result<&'a str, i32> {
    if s.is_null() {
        return Err(MALFORMED);
    }
    unsafe { CStr::from_ptr(s) }.to_str().map_err(|_| MALFORMED)
}
fn split(name: &str) -> ((&str, &str), Option<&str>) {
    let mut parts = name.split('\x1f');
    let first = parts.next().unwrap_or_default();
    match parts.next() {
        Some(local) => ((first, local), parts.next()),
        None => (("", first), None),
    }
}
unsafe extern "C" fn doctype(ctx: Handle, _: Str, _: Str, _: Str, _: i32) {
    unsafe { event(ctx, |_| Err(DTD)) }
}
unsafe extern "C" fn instruction(ctx: Handle, target: Str, content: Str) {
    unsafe {
        event(ctx, |_| {
            if text(target)? == "xpacket" {
                let s: String = text(content)?
                    .chars()
                    .filter(|c| !c.is_whitespace())
                    .collect();
                if s.contains("end='r'") || s.contains("end=\"r\"") {
                    return Err(UNSUPPORTED);
                }
            }
            Ok(())
        })
    }
}
unsafe extern "C" fn declaration(ctx: Handle, _: Str, encoding: Str, _: i32) {
    unsafe {
        event(ctx, |_| {
            if !encoding.is_null()
                && !matches!(
                    text(encoding)?.to_ascii_lowercase().as_str(),
                    "utf-8" | "utf8" | "us-ascii"
                )
            {
                return Err(UNSUPPORTED);
            }
            Ok(())
        })
    }
}
unsafe extern "C" fn bind(ctx: Handle, prefix: Str, uri: Str) {
    unsafe {
        event(ctx, |s| {
            if s.packet.insertion.is_none() && !prefix.is_null() && text(prefix)?.starts_with("xmp")
            {
                s.bindings
                    .push((text(prefix)?.to_owned(), text(uri)?.to_owned()));
            }
            Ok(())
        })
    }
}
unsafe extern "C" fn unbind(ctx: Handle, prefix: Str) {
    unsafe {
        event(ctx, |s| {
            // Expat ends namespace declarations in reverse order.
            if s.packet.insertion.is_none() && !prefix.is_null() && text(prefix)?.starts_with("xmp")
            {
                s.bindings.pop();
            }
            Ok(())
        })
    }
}
unsafe extern "C" fn start(ctx: Handle, name: Str, attrs: Attributes) {
    unsafe { event(ctx, |s| s.open(split(text(name)?).0, attrs)) }
}
unsafe extern "C" fn end(ctx: Handle, _: Str) {
    unsafe { event(ctx, |s| s.close()) }
}
impl State<'_> {
    fn tag(&self) -> Result<Range<usize>, i32> {
        let start = usize::try_from(unsafe { XML_GetCurrentByteIndex(self.parser) })
            .map_err(|_| MALFORMED)?;
        let len = usize::try_from(unsafe { XML_GetCurrentByteCount(self.parser) })
            .map_err(|_| MALFORMED)?;
        let end = start
            .checked_add(len)
            .filter(|&n| n <= self.data.len())
            .ok_or(MALFORMED)?;
        Ok(start..end)
    }
    unsafe fn open(&mut self, name: (&str, &str), mut attrs: Attributes) -> Result<(), i32> {
        self.depth += 1;
        if self.depth > 128 || self.scalar.is_some() {
            return Err(UNSUPPORTED);
        }
        if self.depth == 1 && matches!(name, ("adobe:ns:meta/", "xmpmeta" | "xapmeta")) {
            return Ok(());
        }
        if self.depth <= 2 && name == (RDF, "RDF") {
            if self.rdf.is_some() || self.packet.insertion.is_some() {
                return Err(UNSUPPORTED);
            }
            self.rdf = Some(self.depth);
            return Ok(());
        }
        let rdf = self.rdf.ok_or(UNSUPPORTED)?;
        if self.depth == rdf + 2 && self.description {
            if let Some(field) = Field::from_name(name) {
                if !unsafe { *attrs }.is_null() {
                    return Err(UNSUPPORTED);
                }
                self.scalar = Some((field, self.tag()?));
            }
        }
        if self.depth != rdf + 1 || name != (RDF, "Description") {
            return Ok(());
        }
        self.description = true;
        let tag = self.tag()?;
        if tag.len() < 3 {
            return Err(MALFORMED);
        }
        if self.packet.insertion.is_none() {
            let last = tag.end - 1;
            self.packet.insertion = Some(if self.data[last - 1] == b'/' {
                last - 1
            } else {
                last
            });
            self.packet.namespaces.extend(self.bindings.drain(..));
        }
        // Expat gives pairs of expanded names and decoded values, followed by NULL.
        while !unsafe { *attrs }.is_null() {
            let (key, prefix) = split(unsafe { text(*attrs)? });
            let value = unsafe { text(*attrs.add(1))? };
            if key == (RDF, "about") && !value.is_empty() {
                return Err(UNSUPPORTED);
            }
            if let Some(field) = Field::from_name(key) {
                let qualified = format!("{}:{}", prefix.ok_or(MALFORMED)?, key.1);
                let span = attribute(self.data, tag.clone(), &qualified).ok_or(MALFORMED)?;
                self.packet.record(field, span, value)?;
            }
            attrs = unsafe { attrs.add(2) };
        }
        Ok(())
    }
    fn close(&mut self) -> Result<(), i32> {
        if let Some((field, opening)) = self.scalar.take() {
            let closing = self.tag()?;
            if opening.end > closing.start {
                return Err(MALFORMED);
            }
            let value = trim(self.data, opening.end..closing.start);
            let bytes = &self.data[value.clone()];
            if bytes.contains(&b'<') {
                return Err(UNSUPPORTED);
            }
            let span = Span {
                value,
                whole: opening.start..closing.end,
            };
            self.packet.record(
                field,
                span,
                std::str::from_utf8(bytes).map_err(|_| MALFORMED)?,
            )?;
        }
        if self.rdf == Some(self.depth - 1) {
            self.description = false;
        }
        if self.rdf == Some(self.depth) {
            self.rdf = None;
        }
        self.depth -= 1;
        Ok(())
    }
}
