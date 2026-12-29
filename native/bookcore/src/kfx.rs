//! Kindle's KFX: a container of "fragments" in Amazon's Ion encoding, in which
//! names are numbers ($145 = content, $157 = style and so on). Only the
//! container and Ion parsing come from ebook-rs; this builds the web pages.

use crate::{Out, put};
use ebook_rs::kfx::container::{KfxContainer, KfxIndexEntry};
use ebook_rs::kfx::ion::{IonValue as V, decode_stream};
use std::collections::HashMap;

fn un(v: &V) -> &V {
    match v {
        V::Annotated(_, b) => un(b),
        v => v,
    }
}
fn get(v: &V, k: u64) -> Option<&V> {
    match un(v) {
        V::Struct(f) => f.iter().find(|(n, _)| *n == k).map(|(_, v)| un(v)),
        _ => None,
    }
}
fn list(v: Option<&V>) -> &[V] {
    match v.map(un) {
        Some(V::List(l)) => l,
        _ => &[],
    }
}
fn sym(v: Option<&V>) -> Option<u64> {
    match v.map(un) {
        Some(V::Symbol(s)) => Some(*s),
        _ => None,
    }
}
fn text(v: Option<&V>) -> Option<&str> {
    match v.map(un) {
        Some(V::String(s)) => Some(s),
        _ => None,
    }
}
fn int(v: Option<&V>) -> Option<i64> {
    match v.map(un) {
        Some(V::Int(i)) => Some(*i),
        _ => None,
    }
}
fn num(v: Option<&V>) -> Option<f64> {
    match v.map(un)? {
        V::Int(i) => Some(*i as f64),
        V::Decimal(b) => {
            // a signed exponent, then a signed number
            let (mut i, mut e, first) = (0, 0i64, *b.first()?);
            let neg = first & 0x40 != 0;
            loop {
                let c = *b.get(i)?;
                e = e << 7 | (c & if i == 0 { 0x3F } else { 0x7F }) as i64;
                i += 1;
                if c & 0x80 != 0 {
                    break;
                }
                if i > 4 {
                    return None;
                }
            }
            if neg {
                e = -e;
            }
            let (mut m, mut minus) = (0f64, false);
            for (k, c) in b[i..].iter().enumerate() {
                if k == 0 {
                    minus = c & 0x80 != 0;
                }
                m = m * 256.0 + (c & if k == 0 { 0x7F } else { 0xFF }) as f64;
            }
            Some(if minus { -m } else { m } * 10f64.powi(e.clamp(-300, 300) as i32))
        }
        _ => None,
    }
}
/// A length in ems (or lines, or parts of the base size); percentages of the page as given.
fn ems(v: Option<&V>) -> Option<f64> {
    let v = v?;
    let n = num(get(v, 307)).or_else(|| num(Some(v)))?;
    Some(match sym(get(v, 306)) {
        Some(314) => n / 100.0 * 25.0, // percent of the width
        Some(319) => n / 16.0,         // px
        Some(318) => n / 12.0,         // pt
        _ => n,
    })
}

fn esc(s: &str, out: &mut String) {
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\n' | '\u{2028}' => out.push_str("<br/>"),
            c => out.push(c),
        }
    }
}

#[derive(Default)]
struct Book {
    frags: HashMap<(u32, u64), V>, // (kind, name)
    pics: HashMap<u64, String>,    // resource -> file name
}

impl Book {
    fn frag(&self, kind: u32, name: Option<u64>) -> Option<&V> {
        self.frags.get(&(kind, name?))
    }

    /// A property of a node: its own, or its style's.
    fn prop<'a>(&'a self, n: &'a V, k: u64) -> Option<&'a V> {
        get(n, k).or_else(|| self.frag(157, sym(get(n, 157))).and_then(|s| get(s, k)))
    }

    /// Opening and closing tags for the looks of a piece of text.
    fn looks(&self, n: &V, parent_bold: bool) -> (String, String) {
        let (mut a, mut b) = (String::new(), String::new());
        let mut tag = |t: &str| {
            a.push_str(&format!("<{t}>"));
            b.insert_str(0, &format!("</{t}>"));
        };
        if matches!(sym(self.prop(n, 13)), Some(361..=363)) && !parent_bold {
            tag("b");
        }
        if matches!(sym(self.prop(n, 12)), Some(381 | 382)) {
            tag("i");
        }
        if matches!(sym(self.prop(n, 23)), Some(328 | 329 | 330 | 331)) {
            tag("u");
        }
        if matches!(sym(self.prop(n, 27)), Some(328 | 329 | 330 | 331)) {
            tag("s");
        }
        let shift = ems(self.prop(n, 31)).unwrap_or(0.0);
        match sym(self.prop(n, 44)) {
            Some(370) => tag("sup"),
            Some(371) => tag("sub"),
            _ if shift > 0.05 => tag("sup"),
            _ if shift < -0.05 => tag("sub"),
            _ => {}
        }
        if text(self.prop(n, 11)).is_some_and(|f| f.to_lowercase().contains("mono") || f.to_lowercase().contains("courier")) {
            tag("tt");
        }
        (a, b)
    }

