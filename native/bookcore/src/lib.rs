//! Reads the book formats that have no good Dart reader: DjVu, comics packed
//! as RAR or 7z, and Kindle's KFX. Copy-protected files are refused.
//!
//! One function: bytes in, bytes out. Lists of files come back as
//! `name length (u32 LE), name, data length (u32 LE), data`, repeated.

use std::io::{Cursor, Read};
use std::panic::{AssertUnwindSafe, catch_unwind};

/// The most a comic may unpack to, whatever it claims.
const MAX_TOTAL: u64 = 2 << 30;
const MAX_FILE: u64 = 200 << 20;

type Out = Result<Vec<u8>, String>;

fn is_picture(name: &str) -> bool {
    let n = name.to_lowercase();
    [".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp"].iter().any(|e| n.ends_with(e))
}

fn put(out: &mut Vec<u8>, name: &str, data: &[u8]) {
    out.extend((name.len() as u32).to_le_bytes());
    out.extend(name.as_bytes());
    out.extend((data.len() as u32).to_le_bytes());
    out.extend(data);
}

/// DjVu to PDF: pictures of the pages, with the text it holds and its contents.
pub fn djvu(data: &[u8]) -> Out {
    use djvu_rs::pdf::{PdfOptions, djvu_to_pdf};
    let doc = djvu_rs::DjVuDocument::parse(data).map_err(|e| format!("damaged:{e}"))?;
    let o = PdfOptions::default().with_dpi(200).with_jpeg_quality(Some(85)).with_ccitt_g4(true);
    djvu_to_pdf(&doc, &o).map_err(|e| format!("damaged:{e}"))
}

pub fn rar(data: &[u8]) -> Out {
    use rar_reader::{Archive, Error, Limits};
    let bad = |e: Error| match e {
        Error::Unsupported(u) => format!("locked:{u:?}"),
        e => format!("damaged:{e}"),
    };
    let mut limits = Limits::default();
    limits.max_total_size = MAX_TOTAL;
    limits.max_entry_size = MAX_FILE;
    let mut a = Archive::with_limits(Cursor::new(data), limits).map_err(bad)?;
    let mut out = Vec::new();
    for i in 0..a.entries().len() {
        let e = &a.entries()[i];
        if !e.is_file() || !is_picture(&e.name) {
            continue;
        }
        let name = e.name.replace('\\', "/");
        put(&mut out, &name, &a.extract_to_vec(i).map_err(bad)?);
    }
    Ok(out)
}

pub fn sevenz(data: &[u8]) -> Out {
    use sevenz_rust2::{ArchiveReader, Password};
    let bad = |e: sevenz_rust2::Error| {
        let t = format!("{e:?}");
        if t.contains("assword") || t.contains("ncrypt") || t.contains("AES") { format!("locked:{t}") } else { format!("damaged:{t}") }
    };
    let mut a = ArchiveReader::new(Cursor::new(data), Password::empty()).map_err(bad)?;
    let mut out = Vec::new();
    a.for_each_entries(|e, r| {
        let keep = !e.is_directory() && is_picture(e.name());
        let mut d = Vec::new();
        // files share one compressed stream: each must be read to reach the next
        let n = r.take(MAX_FILE + 1).read_to_end(&mut d)? as u64;
        if n > MAX_FILE || out.len() as u64 + n > MAX_TOTAL {
            return Err(std::io::Error::other("too large").into());
        }
        if keep {
            put(&mut out, e.name(), &d);
        }
        Ok(true)
    })
    .map_err(bad)?;
    Ok(out)
}

mod kfx;
/// KFX to web pages: "title", "author", "toc" (level, title, address in
/// lines), "cover", the pages as "page/<number>" and the pictures by name.
pub fn read_kfx(data: &[u8]) -> Out {
    kfx::read(data)
}

/// `kind`: 1 DjVu, 2 RAR, 3 7z, 4 KFX. Returns 0 with the result, or 1 with a
/// message, in a buffer to be given back to [`bookcore_free`].
///
/// # Safety
/// `data` must point to `len` readable bytes; `out` and `out_len` must be valid to write to.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bookcore_read(kind: i32, data: *const u8, len: usize, out: *mut *mut u8, out_len: *mut usize) -> i32 {
    let bytes = if len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(data, len) } };
    // a damaged file must never take the app down
    let r = catch_unwind(AssertUnwindSafe(|| match kind {
        1 => djvu(bytes),
        2 => rar(bytes),
        3 => sevenz(bytes),
        4 => read_kfx(bytes),
        _ => Err("damaged:kind".into()),
    }))
    .unwrap_or_else(|_| Err("damaged:panic".into()));
    let (code, v) = match r {
        Ok(v) => (0, v),
        Err(e) => (1, e.into_bytes()),
    };
    let mut b = v.into_boxed_slice();
    unsafe {
        *out_len = b.len();
        *out = b.as_mut_ptr();
    }
    std::mem::forget(b);
    code
}

/// # Safety
/// `data` and `len` must be exactly what [`bookcore_read`] gave.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bookcore_free(data: *mut u8, len: usize) {
    if !data.is_null() {
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(data, len)) });
    }
}