    fn content(&self, n: &V) -> Option<String> {
        let c = get(n, 145)?;
        if let Some(s) = text(Some(c)) {
            return Some(s.to_string());
        }
        let l = self.frag(145, sym(get(c, 4)))?;
        text(list(get(l, 146)).get(usize::try_from(int(get(c, 403))?).ok()?)).map(str::to_string)
    }

    /// Text with the looks that apply to parts of it.
    fn runs(&self, s: &str, n: &V, bold: bool, out: &mut String) {
        let chars: Vec<char> = s.chars().collect();
        let events: Vec<(usize, usize, &V)> = list(get(n, 142))
            .iter()
            .filter_map(|e| {
                let from = usize::try_from(int(get(e, 143))?).ok()?.min(chars.len());
                let len = usize::try_from(int(get(e, 144))?).ok()?;
                Some((from, from.saturating_add(len).min(chars.len()), e))
            })
            .collect();
        let mut cuts: Vec<usize> = events.iter().flat_map(|e| [e.0, e.1]).chain([0, chars.len()]).collect();
        cuts.sort();
        cuts.dedup();
        for w in cuts.windows(2) {
            let (mut a, mut b) = (String::new(), String::new());
            for e in events.iter().filter(|e| e.0 <= w[0] && e.1 >= w[1]) {
                let (x, y) = self.looks(e.2, bold);
                a.push_str(&x);
                b.insert_str(0, &y);
            }
            out.push_str(&a);
            esc(&chars[w[0]..w[1]].iter().collect::<String>(), out);
            out.push_str(&b);
        }
    }

    fn node(&self, n: &V, depth: usize, inline: bool, head: bool, out: &mut String) {
        if depth > 60 || out.len() > 200 << 20 {
            return;
        }
        if let Some(s) = text(Some(n)) {
            return esc(s, out);
        }
        if let Some(s) = sym(Some(n)) {
            if let Some(f) = self.frag(608, Some(s)) {
                self.node(f, depth + 1, inline, head, out);
            }
            return;
        }
        if sym(self.prop(n, 68)) == Some(348) && get(n, 145).is_none() && get(n, 146).is_none() {
            return;
        }
        let kind = sym(get(n, 159)).unwrap_or(269);
        let id = int(get(n, 155)).map(|i| format!(" id=\"e{i}\"")).unwrap_or_default();
        let kids = list(get(n, 146));
        let story = list(self.frag(259, sym(get(n, 176))).and_then(|s| get(s, 146)));
        let children = |out: &mut String, inline: bool, head: bool| {
            for k in kids.iter().chain(story) {
                self.node(k, depth + 1, inline, head, out);
            }
        };
        match kind {
            271 => {
                if let Some(p) = sym(get(n, 175)).and_then(|r| self.pics.get(&r)) {
                    out.push_str(&format!("<img{id} src=\"{p}\"/>"));
                }
                return;
            }
            596 => return out.push_str(&format!("<hr{id}/>")),
            272 | 274 => return,
            _ => {}
        }
        let level = int(get(n, 790)).filter(|l| (1..=6).contains(l));
        let bold = level.is_some() || head;
        let mut css = String::new();
        match sym(self.prop(n, 34)) {
            Some(320) => css.push_str("text-align:center;"),
            Some(61 | 681) => css.push_str("text-align:right;"),
            _ => {}
        }
        for (k, name) in [(36, "text-indent"), (48, "margin-left"), (47, "margin-top"), (49, "margin-bottom")] {
            if let Some(x) = ems(self.prop(n, k)).filter(|x| *x > 0.0 && *x < 40.0) {
                css.push_str(&format!("{name}:{x:.2}em;"));
            }
        }
        if level.is_none() && sym(get(self.prop(n, 16).unwrap_or(&V::Bool(false)), 306)) != Some(319) {
            if let Some(x) = ems(self.prop(n, 16)).filter(|x| (0.3..6.0).contains(x) && (*x - 1.0).abs() > 0.02) {
                css.push_str(&format!("font-size:{x:.2}em;"));
            }
        }
        let style = if css.is_empty() { String::new() } else { format!(" style=\"{css}\"") };
        let body = self.content(n);
        let ordered = matches!(sym(self.prop(n, 100)), Some(343..=348 | 736..=760)) && sym(self.prop(n, 100)) != Some(349);
        let mut mono = false;
        let tag = match kind {
            276 if ordered => "ol".to_string(),
            276 => "ul".into(),
            277 => "li".into(),
            278 => "table".into(),
            151 => "thead".into(),
            454 => "tbody".into(),
            455 => "tfoot".into(),
            279 => "tr".into(),
            _ if inline => "span".into(),
            _ if level.is_some() => format!("h{}", level.unwrap()),
            _ if body.is_some() => {
                mono = body.as_deref().is_some_and(|b| b.contains('\n')) && text(self.prop(n, 11)).is_some_and(|f| f.contains("mono"));
                if mono { "pre".into() } else { "p".into() }
            }
            _ => "div".into(),
        };
        out.push_str(&format!("<{tag}{id}{style}>"));
        if kind == 279 {
            for k in kids {
                let t = if head { "th" } else { "td" };
                let right = match sym(self.prop(k, 34)) {
                    Some(61) => " align=\"right\"",
                    Some(320) => " align=\"center\"",
                    _ => "",
                };
                out.push_str(&format!("<{t}{right}>"));
                self.node(k, depth + 1, false, head, out);
                out.push_str(&format!("</{t}>"));
            }
        } else {
            let (a, b) = if mono { Default::default() } else { self.looks(n, bold) };
            out.push_str(&a);
            if let Some(s) = body {
                if mono {
                    let mut t = String::new();
                    esc(&s.replace('\n', "\u{1}"), &mut t);
                    out.push_str(&t.replace('\u{1}', "\n"));
                } else {
                    self.runs(&s, n, bold, out);
                }
            }
            // text and small pictures in one line are given as a list with bare strings in it
            let mixed = kids.iter().any(|k| text(Some(k)).is_some());
            children(out, inline || mixed, head || kind == 151);
            out.push_str(&b);
        }
        out.push_str(&format!("</{tag}>\n"));
    }
}

fn contents(b: &Book, entries: &[V], level: usize, out: &mut String) {
    for e in entries {
        let e = match sym(Some(e)) {
            Some(s) => match b.frag(393, Some(s)) {
                Some(f) => f,
                None => continue,
            },
            None => e,
        };
        let label = get(e, 241).and_then(|r| text(get(r, 244))).unwrap_or("").replace(['\t', '\n'], " ");
        if let Some(at) = get(e, 246).and_then(|p| int(get(p, 155))) {
            if !label.trim().is_empty() {
                out.push_str(&format!("{level}\t{}\t#e{at}\n", label.trim()));
            }
        }
        if level < 8 {
            contents(b, list(get(e, 247)), level + 1, out);
        }
    }
}

/// The data of a fragment, after its header.
fn entity<'a>(c: &'a KfxContainer, e: &KfxIndexEntry) -> Option<&'a [u8]> {
    let p = c.entry_payload(e).filter(|p| p.len() >= 10 && &p[..4] == b"ENTY")?;
    p.get(u32::from_le_bytes(p[6..10].try_into().ok()?) as usize..)
}

pub fn read(data: &[u8]) -> Out {
    let bad = |e: String| if e.contains("DRM") { format!("locked:{e}") } else { format!("damaged:{e}") };
    let c = KfxContainer::parse(data).map_err(|e| bad(e.to_string()))?;
    let at = |i: usize| data.get(i..i + 4).map(|b| u32::from_le_bytes(b.try_into().unwrap()) as usize).unwrap_or(0);
    let part = |o: usize, l: usize| o.checked_add(l).and_then(|e| data.get(o..e)).and_then(|d| decode_stream(d).ok()).unwrap_or_default();
    let info = part(at(10), at(14));
    let info = info.first().ok_or("damaged:container")?;
    if !matches!(get(info, 411), None | Some(V::Int(0))) {
        return Err("locked:KFX".into());
    }
    // the book's own names are numbered after the shared ones
    let own = |k| int(get(info, k)).and_then(|v| usize::try_from(v).ok()).unwrap_or(0);
    let shared: i64 = part(own(415), own(416)).first().map(|t| list(get(t, 6)).iter().filter_map(|i| int(get(i, 8))).sum()).unwrap_or(0);
    // writers disagree on whether the shared count includes Ion's own nine names, so
    // take the numbering under which the pictures' names are found
    let places: Vec<&str> = c.index_entries.iter().filter(|e| e.type_id == 164).filter_map(|e| entity(&c, e)).filter_map(|p| decode_stream(p).ok()?.into_iter().next()).filter_map(|v| text(get(&v, 165)).and_then(|l| c.doc_symbols.iter().find(|s| *s == l)).map(String::as_str)).collect();
    let media: Vec<u64> = c.index_entries.iter().filter(|e| e.type_id == 417).map(|e| e.entity_id as u64).collect();
    let named = |base: u64, id: u64| id.checked_sub(base).and_then(|i| c.doc_symbols.get(i as usize));
    let shared = shared.max(0) as u64;
    let base = [shared + 10, shared + 1, 852].into_iter().max_by_key(|b| media.iter().filter(|m| named(*b, **m).is_some_and(|n| places.contains(&n.as_str()))).count() * 4 + usize::from(*b == shared + 10)).unwrap();
    let name = |id: u64| named(base, id).cloned().unwrap_or_default();

    let mut b = Book::default();
    let mut raw: HashMap<String, &[u8]> = HashMap::new();
    for e in &c.index_entries {
        let Some(p) = entity(&c, e) else { continue };
        if e.type_id == 417 {
            raw.insert(name(e.entity_id as u64), p);
        } else if let Some(v) = decode_stream(p).ok().and_then(|v| v.into_iter().next()) {
            b.frags.insert((e.type_id, e.entity_id as u64), v);
        }
    }
    let mut out = Vec::new();
    let mut cover = None;
    for ((k, id), v) in &b.frags {
        if *k != 164 {
            continue;
        }
        let Some(d) = text(get(v, 165)).and_then(|l| raw.get(l)) else { continue };
        let ext = match d {
            [0xFF, 0xD8, ..] => "jpg",
            [0x89, b'P', ..] => "png",
            [b'G', b'I', b'F', ..] => "gif",
            _ => continue, // JPEG XR, PDF pages: no decoder
        };
        let f = format!("r{id}.{ext}");
        put(&mut out, &f, d);
        b.pics.insert(*id, f);
    }
    for g in list(b.frag(490, Some(348)).and_then(|m| get(m, 491))) {
        if text(get(g, 495)) != Some("kindle_title_metadata") {
            continue;
        }
        let mut authors = vec![];
        for m in list(get(g, 258)) {
            let v = text(get(m, 307)).unwrap_or("");
            match text(get(m, 492)) {
                Some("title") => put(&mut out, "title", v.as_bytes()),
                Some("author") => authors.push(v),
                Some("cover_image") => cover = b.pics.iter().find(|(id, _)| name(**id) == v).map(|(_, f)| f.clone()),
                _ => {}
            }
        }
        put(&mut out, "author", authors.join(", ").as_bytes());
    }
    if let Some(f) = &cover {
        put(&mut out, "cover", f.as_bytes());
    }

    let order = |k| b.frag(k, Some(348)).map(|d| list(get(d, 169)).iter().flat_map(|o| list(get(o, 170))).filter_map(|s| sym(Some(s))).collect::<Vec<_>>());
    let mut sections = order(538).filter(|l| !l.is_empty()).or_else(|| order(258)).unwrap_or_default();
    if sections.is_empty() {
        sections = b.frags.keys().filter(|k| k.0 == 260).map(|k| k.1).collect();
        sections.sort();
    }
    let mut pages = 0;
    for s in sections {
        let Some(f) = b.frag(260, Some(s)) else { continue };
        let mut h = String::new();
        for t in list(get(f, 141)) {
            b.node(t, 0, false, false, &mut h);
        }
        put(&mut out, &format!("page/{pages:05}"), h.as_bytes());
        pages += 1;
    }
    if pages == 0 {
        // the encrypted parts of a protected book can't be told from noise
        return Err("locked:no readable pages".into());
    }
    let mut toc = String::new();
    for o in list(b.frag(389, Some(348))) {
        for n in list(get(o, 392)) {
            let n = sym(Some(n)).and_then(|s| b.frag(391, Some(s))).unwrap_or(n);
            if sym(get(n, 235)) == Some(212) {
                contents(&b, list(get(n, 247)), 0, &mut toc);
            }
        }
    }
    put(&mut out, "toc", toc.as_bytes());
    Ok(out)
}
