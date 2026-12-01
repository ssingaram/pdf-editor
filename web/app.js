{
const $ = s => document.querySelector(s);
const L = window.pdfjsLib, PL = window.PDFLib;
L.GlobalWorkerOptions.workerSrc = URL.createObjectURL(new Blob([document.getElementById('pdfw').textContent], {type: 'text/javascript'}));

/* ---------- state ---------- */
const S = {sources: [], pages: [], forms: {}, dirty: {}, images: {}, tool: 'select', zoom: 1, sel: null, editing: null,
  psel: new Set(), cur: null, ocrData: {}, docFonts: {}, name: 'document', changed: false, pending: null,
  props: {color: '#d6342c', hl: '#ffd400', size: 14, width: 2, font: 'sans', bold: false, italic: false}};
let nid = 1; const uid = () => nid++;
let hist = [], hi = -1;
const snap = () => JSON.stringify({pages: S.pages, forms: S.forms, dirty: S.dirty});
function commit() { hist = hist.slice(0, hi + 1); hist.push(snap()); if (hist.length > 100) hist.shift(); hi = hist.length - 1; S.changed = true; updUndo(); }
function resetHist() { hist = [snap()]; hi = 0; updUndo(); }
function restore(i) {
  hi = i; const o = JSON.parse(hist[i]); S.pages = o.pages; S.forms = o.forms; S.dirty = o.dirty;
  S.sel = null; S.editing = null; layout(); updUndo(); props();
}
function updUndo() { $('#bUndo').disabled = hi <= 0; $('#bRedo').disabled = hi >= hist.length - 1; $('#bSave').disabled = !S.pages.length; $('#bOcr').disabled = !S.pages.length; }
const find = id => S.pages.find(p => p.id === id);
const esc = s => String(s).replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));
const FAM = {sans: "Helvetica,Arial,sans-serif", serif: "'Times New Roman',Times,serif", mono: "'Courier New',Courier,monospace"};
const SPW = {sans: .278, serif: .25, mono: .6};
const FNAME = {sans: 'Helvetica', serif: 'Times', mono: 'Courier'};
const STDN = {sans: ['Helvetica', 'HelveticaBold', 'HelveticaOblique', 'HelveticaBoldOblique'], serif: ['TimesRoman', 'TimesRomanBold', 'TimesRomanItalic', 'TimesRomanBoldItalic'], mono: ['Courier', 'CourierBold', 'CourierOblique', 'CourierBoldOblique']};
const stdName = (fam, b, i) => PL.StandardFonts[STDN[fam || 'sans'][(b ? 1 : 0) + (i ? 2 : 0)]];
let STDP = null;
function stdMetrics() { if (!STDP) STDP = (async () => { const d = await PL.PDFDocument.create(), o = {}; for (const f in STDN) for (let k = 0; k < 4; k++) o[f + k] = await d.embedFont(stdName(f, k & 1, k & 2)); return o; })(); return STDP; }
const famOf = a => a.font === 'doc' ? (a.fam || 'sans') : (a.font || 'sans');
const usesDoc = a => a.font === 'doc' && !a.fallback && a.doc && S.docFonts[a.doc] && S.docFonts[a.doc].fk;
const cssFam = a => usesDoc(a) ? `'${S.docFonts[a.doc].css}',${FAM[famOf(a)]}` : FAM[famOf(a)];
const ascC = {};
function ascOf(fam) {
  if (ascC[fam]) return ascC[fam];
  const d = document.createElement('div'); d.style.cssText = 'position:absolute;left:-9999px;top:0;visibility:hidden;font-size:100px;line-height:1.2;white-space:pre;padding:0'; d.style.fontFamily = fam;
  d.innerHTML = 'Hg<span style="display:inline-block;width:0;height:0"></span>'; document.body.appendChild(d); const v = d.lastChild.offsetTop / 100; d.remove();
  return v > .3 && v < 1.5 ? (ascC[fam] = v) : .94;
}
function textStyle(a, P, z) {
  const ud = usesDoc(a), fam = cssFam(a), [x, y] = P(a.bl), sq = ud ? 1 : (a.ssq || 1);
  const lh = a.lh || 1.2;
  let s = `left:${x}px;top:${y - (ascOf(fam) + (lh - 1.2) / 2) * a.size * z}px;font-size:${a.size * z}px;line-height:${lh};color:${a.color};font-family:${fam};font-weight:${ud ? 400 : a.bold ? 700 : 400};font-style:${!ud && a.italic ? 'italic' : 'normal'};`;
  if (ud && a.dls) s += `letter-spacing:${a.dls * z}px;`;
  if (ud && a.dsp != null) s += `word-spacing:${(a.dsp - SPW[famOf(a)] * a.size - (a.dls || 0)) * z}px;`;
  if (sq !== 1) s += `transform:scaleX(${sq});transform-origin:0 0;`;
  return s.replace(/"/g, "'");
}
function missingChars(a) {
  const f = a.doc && S.docFonts[a.doc]; if (!f || !f.fk) return ['all'];
  const m = new Set(); for (const ch of a.text) { if (ch === ' ' || ch === '\n' || ch === '\t') continue; if (!f.fk.hasGlyphForCodePoint(ch.codePointAt(0))) m.add(ch); } return [...m];
}
function regFont(pg, fn) {
  const k = pg.src + '|' + fn; if (S.docFonts[k]) return k;
  let f = null; try { f = info(pg).proxy.commonObjs.get(fn); } catch (e) { return null; }
  if (!f) return null;
  const name = String(f.name || '').replace(/^[A-Z]{6}\+/, '').replace(/-\d{3,}$/, '');
  let fk = null; if (f.data && !f.missingFile && !f.isType3Font) { try { fk = fontkit.create(f.data); if (!fk.numGlyphs) fk = null; } catch (e) { fk = null; } }
  let fam = /courier|mono|consol/i.test(name) ? 'mono' : (/times|roman|serif|georgia|garamond|cambria|minion|book|palatino/i.test(name) && !/sans/i.test(name)) ? 'serif' : 'sans';
  S.docFonts[k] = {name: name || 'Embedded font', css: f.loadedName, data: fk ? f.data : null, fk, fam,
    bold: /bold|black|heavy|semibold|demi/i.test(name) || !!f.bold || !!f.black, italic: /italic|oblique/i.test(name) || !!f.italic};
  return k;
}

/* ---------- ui helpers ---------- */
let tt;
function toast(m, ms = 2600) { const t = $('#toast'); t.textContent = m; t.classList.add('on'); clearTimeout(tt); tt = setTimeout(() => t.classList.remove('on'), ms); }
function busy(m) { $('#busy').hidden = !m; if (m) $('#busyt').textContent = m; }
function dialog(title, body, ok = 'OK') {
  return new Promise(res => {
    const d = $('#dlg'); $('#dlgt').textContent = title; $('#dlgb').innerHTML = body; $('#dlgok').textContent = ok;
    d.returnValue = ''; d.showModal();
    const f = d.querySelector('input[type=text],input[type=password],input[type=number]'); if (f) setTimeout(() => f.focus(), 30);
    d.addEventListener('close', () => res(d.returnValue === 'ok' ? $('#dlgf') : null), {once: true});
  });
}

/* ---------- geometry ---------- */
const info = pg => pg.blank ? {view: [0, 0, pg.blank[0], pg.blank[1]], rot: 0} : S.sources[pg.src].info[pg.idx];
const totRot = pg => (((info(pg).rot + pg.rot) % 360) + 360) % 360;
class VP {
  constructor(vb, scale, rot) {
    const cx = (vb[2] + vb[0]) / 2, cy = (vb[3] + vb[1]) / 2; let A, B, C, D;
    switch (rot) { case 180: A = -1; B = 0; C = 0; D = 1; break; case 90: A = 0; B = 1; C = 1; D = 0; break; case 270: A = 0; B = -1; C = -1; D = 0; break; default: A = 1; B = 0; C = 0; D = -1; }
    let ox, oy;
    if (A === 0) { ox = Math.abs(cy - vb[1]) * scale; oy = Math.abs(cx - vb[0]) * scale; this.width = (vb[3] - vb[1]) * scale; this.height = (vb[2] - vb[0]) * scale; }
    else { ox = Math.abs(cx - vb[0]) * scale; oy = Math.abs(cy - vb[1]) * scale; this.width = (vb[2] - vb[0]) * scale; this.height = (vb[3] - vb[1]) * scale; }
    this.transform = [A * scale, B * scale, C * scale, D * scale, ox - A * scale * cx - C * scale * cy, oy - B * scale * cx - D * scale * cy];
  }
  convertToViewportPoint(x, y) { const m = this.transform; return [x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5]]; }
  convertToPdfPoint(x, y) { const m = this.transform, d = m[0] * m[3] - m[1] * m[2]; return [((x - m[4]) * m[3] - (y - m[5]) * m[2]) / d, (-(x - m[4]) * m[1] + (y - m[5]) * m[0]) / d]; }
  convertToViewportRectangle(r) { const a = this.convertToViewportPoint(r[0], r[1]), b = this.convertToViewportPoint(r[2], r[3]); return [a[0], a[1], b[0], b[1]]; }
}
const vpOf = (pg, scale) => new VP(info(pg).view, scale, totRot(pg));
const rvp = (pg, scale) => info(pg).proxy.getViewport({scale, rotation: totRot(pg)});

/* ---------- loading ---------- */
async function addSource(bytes, name) {
  const task = L.getDocument({data: bytes.slice(0), isEvalSupported: false, fontExtraProperties: true});
  task.onPassword = (cb, r) => dialog(r === 2 ? 'Wrong password — try again' : 'This PDF is password-protected',
    '<input type="password" name="pw" autocomplete="off" aria-label="Password">', 'Unlock')
    .then(f => f ? cb(f.pw.value) : task.destroy());
  const pdf = await task.promise;
  const src = {name, bytes, pdf, info: [], text: [], ann: []};
  for (let i = 1; i <= pdf.numPages; i++) { const p = await pdf.getPage(i); src.info.push({view: p.view, rot: p.rotate, proxy: p}); }
  S.sources.push(src); return S.sources.length - 1;
}
async function readFile(f) { return new Uint8Array(await f.arrayBuffer()); }
async function openFile(f) {
  if (!f) return;
  if (S.changed && S.pages.length) { const ok = await dialog('Open another file?', '<p class="small" style="margin:0">Unsaved changes to the current document will be lost.</p>', 'Open'); if (!ok) return; }
  busy('Opening ' + f.name + '…');
  try {
    const b = await readFile(f);
    S.sources = []; S.pages = []; S.forms = {}; S.dirty = {}; S.ocrData = {}; S.docFonts = {}; S.psel.clear(); S.sel = null; cache.forEach(c => c.el.remove()); cache.clear(); tcache.forEach(c => c.el.remove()); tcache.clear();
    const si = await addSource(b, f.name);
    S.name = f.name.replace(/\.pdf$/i, '');
    try { document.title = f.name + ' — PDF Editor'; } catch (e) {}
    S.pages = S.sources[si].info.map((_, i) => ({id: uid(), src: si, idx: i, rot: 0, annots: []}));
    S.changed = false; fitWidth(); layout(); resetHist();
    if (innerWidth > 700) $('#side').hidden = false;
    $('#main').scrollTop = 0;
  } catch (e) { console.error(e); toast('Could not open this file: ' + (e.message || e)); }
  busy();
}
async function mergeFiles(files) {
  if (!files.length) return;
  busy('Adding pages…');
  try {
    let at = S.psel.size ? insertPos() : S.pages.length;
    for (const f of files) {
      const si = await addSource(await readFile(f), f.name);
      const np = S.sources[si].info.map((_, i) => ({id: uid(), src: si, idx: i, rot: 0, annots: []}));
      S.pages.splice(at, 0, ...np); at += np.length;
    }
    if (!S.pages.length) S.name = files[0].name.replace(/\.pdf$/i, '');
    commit(); layout(); toast('Pages added');
  } catch (e) { console.error(e); toast('Could not add: ' + (e.message || e)); }
  busy();
}
function insertPos() {
  const ids = selIds(); if (!ids.length) return S.pages.length;
  return Math.max(...ids.map(id => S.pages.findIndex(p => p.id === id))) + 1;
}
function newBlank() {
  S.sources = S.sources || []; S.pages = [{id: uid(), blank: [595.28, 841.89], rot: 0, annots: []}];
  S.name = 'untitled'; S.changed = false; fitWidth(); layout(); resetHist(); if (innerWidth > 700) $('#side').hidden = false;
}

/* ---------- page view ---------- */
const view = $('#view'), main = $('#main');
const cache = new Map();
const io = new IntersectionObserver(es => { for (const e of es) if (e.isIntersecting) { const id = +e.target.dataset.id; const c = cache.get(id), pg = find(id); if (c && pg) render(pg, c); } }, {root: main, rootMargin: '600px 0px'});
function mkPage(pg) {
  const el = document.createElement('div'); el.className = 'pg'; el.dataset.id = pg.id;
  el.innerHTML = '<div class="ov"><svg xmlns="http://www.w3.org/2000/svg"></svg><div class="ann"></div><div class="frm"></div><div class="tl"></div></div>';
  const c = {el, cv: null, ov: el.firstChild, key: '', rendered: false};
  c.svg = c.ov.children[0]; c.ann = c.ov.children[1]; c.frm = c.ov.children[2]; c.tl = c.ov.children[3];
  const id = pg.id;
  c.ov.addEventListener('pointerdown', e => onDown(e, id));
  c.ov.addEventListener('dblclick', e => onDbl(e, id));
  cache.set(pg.id, c); io.observe(el); return c;
}
function layout() {
  const keep = new Set(S.pages.map(p => p.id));
  for (const [id, c] of cache) if (!keep.has(id)) { io.unobserve(c.el); c.el.remove(); cache.delete(id); }
  let prev = null;
  for (const pg of S.pages) {
    const c = cache.get(pg.id) || mkPage(pg);
    const key = (pg.blank ? 'b' + pg.blank : pg.src + ':' + pg.idx) + ':' + totRot(pg) + ':' + S.zoom;
    if (c.key !== key) {
      const vp = vpOf(pg, S.zoom); c.el.style.width = Math.floor(vp.width) + 'px'; c.el.style.height = Math.floor(vp.height) + 'px';
      c.key = key; c.rendered = false; c.vp = vp;
      io.unobserve(c.el); io.observe(c.el);
    }
    if (prev ? prev.nextSibling !== c.el : view.firstChild !== c.el) view.insertBefore(c.el, prev ? prev.nextSibling : view.firstChild);
    prev = c.el;
    drawOv(pg); drawForms(pg, c); if (S.tool === 'edittext' && c.rendered) buildTL(pg, c);
  }
  $('#empty').hidden = S.pages.length > 0; $('#pager').hidden = !S.pages.length;
  $('#zoomfab').hidden = !S.pages.length; $('#zf').textContent = Math.round(S.zoom * 100) + '%';
  $('#zl').textContent = Math.round(S.zoom * 100) + '%';
  thumbs(); updPager(); updUndo();
}
async function render(pg, c) {
  if (c.rendered || c.busy) return;
  c.busy = true; const key = c.key;
  try {
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    let sc = S.zoom * dpr, vp = vpOf(pg, sc);
    if (vp.width * vp.height > 14e6) { sc *= Math.sqrt(14e6 / (vp.width * vp.height)); vp = vpOf(pg, sc); }
    if (!pg.blank) vp = rvp(pg, sc);
    const cv = document.createElement('canvas'); cv.width = Math.floor(vp.width); cv.height = Math.floor(vp.height);
    const ctx = cv.getContext('2d', {willReadFrequently: true});
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, cv.width, cv.height);
    if (!pg.blank) await info(pg).proxy.render({canvasContext: ctx, viewport: vp, annotationMode: L.AnnotationMode.ENABLE_FORMS}).promise;
    if (c.key === key) {
      if (c.cv) c.cv.remove(); c.el.insertBefore(cv, c.ov); c.cv = cv; c.px = sc; c.rendered = true;
      if (S.tool === 'edittext') buildTL(pg, c);
    }
  } catch (e) { console.warn('render', e); }
  c.busy = false;
  if (c.key !== key) render(find(+c.el.dataset.id) || pg, c);
}

/* ---------- overlay ---------- */
function drawOv(pg) {
  const c = cache.get(pg.id); if (!c) return;
  const vp = vpOf(pg, S.zoom), z = S.zoom, P = p => vp.convertToViewportPoint(p[0], p[1]);
  let sv = '', ht = '';
  for (const a of pg.annots) {
    const s = S.sel && S.sel.id === a.id ? ' sel' : '';
    if (a.type === 'rect' || a.type === 'hl' || a.type === 'wo') {
      const [x1, y1] = P(a.a), [x2, y2] = P(a.b), x = Math.min(x1, x2), y = Math.min(y1, y2), w = Math.abs(x2 - x1), h = Math.abs(y2 - y1);
      if (a.type === 'rect') sv += `<rect data-id="${a.id}" class="an${s}" x="${x}" y="${y}" width="${w}" height="${h}" fill="none" stroke="${esc(a.color)}" stroke-width="${a.w * z}" style="pointer-events:stroke"/>`;
      else sv += `<rect data-id="${a.id}" class="an${s}" x="${x}" y="${y}" width="${w}" height="${h}" fill="${esc(a.color)}" ${a.type === 'hl' ? 'fill-opacity=".4"' : ''}/>`;
    } else if (a.type === 'osel') {
      const [x1, y1] = P(a.a), [x2, y2] = P(a.b);
      sv += `<rect x="${Math.min(x1, x2)}" y="${Math.min(y1, y2)}" width="${Math.abs(x2 - x1)}" height="${Math.abs(y2 - y1)}" fill="rgba(214,52,44,.08)" stroke="#d6342c" stroke-width="1.5" stroke-dasharray="6 4"/>`;
    } else if (a.type === 'line') {
      const [x1, y1] = P(a.a), [x2, y2] = P(a.b);
      sv += `<g data-id="${a.id}" class="an${s}"><line x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}" stroke="${esc(a.color)}" stroke-width="${a.w * z}" stroke-linecap="round"/><line x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}" stroke="transparent" stroke-width="${Math.max(16, a.w * z)}" style="pointer-events:stroke"/></g>`;
    } else if (a.type === 'ink') {
      const pts = a.pts.map(p => P(p).map(n => n.toFixed(1)).join(',')).join(' ');
      sv += `<g data-id="${a.id}" class="an${s}"><polyline points="${pts}" fill="none" stroke="${esc(a.color)}" stroke-width="${a.w * z}" stroke-linecap="round" stroke-linejoin="round"/><polyline points="${pts}" fill="none" stroke="transparent" stroke-width="${Math.max(16, a.w * z)}" style="pointer-events:stroke"/></g>`;
    } else if (a.type === 'text') {
      const ed = S.editing === a.id;
      ht += `<div data-id="${a.id}" class="an tx${s}" ${ed ? 'contenteditable="true" spellcheck="false"' : ''} style="${esc(textStyle(a, P, z))}">${esc(a.text)}</div>`;
    } else if (a.type === 'img') {
      const [cx, cy] = P(a.c), w = a.w * z, h = a.h * z;
      ht += `<img data-id="${a.id}" class="an im${s}" alt="" draggable="false" src="${S.images[a.src]}" style="left:${cx - w / 2}px;top:${cy - h / 2}px;width:${w}px;height:${h}px">`;
      if (s) ht += `<div class="hd" data-h="${a.id}" style="left:${cx + w / 2}px;top:${cy + h / 2}px"></div>`;
    }
  }
  c.svg.innerHTML = sv; c.ann.innerHTML = ht;
  if (S.sel && S.sel.pid === pg.id) {
    const el = c.svg.querySelector(`[data-id="${S.sel.id}"]`);
    if (el) { const b = el.getBBox(); c.svg.insertAdjacentHTML('beforeend', `<rect class="selbox" x="${b.x - 4}" y="${b.y - 4}" width="${b.width + 8}" height="${b.height + 8}"/>`); }
  }
  if (S.editing) {
    const el = c.ann.querySelector(`[data-id="${S.editing}"]`);
    if (el) {
      el.addEventListener('blur', () => { if (el.isConnected && !S.keepEdit) endEdit(pg.id, S.editing); }, {once: true});
      el.addEventListener('input', () => { const a = pg.annots.find(x => x.id === +el.dataset.id); if (a) a.text = el.innerText.replace(/\n$/, ''); });
      el.addEventListener('keydown', e => { if (e.key === 'Escape') el.blur(); if ((e.ctrlKey || e.metaKey) && ['=', '+', '-', '0'].includes(e.key)) return; e.stopPropagation(); });
      requestAnimationFrame(() => {
        el.focus(); const r = document.createRange(); r.selectNodeContents(el);
        const t = el.firstChild;
        if (S.caret != null && t && t.nodeType === 3 && S.caret <= t.length) { r.setStart(t, S.caret); r.collapse(true); }
        else if (!S.selAll) r.collapse(false);
        S.selAll = false; S.caret = null; S.keepEdit = false;
        const s = getSelection(); s.removeAllRanges(); s.addRange(r);
      });
    }
  }
}
function endEdit(pid, id) {
  const pg = find(pid); if (!pg || S.editing !== id) return;
  const a = pg.annots.find(x => x.id === id); S.editing = null;
  if (a && a.font === 'doc' && a.text.trim()) {
    const miss = missingChars(a), was = !!a.fallback; a.fallback = miss.length > 0;
    if (a.fallback && !was) toast(`The PDF’s font “${S.docFonts[a.doc] ? S.docFonts[a.doc].name : ''}” doesn’t contain ${miss.slice(0, 8).join(' ')} — this line now uses ${FNAME[famOf(a)]}, sized to match`, 6500);
    if (!a.fallback && was) toast('Back to the document’s own font');
  }
  if (a && !a.text.trim()) { pg.annots = pg.annots.filter(x => x !== a && x.id !== a.link); if (S.sel && S.sel.id === id) S.sel = null; }
  drawOv(pg); commit(); props();
}

/* ---------- forms ---------- */
async function drawForms(pg, c) {
  c.frm.innerHTML = ''; if (pg.blank) return;
  const src = S.sources[pg.src];
  src.ann[pg.idx] = src.ann[pg.idx] || info(pg).proxy.getAnnotations().catch(() => []);
  const anns = await src.ann[pg.idx]; const key0 = c.key; if (c.key !== key0) return;
  const vp = vpOf(pg, S.zoom); c.frm.innerHTML = '';
  for (const a of anns) {
    if (a.subtype !== 'Widget' || !a.fieldName || a.pushButton || a.hidden) continue;
    const [x1, y1, x2, y2] = vp.convertToViewportRectangle(a.rect);
    const x = Math.min(x1, x2), y = Math.min(y1, y2), w = Math.abs(x2 - x1), h = Math.abs(y2 - y1);
    const k = pg.src + '|' + a.fieldName; let el;
    if (a.fieldType === 'Tx') {
      el = document.createElement(a.multiLine ? 'textarea' : 'input');
      el.value = S.forms[k] ?? a.fieldValue ?? '';
      el.style.fontSize = Math.max(9, Math.min(h * (a.multiLine ? .5 : .68), 15 * S.zoom)) + 'px';
      if (a.maxLen) el.maxLength = a.maxLen;
      el.oninput = () => { S.forms[k] = el.value; S.dirty[k] = 1; syncField(k, el); };
    } else if (a.fieldType === 'Btn' && a.checkBox) {
      el = document.createElement('input'); el.type = 'checkbox';
      el.checked = k in S.forms ? !!S.forms[k] : (a.fieldValue && a.fieldValue !== 'Off');
      el.oninput = () => { S.forms[k] = el.checked; S.dirty[k] = 1; };
    } else if (a.fieldType === 'Btn' && a.radioButton) {
      el = document.createElement('input'); el.type = 'radio'; el.name = 'r' + k;
      el.checked = (k in S.forms ? S.forms[k] : a.fieldValue) === a.buttonValue;
      el.oninput = () => { S.forms[k] = a.buttonValue; S.dirty[k] = 1; };
    } else if (a.fieldType === 'Ch') {
      el = document.createElement('select');
      el.innerHTML = (a.options || []).map(o => `<option value="${esc(o.exportValue)}">${esc(o.displayValue)}</option>`).join('');
      const v = k in S.forms ? S.forms[k] : (Array.isArray(a.fieldValue) ? a.fieldValue[0] : a.fieldValue); if (v != null) el.value = v;
      el.style.fontSize = Math.max(9, Math.min(h * .62, 15 * S.zoom)) + 'px';
      el.oninput = () => { S.forms[k] = el.value; S.dirty[k] = 1; };
    } else continue;
    el.dataset.k = k; if (a.readOnly) el.disabled = true;
    el.onchange = () => commit();
    Object.assign(el.style, {left: x + 'px', top: y + 'px', width: w + 'px', height: h + 'px'});
    el.title = a.alternativeText || a.fieldName;
    c.frm.appendChild(el);
  }
}
function syncField(k, src) { view.querySelectorAll('.frm [data-k]').forEach(e => { if (e !== src && e.dataset.k === k && 'value' in e && e.type !== 'radio' && e.type !== 'checkbox') e.value = src.value; }); }

/* ---------- existing text (edit text tool) ---------- */
async function textItems(pg) {
  if (pg.blank) return [];
  const nat = await nativeItems(pg); return nat.length ? nat : ocrItems(pg);
}
async function nativeItems(pg) {
  const src = S.sources[pg.src];
  src.text[pg.idx] = src.text[pg.idx] || info(pg).proxy.getTextContent();
  const tc = await src.text[pg.idx], vp = vpOf(pg, 1), raw = [];
  for (const it of tc.items) {
    if (!it.str) continue;
    const t = L.Util.transform(vp.transform, it.transform);
    if (Math.abs(t[1]) > .01 || Math.abs(t[2]) > .01 || t[0] <= 0) continue;
    const size = Math.abs(t[3]); if (size < 1) continue;
    const r = {x: t[4], by: t[5], w: it.width, size, str: it.str, fn: it.fontName, ls: 0};
    if (/^(\S ){2,}\S$/.test(it.str)) {
      r.str = it.str.replace(/ /g, '');
      const k = regFont(pg, it.fontName), fk = k && S.docFonts[k] && S.docFonts[k].fk, ch = [...r.str];
      const adv = fk ? ch.reduce((s, c) => s + fk.glyphForCodePoint(c.codePointAt(0)).advanceWidth, 0) * size / fk.unitsPerEm : r.w * .8;
      r.ls = Math.max(0, (r.w - adv) / ch.length);
    }
    raw.push(r);
  }
  /* group fragments into runs (same font, size and baseline, small gaps) */
  const runs = [];
  for (const r of raw) {
    const run = runs[runs.length - 1], last = run && run.p[run.p.length - 1];
    const gap = last ? r.x - (last.x + last.w) : 0;
    if (last && last.fn === r.fn && Math.abs(last.size - r.size) < .3 && Math.abs(last.by - r.by) < r.size * .15 && gap > -r.size * .3 && gap < r.size * 1.1) run.p.push(r);
    else runs.push({p: [r]});
  }
  const out = [];
  for (const run of runs) {
    const p = run.p, size = p[0].size, gaps = [];
    for (let i = 1; i < p.length; i++) gaps.push(p[i].x - (p[i - 1].x + p[i - 1].w));
    const pos = gaps.filter(g => g > .01).sort((x, y) => x - y), med = pos.length ? pos[Math.floor(pos.length / 2)] : 0;
    const spaced = p.length >= 4 && med > size * .03 && pos.length >= p.length * .5;
    const outLs = p.filter(q => q.ls > 0).map(q => q.ls).sort((x, y) => x - y), pieceLs = outLs.length ? outLs[Math.floor(outLs.length / 2)] : 0;
    const thr = spaced ? Math.max(size * .18, med * 1.6) : size * .18 + (p.some(q => q.ls) ? Math.max(...p.map(q => q.ls)) : 0);
    let str = p[0].str;
    for (let i = 1; i < p.length; i++) str += (gaps[i - 1] > thr && !/\s$/.test(str) && !/^\s/.test(p[i].str) ? ' ' : '') + p[i].str;
    const trail = str.length - str.replace(/\s+$/, '').length; str = str.replace(/\s+$/, ''); if (!str.trim()) continue;
    const lead = str.length - str.trimStart().length; str = str.trimStart();
    const end = p[p.length - 1], x = p[0].x, w = Math.max(end.x + end.w - x, size * .3);
    const st = tc.styles[p[0].fn] || {}, key = regFont(pg, p[0].fn), df = key && S.docFonts[key];
    const fam = df ? df.fam : st.fontFamily === 'serif' ? 'serif' : st.fontFamily === 'monospace' ? 'mono' : 'sans';
    out.push({x, by: p[0].by, w, size, y: p[0].by - size * .95, h: size * 1.2, str, fam, bold: df ? df.bold : false, italic: df ? df.italic : false, key, ls: pieceLs || (spaced ? med : 0), lead, trail});
  }
  return out;
}
async function buildTL(pg, c) {
  const items = await textItems(pg), z = S.zoom;
  c.items = items;
  c.tl.innerHTML = items.map((it, i) => `<div class="tb" data-i="${i}" title="Click to edit" style="left:${it.x * z}px;top:${it.y * z}px;width:${it.w * z}px;height:${it.h * z}px"></div>`).join('');
}
function hex(r, g, b) { return '#' + [r, g, b].map(v => v.toString(16).padStart(2, '0')).join(''); }
function sample(c, it) {
  if (!c.cv) return {bg: '#ffffff', fg: '#000000'};
  const s = c.px, x = Math.max(0, Math.floor(it.x * s) - 2), y = Math.max(0, Math.floor(it.y * s) - 2);
  const w = Math.min(c.cv.width - x, Math.ceil(it.w * s) + 4), h = Math.min(c.cv.height - y, Math.ceil(it.h * s) + 4);
  if (w < 2 || h < 2) return {bg: '#ffffff', fg: '#000000'};
  const d = c.cv.getContext('2d', {willReadFrequently: true}).getImageData(x, y, w, h).data, cnt = {};
  const px = (i, j) => { const o = (j * w + i) * 4; return [d[o], d[o + 1], d[o + 2]]; };
  for (let i = 0; i < w; i++) for (const j of [0, h - 1]) { const p = px(i, j), k = p.map(v => v >> 3 << 3).join(','); cnt[k] = (cnt[k] || 0) + 1; }
  for (let j = 0; j < h; j++) for (const i of [0, w - 1]) { const p = px(i, j), k = p.map(v => v >> 3 << 3).join(','); cnt[k] = (cnt[k] || 0) + 1; }
  const bg = Object.entries(cnt).sort((a, b) => b[1] - a[1])[0][0].split(',').map(Number).map(v => Math.min(255, v + 4));
  let best = 0, fg = [0, 0, 0];
  for (let j = 1; j < h - 1; j++) for (let i = 1; i < w - 1; i++) { const p = px(i, j), dd = Math.abs(p[0] - bg[0]) + Math.abs(p[1] - bg[1]) + Math.abs(p[2] - bg[2]); if (dd > best) { best = dd; fg = p; } }
  const near = bg.every(v => v > 246);
  return {bg: near ? '#ffffff' : hex(...bg), fg: best < 60 ? '#000000' : hex(...fg)};
}
async function editExisting(pg, c, i) {
  const it = c.items && c.items[i]; if (!it) return;
  const M = await stdMetrics(), vp1 = vpOf(pg, 1), col = sample(c, it), df = it.key && S.docFonts[it.key], size = +it.size.toFixed(2);
  const sf = M[it.fam + ((it.bold ? 1 : 0) + (it.italic ? 2 : 0))];
  const mstr = it.str + ' '.repeat(it.trail || 0);
  let safe = ''; for (const ch of mstr) { try { sf.encodeText(ch); safe += ch; } catch (e) { safe += 'x'; } }
  const sw = sf.widthOfTextAtSize(safe, size), ssq = sw > 0 ? Math.max(.7, Math.min(1.3, it.w / sw)) : 1;
  const t = {id: uid(), type: 'text', bl: vp1.convertToPdfPoint(it.x, it.by), text: it.str, size, color: col.fg, fam: it.fam, bold: it.bold, italic: it.italic, ssq, font: it.fam};
  if (df && df.fk) {
    t.doc = it.key; t.font = 'doc';
    if (missingChars(t).length) { t.fallback = true; }
    else {
      const fk = df.fk, u = size / fk.unitsPerEm, chars = [...it.str + ' '.repeat(it.trail || 0)], n = chars.length, sp = chars.filter(ch => ch === ' ').length;
      const hasSp = fk.hasGlyphForCodePoint(32), lsRun = it.ls || 0;
      const glyphW = chars.filter(ch => ch !== ' ').reduce((s, ch) => s + fk.glyphForCodePoint(ch.codePointAt(0)).advanceWidth * u, 0);
      if (hasSp) { const w = fk.layout(chars.join('')).advanceWidth * u; if (lsRun) t.dls = lsRun; else if (n > 1 && Math.abs(it.w / w - 1) > .02) t.dls = (it.w - w) / n; }
      else if (sp) { if (lsRun) t.dls = lsRun; t.dsp = Math.max(size * .1, Math.min(size * 1.2, (it.w - glyphW - (t.dls || 0) * (n - sp)) / sp)); }
      else if (lsRun) t.dls = lsRun; else if (n > 1 && Math.abs(it.w / glyphW - 1) > .02) t.dls = (it.w - glyphW) / n;
      if (t.dls) t.dls = Math.max(-size * .3, Math.min(size * .5, t.dls));
      if (t.dls) t.dls = +t.dls.toFixed(3); if (t.dsp) t.dsp = +t.dsp.toFixed(3);
    }
  }
  const wo = {id: uid(), type: 'wo', a: vp1.convertToPdfPoint(it.x - 1, it.y - 1), b: vp1.convertToPdfPoint(it.x + it.w + 1, it.y + it.h + 1), color: col.bg};
  t.link = wo.id;
  pg.annots.push(wo, t);
  c.tl.querySelector(`[data-i="${i}"]`)?.remove();
  S.sel = {pid: pg.id, id: t.id}; S.editing = t.id; S.selAll = true; drawOv(pg); props();
}

/* ---------- pointer interaction ---------- */
function local(e, c) { const r = c.ov.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; }
function onDown(e, id) {
  const pg = find(id), c = cache.get(id); if (!pg || !c || e.button > 0) return;
  if (S.pinch || (e.pointerType === 'touch' && !e.isPrimary)) return;
  if (e.target.closest('[contenteditable]')) return;
  if (e.target.closest('.frm') && S.tool === 'select') return;
  const vp = vpOf(pg, S.zoom), v = local(e, c), u = vp.convertToPdfPoint(...v), t = S.tool, P = S.props;
  if (S.editing) { document.activeElement && document.activeElement.blur(); if (t === 'text') { e.preventDefault(); return; } }
  const drag = (move, up) => {
    c.ov.setPointerCapture(e.pointerId);
    const mv = ev => { if (S.pinch) return; move(vp.convertToPdfPoint(...local(ev, c)), local(ev, c)); };
    const fin = ev => { c.ov.removeEventListener('pointermove', mv); c.ov.removeEventListener('pointerup', fin); c.ov.removeEventListener('pointercancel', fin); const wasDraft = S.draft; S.draft = null; if (S.pinch || (wasDraft === null && draftTool())) { drawOv(pg); return; } up && up(local(ev, c)); };
    const draftTool = () => ['hl', 'rect', 'wo', 'line', 'pen', 'ocr'].includes(t);
    c.ov.addEventListener('pointermove', mv); c.ov.addEventListener('pointerup', fin); c.ov.addEventListener('pointercancel', fin);
  };
  if (t === 'select') {
    const h = e.target.closest('[data-h]');
    const tg = h ? null : e.target.closest('[data-id]');
    if (h) {
      e.preventDefault(); const a = pg.annots.find(x => x.id === +h.dataset.h), o = {w: a.w, h: a.h}; let moved = false;
      drag((uu, vv) => { const nw = Math.max(8, o.w + (vv[0] - v[0]) / S.zoom * 2); a.w = nw; a.h = nw * o.h / o.w; moved = true; drawOv(pg); }, () => moved && commit());
      return;
    }
    if (tg) {
      e.preventDefault();
      const a = pg.annots.find(x => x.id === +tg.dataset.id); if (!a) return;
      const prevSel = S.sel; S.sel = {pid: id, id: a.id}; if (!prevSel || prevSel.id !== a.id) { redrawSelPages(prevSel, pg); props(); }
      const o = JSON.parse(JSON.stringify(a)); let moved = false;
      drag(uu => { const d = [uu[0] - u[0], uu[1] - u[1]]; if (!moved && Math.hypot(d[0], d[1]) * S.zoom < 3) return; moved = true; shift(a, o, d); drawOv(pg); }, () => moved && commit());
      return;
    }
    if (S.sel) { const p = S.sel; S.sel = null; redrawSelPages(p); props(); }
    return;
  }
  e.preventDefault();
  if (t === 'text') {
    const tg = e.target.closest('.tx');
    if (tg) { S.sel = {pid: id, id: +tg.dataset.id}; S.editing = +tg.dataset.id; drawOv(pg); props(); return; }
    const a = {id: uid(), type: 'text', bl: vp.convertToPdfPoint(v[0], v[1] + P.size * S.zoom * .35), text: '', size: P.size, color: P.color, font: P.font, bold: P.bold, italic: P.italic};
    pg.annots.push(a); S.sel = {pid: id, id: a.id}; S.editing = a.id; drawOv(pg); props(); return;
  }
  if (t === 'edittext') { const tb = e.target.closest('.tb'); if (tb) editExisting(pg, c, +tb.dataset.i); return; }
  if (t === 'hl' || t === 'rect' || t === 'wo' || t === 'line') {
    const a = {id: uid(), type: t, a: u, b: u, color: t === 'hl' ? P.hl : t === 'wo' ? '#ffffff' : P.color, w: P.width};
    pg.annots.push(a); S.draft = {pg, a};
    drag(uu => { a.b = uu; drawOv(pg); }, vv => { if (Math.hypot(vv[0] - v[0], vv[1] - v[1]) < 4) pg.annots.pop(); drawOv(pg); commit(); });
    return;
  }
  if (t === 'ocr') {
    const a = {id: uid(), type: 'osel', a: u, b: u}; pg.annots.push(a); S.draft = {pg, a};
    drag(uu => { a.b = uu; drawOv(pg); }, vv => {
      pg.annots = pg.annots.filter(x => x !== a); drawOv(pg);
      if (Math.abs(vv[0] - v[0]) < 6 || Math.abs(vv[1] - v[1]) < 6) return toast('Drag a box around the text');
      const s = S.zoom, x = Math.min(v[0], vv[0]) / s, y = Math.min(v[1], vv[1]) / s;
      ocrRegion(pg, {x, y, w: Math.abs(vv[0] - v[0]) / s, h: Math.abs(vv[1] - v[1]) / s});
    });
    return;
  }
  if (t === 'pen') {
    const a = {id: uid(), type: 'ink', pts: [u], color: P.color, w: P.width}; pg.annots.push(a); S.draft = {pg, a};
    let lastV = v;
    drag((uu, vv) => { if (Math.hypot(vv[0] - lastV[0], vv[1] - lastV[1]) < 1.5) return; lastV = vv; a.pts.push(uu.map(n => +n.toFixed(2))); drawOv(pg); },
      () => { if (a.pts.length < 2) a.pts.push([u[0] + .5, u[1] + .5]); drawOv(pg); commit(); });
    return;
  }
  if ((t === 'sign' || t === 'image') && S.pending) {
    const im = S.pending, w = Math.min(im.w, (vp.width / S.zoom) * .8), h = w * im.ratio;
    const a = {id: uid(), type: 'img', c: u, w, h, src: im.id}; pg.annots.push(a);
    S.sel = {pid: id, id: a.id}; commit(); setTool('select'); drawOv(pg); props();
    return;
  }
  if (t === 'sign' || t === 'image') toast(t === 'sign' ? 'Create a signature first' : 'Choose an image first');
}
function onDbl(e, id) {
  if (S.tool !== 'select') return; const tg = e.target.closest('.tx'); if (!tg) return;
  const pg = find(id); S.sel = {pid: id, id: +tg.dataset.id}; S.editing = +tg.dataset.id; drawOv(pg);
}
function redrawSelPages(prev, pg) { if (prev) { const p = find(prev.pid); if (p && p !== pg) drawOv(p); } if (pg) drawOv(pg); else if (S.sel) drawOv(find(S.sel.pid)); }
function shift(a, o, d) {
  for (const k of ['a', 'b', 'bl', 'c']) if (o[k]) a[k] = [o[k][0] + d[0], o[k][1] + d[1]];
  if (o.pts) a.pts = o.pts.map(p => [p[0] + d[0], p[1] + d[1]]);
}
function selAnnot() { if (!S.sel) return null; const pg = find(S.sel.pid); return pg && pg.annots.find(a => a.id === S.sel.id); }
function delSel() {
  const pg = S.sel && find(S.sel.pid), a = selAnnot(); if (!a) return;
  pg.annots = pg.annots.filter(x => x !== a && x.id !== a.link && x.link !== a.id);
  S.sel = null; S.editing = null; drawOv(pg); commit(); props();
}

/* ---------- tools & props ---------- */
const I = {
  select: 'M5 3l14 8-6.5 1.8L9.5 19z', edittext: 'M4 7V5h11v2M9.5 5v14M7 19h5M18 9v10M16 9h4M16 19h4',
  text: 'M5 5h14v3M5 5v3M12 5v14M9 19h6', hl: 'M9 11l-5 5v3h3l5-5M9 11l6-6 4 4-6 6zM14 21h7', pen: 'M3 17c3-4 5-8 8-8s0 8 3 8 4-6 7-8',
  rect: 'M4 6h16v12H4z', line: 'M5 19L19 5', wo: 'M8 20h12M5.5 15.5l9-11 5 4-9 11H8z', sign: 'M3 17c2 0 3-6 5-6s1 6 3 6 2-3 3-3 1 2 2 2M3 21h18',
  image: 'M4 5h16v14H4zM4 15l5-5 4 4 2-2 5 5M15.5 9h.01', ocr: 'M4 8V4h4M20 8V4h-4M4 16v4h4M20 16v4h-4M8 10h8M8 14h5'};
const TOOLS = [['select', 'Select & fill forms', 'V'], ['edittext', 'Edit existing text', 'E'], ['text', 'Add text', 'T'], ['hl', 'Highlight', 'H'], ['pen', 'Draw', 'D'], ['rect', 'Rectangle', 'R'], ['line', 'Line', 'L'], ['wo', 'Whiteout', 'W'], ['sign', 'Signature', 'S'], ['image', 'Image', 'I'], ['ocr', 'OCR an area', 'O']];
$('#tools').innerHTML = TOOLS.map(([k, n, s]) => `<button class="b" data-tool="${k}" title="${n} (${s})" aria-label="${n}" aria-pressed="${k === 'select'}"><svg viewBox="0 0 24 24"><path d="${I[k]}"/></svg></button>`).join('');
$('#tools').onclick = e => { const b = e.target.closest('[data-tool]'); if (b) pickTool(b.dataset.tool); };
function pickTool(k) {
  if (k === 'sign') return signDialog();
  if (k === 'image') return $('#fImg').click();
  setTool(k);
}
function setTool(k) {
  S.tool = k; view.dataset.tool = k;
  document.querySelectorAll('#tools [data-tool]').forEach(b => b.setAttribute('aria-pressed', b.dataset.tool === k));
  if (k !== 'select' && S.sel && !S.editing) { const p = S.sel; S.sel = null; redrawSelPages(p); }
  if (k === 'edittext') for (const pg of S.pages) { const c = cache.get(pg.id); if (c && c.rendered) buildTL(pg, c); }
  props();
}
const HINT = {select: 'Click an item to move it, or type into form fields', edittext: 'Click any line of text in the PDF to change it', text: 'Click where the text should go',
  hl: 'Drag over the area to highlight', pen: 'Draw freely on the page', rect: 'Drag to draw a box', line: 'Drag to draw a line', wo: 'Drag to cover content with white',
  sign: 'Click the page to place your signature', image: 'Click the page to place the image', ocr: 'Drag around the text you want to recognise'};
const SW = ['#17161a', '#d6342c', '#1f5fd6', '#14894a', '#ffffff'], HLS = ['#ffd400', '#7ee07e', '#7cc8ff', '#ff9ecf'];
function props() {
  const a = selAnnot(), t = a ? ({text: 'text', ink: 'pen', img: 'image'}[a.type] || a.type) : S.tool, P = S.props, el = $('#props');
  const col = a ? a.color : (t === 'hl' ? P.hl : P.color);
  let h = '';
  if (['text', 'pen', 'rect', 'line', 'hl', 'wo'].includes(t)) {
    const list = t === 'hl' ? HLS : SW;
    h += list.map(c => `<button class="sw" data-c="${c}" style="background:${c}" aria-label="Colour ${c}" aria-pressed="${col.toLowerCase() === c}"></button>`).join('');
    h += `<input type="color" id="pc" value="${esc(col)}" aria-label="Custom colour">`;
  }
  if (t === 'text') {
    h += `<label>Size <input type="number" id="ps" min="4" max="144" step="1" value="${Math.round(a ? a.size : P.size)}" style="width:64px;height:34px;border:1px solid var(--line);border-radius:8px;padding:0 6px;background:var(--bar)"></label>`;
    const cur = a ? a.font : P.font, dfn = a && a.doc && S.docFonts[a.doc];
    h += `<select id="pf" aria-label="Font">${dfn ? `<option value="doc" ${cur === 'doc' ? 'selected' : ''}>${esc(dfn.name)} (from PDF)</option>` : ''}${['sans', 'serif', 'mono'].map(f => `<option value="${f}" ${cur === f ? 'selected' : ''}>${FNAME[f]}</option>`).join('')}</select>`;
    const sty = a && usesDoc(a);
    h += `<button class="b" id="pb" aria-pressed="${a ? !!a.bold : P.bold}" title="${sty ? 'Bold comes from the document font' : 'Bold'}" ${sty ? 'disabled' : ''} style="font-weight:700;min-width:36px;height:36px">B</button>`;
    h += `<button class="b" id="pi" aria-pressed="${a ? !!a.italic : !!P.italic}" title="${sty ? 'Italic comes from the document font' : 'Italic'}" ${sty ? 'disabled' : ''} style="font-style:italic;font-family:Georgia,serif;min-width:36px;height:36px">I</button>`;
  }
  if (['pen', 'rect', 'line'].includes(t)) h += `<label>Width <input type="range" id="pw" min="0.5" max="12" step="0.5" value="${a ? a.w : P.width}"></label>`;
  if (a) h += `<button class="b" id="pdel" title="Delete (Del)"><svg viewBox="0 0 24 24"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3"/></svg><span class="lbl">Delete</span></button>`;
  if (t === 'sign' || t === 'image') h += `<button class="b" id="pnew">${t === 'sign' ? 'Change signature' : 'Choose another image'}</button>`;
  if (a && a.type === 'text' && a.font === 'doc') h += `<span class="hint" style="margin-left:0;color:${a.fallback ? 'var(--acc)' : 'inherit'}">${a.fallback ? 'Font lacks some characters — using ' + FNAME[famOf(a)] + ', width-matched' : 'Using the document’s own font'}</span>`;
  h += `<span class="hint">${a ? 'Drag to move' + (a.type === 'img' ? ', drag the dot to resize' : a.type === 'text' ? ', double-click to edit' : '') : HINT[S.tool] || ''}</span>`;
  el.classList.toggle('none', !h.includes('<button') && !h.includes('<input')); el.innerHTML = h;
}
$('#props').addEventListener('pointerdown', e => { if (S.editing && e.target.closest('button,select')) e.preventDefault(); });
$('#props').addEventListener('click', e => {
  const sw = e.target.closest('.sw'); if (sw) return setProp('color', sw.dataset.c, true);
  if (e.target.closest('#pb')) return setProp('bold', !(selAnnot() ? selAnnot().bold : S.props.bold), true);
  if (e.target.closest('#pi')) return setProp('italic', !(selAnnot() ? selAnnot().italic : S.props.italic), true);
  if (e.target.closest('#pdel')) return delSel();
  if (e.target.closest('#pnew')) return S.tool === 'sign' ? signDialog() : $('#fImg').click();
});
$('#props').addEventListener('input', e => {
  if (e.target.id === 'pc') setProp('color', e.target.value, false);
  if (e.target.id === 'pw') setProp('width', +e.target.value, false);
  if (e.target.id === 'ps' && +e.target.value >= 4) setProp('size', +e.target.value, false);
  if (e.target.id === 'pf') setProp('font', e.target.value, true);
});
$('#props').addEventListener('change', e => { if (['pc', 'pw', 'ps'].includes(e.target.id) && selAnnot()) commit(); });
function setProp(k, v, rerender) {
  const a = selAnnot();
  if (a) {
    const map = {color: 'color', width: 'w', size: 'size', font: 'font', bold: 'bold', italic: 'italic'};
    if (k === 'width' && !('w' in a)) return;
    a[map[k]] = v; const pg = find(S.sel.pid);
    if (k === 'font' && v === 'doc') a.fallback = missingChars(a).length > 0;
    if (k === 'font' && v !== 'doc' && a.type === 'text') a.ssq = a.fam === v ? a.ssq : 1;
    const ed = S.editing; if (ed) { const el = cache.get(pg.id).ann.querySelector(`[data-id="${ed}"]`); if (el) { const vp = vpOf(pg, S.zoom); el.setAttribute('style', textStyle(a, p => vp.convertToViewportPoint(p[0], p[1]), S.zoom)); } }
    else drawOv(pg);
    if (rerender) { if (!ed) commit(); props(); }
  } else {
    if (k === 'color' && S.tool === 'hl') S.props.hl = v; else S.props[k] = v;
    if (rerender) props();
  }
}

/* ---------- signature & images ---------- */
let sigs = []; try { sigs = JSON.parse(localStorage.getItem('pdfe.sigs') || '[]'); } catch (e) {}
function addImage(url, w, h, maxW) { const id = 'i' + uid(); S.images[id] = url; return {id, w: maxW, ratio: h / w}; }
async function signDialog() {
  const saved = sigs.length ? `<div class="small">Saved signatures — tap one to use it</div><div class="sigs">${sigs.map((s, i) => `<button type="button" data-sig="${i}"><img src="${s}" alt="Saved signature ${i + 1}"></button>`).join('')}</div>` : '';
  const f = dialog('Your signature', `${saved}<div class="small">Draw with your mouse, finger or pen</div><canvas id="pad"></canvas>
   <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center"><button type="button" class="b" id="padc" style="border:1px solid var(--line)">Clear</button>
   <label class="small"><input type="checkbox" id="padk" checked> Remember on this device</label></div>`, 'Use signature');
  const cv = $('#pad'), r = cv.getBoundingClientRect(), dpr = 2; cv.width = r.width * dpr; cv.height = r.height * dpr;
  const ctx = cv.getContext('2d'); ctx.scale(dpr, dpr); ctx.lineCap = ctx.lineJoin = 'round'; ctx.lineWidth = 2.4; ctx.strokeStyle = '#0b1a5c';
  let drawn = false, last = null;
  cv.onpointerdown = e => { cv.setPointerCapture(e.pointerId); last = [e.offsetX, e.offsetY]; ctx.beginPath(); ctx.arc(last[0], last[1], 1.1, 0, 7); ctx.fillStyle = ctx.strokeStyle; ctx.fill(); drawn = true; };
  cv.onpointermove = e => { if (!last) return; ctx.beginPath(); ctx.moveTo(...last); ctx.lineTo(e.offsetX, e.offsetY); ctx.stroke(); last = [e.offsetX, e.offsetY]; };
  cv.onpointerup = cv.onpointercancel = () => last = null;
  $('#padc').onclick = () => { ctx.clearRect(0, 0, cv.width, cv.height); drawn = false; };
  let picked = null;
  $('#dlgb').querySelectorAll('[data-sig]').forEach(b => b.onclick = () => { picked = sigs[+b.dataset.sig]; $('#dlg').close('ok'); });
  const res = await f; if (!res) return;
  let url = picked;
  if (!url) {
    if (!drawn) { toast('Nothing drawn'); return; }
    url = trim(cv);
    if ($('#padk') && $('#padk').checked) { sigs.unshift(url); sigs = sigs.slice(0, 4); try { localStorage.setItem('pdfe.sigs', JSON.stringify(sigs)); } catch (e) {} }
  }
  const img = await loadImg(url);
  S.pending = addImage(url, img.width, img.height, 150);
  setTool('sign'); toast('Click the page where you want to sign');
}
function trim(cv) {
  const ctx = cv.getContext('2d'), d = ctx.getImageData(0, 0, cv.width, cv.height).data; let x0 = cv.width, y0 = cv.height, x1 = 0, y1 = 0;
  for (let y = 0; y < cv.height; y++) for (let x = 0; x < cv.width; x++) if (d[(y * cv.width + x) * 4 + 3] > 10) { if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y; }
  const p = 6, w = x1 - x0 + 1 + p * 2, h = y1 - y0 + 1 + p * 2, o = document.createElement('canvas'); o.width = w; o.height = h;
  o.getContext('2d').drawImage(cv, x0 - p, y0 - p, w, h, 0, 0, w, h); return o.toDataURL('image/png');
}
const loadImg = src => new Promise((res, rej) => { const i = new Image(); i.onload = () => res(i); i.onerror = rej; i.src = src; });
$('#fImg').onchange = async e => {
  const f = e.target.files[0]; e.target.value = ''; if (!f) return;
  try {
    const url0 = URL.createObjectURL(f), img = await loadImg(url0); URL.revokeObjectURL(url0);
    const k = Math.min(1, 2000 / Math.max(img.width, img.height)), cv = document.createElement('canvas');
    cv.width = Math.round(img.width * k); cv.height = Math.round(img.height * k); cv.getContext('2d').drawImage(img, 0, 0, cv.width, cv.height);
    const jpg = /jpe?g/i.test(f.type);
    S.pending = addImage(cv.toDataURL(jpg ? 'image/jpeg' : 'image/png', .9), cv.width, cv.height, 200);
    setTool('image'); toast('Click the page to place the image');
  } catch (er) { toast('Could not read that image'); }
};

/* ---------- thumbnails & page tools ---------- */
const thumbsEl = $('#thumbs'), tcache = new Map();
const tio = new IntersectionObserver(es => { for (const e of es) if (e.isIntersecting) { const id = +e.target.dataset.id, pg = find(id), c = tcache.get(id); if (pg && c) renderThumb(pg, c); } }, {root: thumbsEl, rootMargin: '300px 0px'});
function thumbs() {
  const keep = new Set(S.pages.map(p => p.id));
  for (const [id, c] of tcache) if (!keep.has(id)) { tio.unobserve(c.el); c.el.remove(); tcache.delete(id); }
  S.pages.forEach((pg, i) => {
    let c = tcache.get(pg.id);
    if (!c) {
      const el = document.createElement('div'); el.className = 'th'; el.dataset.id = pg.id; el.draggable = true; el.tabIndex = 0;
      el.innerHTML = '<div class="ph"></div><div class="n"></div>'; c = {el, key: ''}; tcache.set(pg.id, c); tio.observe(el);
    }
    const key = (pg.blank ? 'b' + pg.blank : pg.src + ':' + pg.idx) + ':' + totRot(pg);
    const vp = vpOf(pg, 1), tw = 130, th = tw * vp.height / vp.width;
    if (c.key !== key) { c.key = key; c.done = false; const ph = c.el.firstChild; ph.style.width = tw + 'px'; ph.style.height = th + 'px'; tio.unobserve(c.el); tio.observe(c.el); }
    c.el.lastChild.textContent = i + 1;
    c.el.classList.toggle('on', S.psel.has(pg.id)); c.el.classList.toggle('cur', S.cur === pg.id);
    c.el.setAttribute('aria-label', 'Page ' + (i + 1));
    thumbsEl.appendChild(c.el);
  });
}
async function renderThumb(pg, c) {
  if (c.done || c.busy) return; c.busy = true; const key = c.key;
  try {
    const vp0 = vpOf(pg, 1), sc = 130 / vp0.width * 2, vp = pg.blank ? vpOf(pg, sc) : rvp(pg, sc);
    const cv = document.createElement('canvas'); cv.width = Math.floor(vp.width); cv.height = Math.floor(vp.height);
    cv.style.width = '130px'; cv.style.height = (130 * vp.height / vp.width) + 'px';
    const ctx = cv.getContext('2d'); ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, cv.width, cv.height);
    if (!pg.blank) await info(pg).proxy.render({canvasContext: ctx, viewport: vp, annotationMode: L.AnnotationMode.ENABLE_FORMS}).promise;
    if (c.key === key) { c.el.firstChild.replaceWith(cv); c.done = true; }
  } catch (e) { console.warn(e); }
  c.busy = false;
}
let lastClick = null;
thumbsEl.addEventListener('click', e => {
  const th = e.target.closest('.th'); if (!th) return; const id = +th.dataset.id;
  if (e.shiftKey && lastClick) {
    const a = S.pages.findIndex(p => p.id === lastClick), b = S.pages.findIndex(p => p.id === id);
    for (let i = Math.min(a, b); i <= Math.max(a, b); i++) S.psel.add(S.pages[i].id);
  } else if (e.ctrlKey || e.metaKey) { S.psel.has(id) ? S.psel.delete(id) : S.psel.add(id); lastClick = id; }
  else { const only = S.psel.size === 1 && S.psel.has(id); S.psel.clear(); if (!only) S.psel.add(id); lastClick = id; scrollToPage(id); }
  thumbs();
  if (innerWidth <= 700 && !(e.ctrlKey || e.metaKey || e.shiftKey)) $('#side').hidden = true;
});
thumbsEl.addEventListener('keydown', e => { if (e.key === 'Enter') e.target.click(); if (e.key === 'Delete') pageAct('del'); });
let dragId = null;
thumbsEl.addEventListener('dragstart', e => { const th = e.target.closest('.th'); if (!th) return; dragId = +th.dataset.id; e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', 'page'); });
thumbsEl.addEventListener('dragover', e => {
  if (dragId == null) return; e.preventDefault();
  const th = e.target.closest('.th'); thumbsEl.querySelectorAll('.dropA,.dropB').forEach(x => x.classList.remove('dropA', 'dropB'));
  if (th) { const r = th.getBoundingClientRect(); th.classList.add(e.clientY < r.top + r.height / 2 ? 'dropB' : 'dropA'); }
});
thumbsEl.addEventListener('dragend', () => { dragId = null; thumbsEl.querySelectorAll('.dropA,.dropB').forEach(x => x.classList.remove('dropA', 'dropB')); });
thumbsEl.addEventListener('drop', e => {
  e.preventDefault(); const th = e.target.closest('.th'); if (dragId == null || !th) return;
  const after = th.classList.contains('dropA'), tid = +th.dataset.id;
  const ids = S.psel.has(dragId) ? S.pages.filter(p => S.psel.has(p.id)).map(p => p.id) : [dragId];
  if (ids.includes(tid)) return;
  const moving = S.pages.filter(p => ids.includes(p.id)), rest = S.pages.filter(p => !ids.includes(p.id));
  let at = rest.findIndex(p => p.id === tid) + (after ? 1 : 0); rest.splice(at, 0, ...moving); S.pages = rest;
  dragId = null; commit(); layout();
});
function selIds() { if (S.psel.size) return S.pages.filter(p => S.psel.has(p.id)).map(p => p.id); return S.cur ? [S.cur] : []; }
async function pageAct(k) {
  if (k === 'merge') return $('#fMerge').click();
  if (!S.pages.length) return;
  const ids = selIds(), set = new Set(ids), sel = S.pages.filter(p => set.has(p.id));
  if (k === 'rotl' || k === 'rotr') { sel.forEach(p => p.rot = (p.rot + (k === 'rotr' ? 90 : 270)) % 360); }
  else if (k === 'del') {
    if (!sel.length) return;
    if (sel.length === S.pages.length) { const ok = await dialog('Delete all pages?', '<p class="small" style="margin:0">The document will be empty.</p>', 'Delete'); if (!ok) return; }
    S.pages = S.pages.filter(p => !set.has(p.id)); S.psel.clear(); toast(sel.length + (sel.length > 1 ? ' pages' : ' page') + ' deleted — Ctrl+Z to undo');
  } else if (k === 'up' || k === 'down') {
    const arr = S.pages;
    if (k === 'up') { for (let i = 1; i < arr.length; i++) if (set.has(arr[i].id) && !set.has(arr[i - 1].id)) [arr[i - 1], arr[i]] = [arr[i], arr[i - 1]]; }
    else for (let i = arr.length - 2; i >= 0; i--) if (set.has(arr[i].id) && !set.has(arr[i + 1].id)) [arr[i + 1], arr[i]] = [arr[i], arr[i + 1]];
  } else if (k === 'dup') {
    const at = insertPos(); const copies = sel.map(p => ({...JSON.parse(JSON.stringify(p)), id: uid()}));
    copies.forEach(p => p.annots.forEach(a => { const o = a.id; a.id = uid(); p.annots.forEach(b => { if (b.link === o) b.link = a.id; }); }));
    S.pages.splice(at, 0, ...copies);
  } else if (k === 'blank') {
    const ref = sel[sel.length - 1] || S.pages[S.pages.length - 1], vp = vpOf(ref, 1);
    S.pages.splice(insertPos(), 0, {id: uid(), blank: [+vp.width.toFixed(2), +vp.height.toFixed(2)], rot: 0, annots: []});
  } else if (k === 'extract') { return exportDlg(sel.length ? sel : S.pages, 'extract'); }
  else if (k === 'split') { return splitDlg(); }
  commit(); layout();
}
document.querySelector('.ptools').onclick = e => { const b = e.target.closest('[data-pa]'); if (b) pageAct(b.dataset.pa); };
$('#fMerge').onchange = e => { const fs = [...e.target.files]; e.target.value = ''; if (!S.pages.length && fs.length) { openFile(fs[0]).then(() => mergeFiles(fs.slice(1))); } else mergeFiles(fs); };

/* ---------- navigation ---------- */
function scrollToPage(id) { const c = cache.get(id); if (c) main.scrollTo({top: c.el.offsetTop - 12, behavior: 'smooth'}); }
function updPager() {
  if (!S.pages.length) return;
  const mid = main.scrollTop + main.clientHeight * .35; let cur = S.pages[0].id, n = 1;
  S.pages.forEach((p, i) => { const c = cache.get(p.id); if (c && c.el.offsetTop <= mid) { cur = p.id; n = i + 1; } });
  $('#pager').textContent = `Page ${n} of ${S.pages.length}`;
  if (S.cur !== cur) { S.cur = cur; tcache.forEach((c, id) => c.el.classList.toggle('cur', id === cur)); const t = tcache.get(cur); if (t && !$('#side').hidden) { const r = t.el.getBoundingClientRect(), pr = thumbsEl.getBoundingClientRect(); if (r.top < pr.top || r.bottom > pr.bottom) t.el.scrollIntoView({block: 'nearest'}); } }
}
main.addEventListener('scroll', () => requestAnimationFrame(updPager), {passive: true});
function fitWidth() {
  if (!S.pages.length) return;
  const w = Math.max(...S.pages.slice(0, 20).map(p => vpOf(p, 1).width)), avail = main.clientWidth - (innerWidth <= 700 ? 16 : 40);
  S.zoom = Math.max(.25, Math.min(1.6, avail / w));
}
function setZoom(z, fx, fy) {
  if (!S.pages.length) return;
  const nz = Math.max(.25, Math.min(5, z)), k = nz / S.zoom;
  if (Math.abs(k - 1) < 1e-4) return;
  if (fx == null) { fx = main.clientWidth / 2; fy = main.clientHeight / 2; }
  const top = (main.scrollTop + fy) * k - fy, left = (main.scrollLeft + fx) * k - fx;
  if (S.editing) {
    const el = view.querySelector(`[data-id="${S.editing}"][contenteditable]`), sel = getSelection();
    if (el && sel.rangeCount && el.contains(sel.anchorNode)) { const r = sel.getRangeAt(0).cloneRange(); r.selectNodeContents(el); r.setEnd(sel.anchorNode, sel.anchorOffset); S.caret = r.toString().length; }
    S.keepEdit = true;
  }
  S.zoom = nz; layout();
  main.scrollTop = Math.max(0, top); main.scrollLeft = Math.max(0, left);
  $('#zf').textContent = Math.round(S.zoom * 100) + '%';
}
$('#bZi').onclick = () => setZoom(S.zoom * 1.2); $('#bZo').onclick = () => setZoom(S.zoom / 1.2);
$('#bFit').onclick = () => { const z = S.zoom; fitWidth(); const n = S.zoom; S.zoom = z; setZoom(n); };
main.addEventListener('wheel', e => {
  if (!(e.ctrlKey || e.metaKey)) return;
  e.preventDefault(); const r = main.getBoundingClientRect();
  setZoom(S.zoom * Math.pow(1.0018, -e.deltaY * (e.deltaMode === 1 ? 30 : 1)), e.clientX - r.left, e.clientY - r.top);
}, {passive: false});
/* two-finger pinch on touch screens (also while typing or drawing) */
let pinch = null;
const tdist = t => Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY);
main.addEventListener('touchstart', e => {
  if (e.touches.length !== 2) return;
  const r = main.getBoundingClientRect();
  pinch = {d: tdist(e.touches), z: S.zoom, x: (e.touches[0].clientX + e.touches[1].clientX) / 2 - r.left, y: (e.touches[0].clientY + e.touches[1].clientY) / 2 - r.top};
  S.pinch = true; cancelDraft();
}, {passive: true});
main.addEventListener('touchmove', e => {
  if (!pinch || e.touches.length !== 2) return;
  e.preventDefault();
  const z = pinch.z * tdist(e.touches) / pinch.d;
  if (!pinch.raf) pinch.raf = requestAnimationFrame(() => { if (pinch) { pinch.raf = 0; setZoom(z, pinch.x, pinch.y); } });
}, {passive: false});
main.addEventListener('touchend', e => { if (e.touches.length < 2 && pinch) { pinch = null; setTimeout(() => S.pinch = false, 50); } });
function cancelDraft() {
  const d = S.draft; S.draft = null; if (!d) return;
  d.pg.annots = d.pg.annots.filter(a => a !== d.a); drawOv(d.pg);
}
$('#zfo').onclick = () => setZoom(S.zoom / 1.2); $('#zfi').onclick = () => setZoom(S.zoom * 1.2);
$('#zf').onclick = () => $('#bFit').click();
$('.zoomfab').addEventListener('pointerdown', e => { if (S.editing) e.preventDefault(); });
$('header').addEventListener('pointerdown', e => { if (S.editing && e.target.closest('#bZi,#bZo,#bFit')) e.preventDefault(); });
$('#bSide').onclick = () => { $('#side').hidden = !$('#side').hidden; if (!$('#side').hidden) thumbs(); };
$('#bOpen').onclick = $('#eOpen').onclick = () => $('#fOpen').click();
$('#eBlank').onclick = newBlank;
$('#fOpen').onchange = e => { const f = e.target.files[0]; e.target.value = ''; openFile(f); };
$('#bUndo').onclick = () => hi > 0 && restore(hi - 1);
$('#bRedo').onclick = () => hi < hist.length - 1 && restore(hi + 1);
$('#bSave').onclick = () => exportDlg(S.pages, 'save');
let dragDepth = 0;
addEventListener('dragenter', e => { if (dragId == null && e.dataTransfer.types.includes('Files')) { dragDepth++; $('#drop').classList.add('over'); } });
addEventListener('dragleave', () => { if (--dragDepth <= 0) { dragDepth = 0; $('#drop').classList.remove('over'); } });
addEventListener('dragover', e => { if (dragId == null) e.preventDefault(); });
addEventListener('drop', e => {
  if (dragId != null) return; e.preventDefault(); dragDepth = 0; $('#drop').classList.remove('over');
  const fs = [...e.dataTransfer.files].filter(f => /pdf$/i.test(f.type) || /\.pdf$/i.test(f.name));
  if (!fs.length) return toast('Drop a PDF file');
  if (!S.pages.length) openFile(fs[0]).then(() => fs.length > 1 && mergeFiles(fs.slice(1))); else mergeFiles(fs);
});
addEventListener('resize', () => { if (innerWidth > 700 && S.pages.length && $('#side').hidden && !S.sideClosed) {} });
addEventListener('keydown', e => {
  const typing = e.target.closest && e.target.closest('input,textarea,select,[contenteditable]');
  const mod = e.ctrlKey || e.metaKey;
  if (mod && e.key.toLowerCase() === 's') { e.preventDefault(); if (S.pages.length) exportDlg(S.pages, 'save'); return; }
  if (mod && e.key.toLowerCase() === 'o') { e.preventDefault(); $('#fOpen').click(); return; }
  if (mod && (e.key === '=' || e.key === '+')) { e.preventDefault(); return setZoom(S.zoom * 1.2); }
  if (mod && e.key === '-') { e.preventDefault(); return setZoom(S.zoom / 1.2); }
  if (mod && e.key === '0') { e.preventDefault(); return $('#bFit').click(); }
  if (typing) return;
  if (mod && e.key.toLowerCase() === 'z' && !e.shiftKey) { e.preventDefault(); $('#bUndo').click(); return; }
  if (mod && (e.key.toLowerCase() === 'y' || (e.key.toLowerCase() === 'z' && e.shiftKey))) { e.preventDefault(); $('#bRedo').click(); return; }
  if ((e.key === 'Delete' || e.key === 'Backspace') && S.sel) { e.preventDefault(); delSel(); return; }
  if (e.key === 'Escape') { if (S.sel) { const p = S.sel; S.sel = null; redrawSelPages(p); props(); } setTool('select'); return; }
  if (mod || e.altKey) return;
  if (e.key === '+' || e.key === '=') return setZoom(S.zoom * 1.2);
  if (e.key === '-') return setZoom(S.zoom / 1.2);
  const t = TOOLS.find(x => x[2].toLowerCase() === e.key.toLowerCase()); if (t && S.pages.length) pickTool(t[0]);
});
addEventListener('beforeunload', e => { if (S.changed && S.pages.length) { e.preventDefault(); e.returnValue = ''; } });

/* ---------- export ---------- */
const rgbOf = h => { const n = parseInt(h.slice(1), 16); return PL.rgb((n >> 16 & 255) / 255, (n >> 8 & 255) / 255, (n & 255) / 255); };
function setField(f, v) {
  const n = f.constructor.name;
  if (f instanceof PL.PDFTextField) f.setText(v == null ? '' : String(v));
  else if (f instanceof PL.PDFCheckBox) v ? f.check() : f.uncheck();
  else if (f instanceof PL.PDFRadioGroup) { if (f.getOptions().includes(v)) f.select(v); }
  else if (f instanceof PL.PDFDropdown || f instanceof PL.PDFOptionList) { if (v != null && v !== '') f.select(String(v)); else f.clear(); }
  else console.warn('field type', n);
}
async function build(list, flatten) {
  const {PDFDocument, degrees, StandardFonts, LineCapStyle} = PL;
  const srcs = [...new Set(list.filter(p => !p.blank).map(p => p.src))];
  const simple = list.length > 0 && srcs.length === 1 && list.length === S.sources[srcs[0]].info.length && list.every((p, i) => !p.blank && p.idx === i);
  const docs = {}; let flat = false;
  for (const s of srcs) {
    const d = await PDFDocument.load(S.sources[s].bytes, {ignoreEncryption: true, updateMetadata: false});
    let form = null; try { form = d.getForm(); } catch (e) {}
    if (form) {
      for (const k in S.dirty) { const i = k.indexOf('|'); if (+k.slice(0, i) !== s) continue; try { setField(form.getField(k.slice(i + 1)), S.forms[k]); } catch (e) { console.warn('field', k, e); } }
      if (form.getFields().length && (flatten || !simple)) { try { form.flatten(); flat = true; } catch (e) { console.warn('flatten', e); }
        for (const pp of d.getPages()) { const an = pp.node.Annots(); if (!an) continue; for (let i = an.size() - 1; i >= 0; i--) { const r = an.get(i); if (r instanceof PL.PDFRef && !d.context.lookup(r)) an.remove(i); } } }
    }
    docs[s] = d;
  }
  let out;
  if (simple) out = docs[srcs[0]];
  else {
    out = await PDFDocument.create();
    const copied = {};
    for (const s of srcs) {
      const idxs = list.filter(p => !p.blank && p.src === s).map(p => p.idx), first = [...new Set(idxs)];
      const cp = await out.copyPages(docs[s], first); copied[s] = {}; first.forEach((ix, j) => copied[s][ix] = [cp[j]]);
    }
    const used = {};
    for (const p of list) {
      if (p.blank) { out.addPage(p.blank); continue; }
      const k = p.src + ':' + p.idx;
      if (!used[k]) { used[k] = 1; out.addPage(copied[p.src][p.idx][0]); }
      else { const [cp] = await out.copyPages(docs[p.src], [p.idx]); out.addPage(cp); }
    }
  }
  const fonts = {}, imgs = {}, dfonts = {};
  out.registerFontkit(fontkit);
  const font = async (f, b, i) => { const k = f + !!b + !!i; if (!fonts[k]) fonts[k] = await out.embedFont(stdName(f, b, i)); return fonts[k]; };
  const docFont = async k => { if (!(k in dfonts)) { try { dfonts[k] = await out.embedFont(S.docFonts[k].data, {subset: false}); } catch (e) { console.warn('doc font', e); dfonts[k] = null; } } return dfonts[k]; };
  let lost = false;
  const enc = (fnt, s) => { let o = ''; for (const ch of s) { try { fnt.encodeText(ch); o += ch; } catch (e) { o += '?'; lost = true; } } return o; };
  const pages = out.getPages();
  for (let i = 0; i < list.length; i++) {
    const pg = list[i], p = pages[i], R = totRot(pg), vp1 = vpOf(pg, 1), U = (x, y) => vp1.convertToPdfPoint(x, y), V = q => vp1.convertToViewportPoint(q[0], q[1]);
    p.setRotation(degrees(R));
    for (const a of pg.annots) {
      if (a.type === 'rect' || a.type === 'hl' || a.type === 'wo') {
        const x = Math.min(a.a[0], a.b[0]), y = Math.min(a.a[1], a.b[1]), w = Math.abs(a.a[0] - a.b[0]), h = Math.abs(a.a[1] - a.b[1]);
        if (a.type === 'rect') p.drawRectangle({x, y, width: w, height: h, borderColor: rgbOf(a.color), borderWidth: a.w});
        else if (a.type === 'hl') p.drawRectangle({x, y, width: w, height: h, color: rgbOf(a.color), opacity: .4, blendMode: PL.BlendMode.Multiply});
        else p.drawRectangle({x, y, width: w, height: h, color: rgbOf(a.color)});
      } else if (a.type === 'line') p.drawLine({start: {x: a.a[0], y: a.a[1]}, end: {x: a.b[0], y: a.b[1]}, thickness: a.w, color: rgbOf(a.color), lineCap: LineCapStyle.Round});
      else if (a.type === 'ink') {
        const path = a.pts.map((q, j) => (j ? 'L' : 'M') + q[0].toFixed(2) + ' ' + (-q[1]).toFixed(2)).join(' ');
        p.drawSvgPath(path, {x: 0, y: 0, borderColor: rgbOf(a.color), borderWidth: a.w, borderLineCap: LineCapStyle.Round});
      } else if (a.type === 'text') {
        let ud = usesDoc(a), fnt = ud ? await docFont(a.doc) : null;
        if (!fnt) { ud = false; fnt = await font(famOf(a), a.bold, a.italic); }
        const bl = V(a.bl), sq = ud ? 1 : (a.ssq || 1), ls = ud ? (a.dls || 0) : 0, split = ud && a.dsp != null;
        a.text.split('\n').forEach((ln, j) => {
          const vy = bl[1] + j * (a.lh || 1.2) * a.size; let off = 0;
          for (const seg of (split ? ln.split(' ') : [ln])) {
            const s = ud ? seg : enc(fnt, seg);
            if (s) {
              const q = U(bl[0] + off, vy);
              p.pushOperators(PL.pushGraphicsState(), PL.setCharacterSqueeze(sq * 100), PL.setCharacterSpacing(ls));
              p.drawText(s, {x: q[0], y: q[1], size: a.size, font: fnt, color: rgbOf(a.color), rotate: degrees(R)});
              p.pushOperators(PL.popGraphicsState());
            }
            off += (s ? fnt.widthOfTextAtSize(s, a.size) * sq + ls * [...s].length : 0) + (split ? a.dsp : 0);
          }
        });
      } else if (a.type === 'img') {
        const url = S.images[a.src]; if (!url) continue;
        if (!imgs[a.src]) { const b = Uint8Array.from(atob(url.split(',')[1]), ch => ch.charCodeAt(0)); imgs[a.src] = /image\/jpe?g/.test(url) ? await out.embedJpg(b) : await out.embedPng(b); }
        const cv = V(a.c), q = U(cv[0] - a.w / 2, cv[1] + a.h / 2);
        p.drawImage(imgs[a.src], {x: q[0], y: q[1], width: a.w, height: a.h, rotate: degrees(R)});
      }
    }
    const od = !pg.blank && S.ocrData[pg.src + ':' + pg.idx];
    if (od && od.searchable && od.words.length) {
      const fnt = await font('sans', false, false), vo = new VP(info(pg).view, 1, od.rot);
      for (const [t, x, y, w, h] of od.words) {
        let s = ''; for (const ch of t) { try { fnt.encodeText(ch); s += ch; } catch (e) { s += ' '; } }
        if (!s.trim()) continue;
        const q = vo.convertToPdfPoint(x, y + h * .8), size = Math.max(1, Math.min(h * 1.05, w / Math.max(.001, fnt.widthOfTextAtSize(s, 1))));
        p.drawText(s, {x: q[0], y: q[1], size, font: fnt, opacity: 0, rotate: degrees(od.rot)});
      }
    }
  }
  out.setProducer('PDF Editor (personal)'); out.setModificationDate(new Date());
  return {bytes: await out.save(), flat, lost, simple};
}
let DL = null, DLp = null;
function getDL() { if (!DLp) DLp = (window.claude && claude.use) ? claude.use('downloads').then(d => DL = d).catch(() => null) : Promise.resolve(null); return DLp; }
async function saveFile(name, data, type) {
  const blob = new Blob([data], {type});
  const dl = DL || await getDL();
  if (dl) {
    try { await dl.save({filename: name, data: blob}); toast('Saved ' + name); return true; }
    catch (e) { if (e && e.code === 'declined') return false; if (e && e.code === 'host_unavailable') { toast('This app can’t save files here — open the editor in a browser or on a computer'); return false; } console.warn('downloads', e); }
  }
  if (window.showSaveFilePicker && window.self === window.top) {
    try {
      const h = await showSaveFilePicker({suggestedName: name, types: [{description: name.split('.').pop().toUpperCase() + ' file', accept: {[type]: ['.' + name.split('.').pop()]}}]});
      const w = await h.createWritable(); await w.write(blob); await w.close(); toast('Saved ' + name); return true;
    } catch (e) { if (e.name === 'AbortError') return false; }
  }
  const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = name; document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000); toast('Downloaded ' + name); return true;
}
async function exportDlg(list, mode) {
  if (S.editing) document.activeElement.blur();
  if (!list.length) return toast('No pages to save');
  const srcs = [...new Set(list.filter(p => !p.blank).map(p => p.src))];
  let forms = false; for (const s of srcs) { const ff = await S.sources[s].pdf.getFieldObjects().catch(() => null); if (ff && Object.keys(ff).length) forms = true; }
  const def = S.name + (mode === 'extract' ? '-pages' : '-edited');
  const f = await dialog(mode === 'extract' ? `Extract ${list.length} page${list.length > 1 ? 's' : ''}` : 'Save PDF',
    `<label class="small" for="fn" style="display:block">File name</label><input type="text" id="fn" name="fn" value="${esc(def)}" required>
     ${forms ? '<label><input type="checkbox" name="fl"> Flatten form fields (makes filled-in values permanent and no longer editable)</label>' : ''}`, mode === 'extract' ? 'Extract' : 'Save');
  if (!f) return;
  busy('Building PDF…');
  try {
    const r = await build(list, !!(f.fl && f.fl.checked));
    let name = (f.fn.value.trim() || def).replace(/[\\/:*?"<>|]+/g, '-'); if (!/\.pdf$/i.test(name)) name += '.pdf';
    busy();
    const ok = await saveFile(name, r.bytes, 'application/pdf');
    if (ok && mode === 'save') S.changed = false;
    if (r.lost) setTimeout(() => toast('Some characters aren’t supported by the built-in fonts and were replaced with “?”', 5000), 2800);
    else if (forms && r.flat && !(f.fl && f.fl.checked)) setTimeout(() => toast('Form fields were flattened because pages were rearranged or merged', 4500), 2800);
  } catch (e) { console.error(e); busy(); toast('Save failed: ' + (e.message || e), 5000); }
}
async function splitDlg() {
  const n = S.pages.length; if (n < 2) return toast('Need at least two pages to split');
  const f = await dialog('Split into several PDFs', `
   <label><input type="radio" name="m" value="each" checked> Every page as its own PDF</label>
   <label><input type="radio" name="m" value="n"> Every <input type="number" name="k" value="2" min="1" max="${n}" style="width:80px;height:36px"> pages</label>
   <label><input type="radio" name="m" value="r"> Custom ranges</label>
   <input type="text" name="r" placeholder="e.g. 1-3, 4-6, 7" aria-label="Page ranges">
   <div class="small">Document has ${n} pages. You’ll get one .zip file containing the parts.</div>`, 'Split');
  if (!f) return;
  const m = f.m.value; let groups = [];
  if (m === 'each') groups = S.pages.map((_, i) => [i]);
  else if (m === 'n') { const k = Math.max(1, +f.k.value || 1); for (let i = 0; i < n; i += k) groups.push([...Array(Math.min(k, n - i)).keys()].map(j => i + j)); }
  else {
    for (const part of f.r.value.split(/[,;]/)) {
      const mm = part.trim().match(/^(\d+)\s*(?:-\s*(\d+))?$/); if (!mm) { if (part.trim()) return toast('Couldn’t read “' + part.trim() + '”'); continue; }
      const a = +mm[1], b = mm[2] ? +mm[2] : a; if (a < 1 || b > n || a > b) return toast('Range ' + part.trim() + ' is outside 1–' + n);
      groups.push([...Array(b - a + 1).keys()].map(j => a - 1 + j));
    }
    if (!groups.length) return toast('Enter at least one range');
  }
  busy('Splitting…');
  try {
    const files = [];
    for (const [gi, g] of groups.entries()) {
      busy(`Building part ${gi + 1} of ${groups.length}…`);
      const r = await build(g.map(i => S.pages[i]), true);
      const lab = g.length === 1 ? 'p' + (g[0] + 1) : 'p' + (g[0] + 1) + '-' + (g[g.length - 1] + 1);
      files.push({name: `${S.name}-${lab}.pdf`, data: r.bytes});
    }
    busy();
    await saveFile(S.name + '-split.zip', zip(files), 'application/zip');
  } catch (e) { console.error(e); busy(); toast('Split failed: ' + (e.message || e), 5000); }
}
const CRC = (() => { const t = new Uint32Array(256); for (let i = 0; i < 256; i++) { let c = i; for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1; t[i] = c >>> 0; } return t; })();
function crc32(d) { let c = 0xFFFFFFFF; for (let i = 0; i < d.length; i++) c = CRC[(c ^ d[i]) & 255] ^ (c >>> 8); return (c ^ 0xFFFFFFFF) >>> 0; }
function zip(files) {
  const te = new TextEncoder(), parts = [], cen = []; let off = 0; const nd = new Date(), dt = ((nd.getFullYear() - 1980) << 9) | ((nd.getMonth() + 1) << 5) | nd.getDate(), tm = (nd.getHours() << 11) | (nd.getMinutes() << 5) | (nd.getSeconds() >> 1);
  for (const f of files) {
    const nm = te.encode(f.name), d = f.data, crc = crc32(d), h = new DataView(new ArrayBuffer(30));
    h.setUint32(0, 0x04034b50, true); h.setUint16(4, 20, true); h.setUint16(6, 0x0800, true); h.setUint16(10, tm, true); h.setUint16(12, dt, true); h.setUint32(14, crc, true); h.setUint32(18, d.length, true); h.setUint32(22, d.length, true); h.setUint16(26, nm.length, true);
    parts.push(new Uint8Array(h.buffer), nm, d);
    const c = new DataView(new ArrayBuffer(46));
    c.setUint32(0, 0x02014b50, true); c.setUint16(4, 20, true); c.setUint16(6, 20, true); c.setUint16(8, 0x0800, true); c.setUint16(12, tm, true); c.setUint16(14, dt, true); c.setUint32(16, crc, true); c.setUint32(20, d.length, true); c.setUint32(24, d.length, true); c.setUint16(28, nm.length, true); c.setUint32(42, off, true);
    cen.push(new Uint8Array(c.buffer), nm); off += 30 + nm.length + d.length;
  }
  const cs = cen.reduce((s, x) => s + x.length, 0), e = new DataView(new ArrayBuffer(22));
  e.setUint32(0, 0x06054b50, true); e.setUint16(8, files.length, true); e.setUint16(10, files.length, true); e.setUint32(12, cs, true); e.setUint32(16, off, true);
  return new Blob([...parts, ...cen, new Uint8Array(e.buffer)]);
}

/* ---------- OCR & AI engines ---------- */
const inClaude = !!(window.claude && claude.use);
const AI = (() => {
  let o = {}; try { o = JSON.parse(localStorage.getItem('pdfe.ai') || '{}'); } catch (e) {}
  return {engine: o.engine || 'local', mode: o.mode || 'text',
    gemini: Object.assign({key: '', model: 'gemini-flash-latest'}, o.gemini),
    openai: Object.assign({key: '', model: 'gpt-5.5'}, o.openai),
    anthropic: Object.assign({key: '', model: 'claude-sonnet-5-5'}, o.anthropic)};
})();
const saveAI = () => { try { localStorage.setItem('pdfe.ai', JSON.stringify(AI)); } catch (e) {} };
let SAMPLE = null;
if (inClaude) claude.use('sample').then(async s => { if (!s) return; const l = await s.limits().catch(() => null); if (l && l.images) SAMPLE = s; }).catch(() => {});
const blocked = 'Works in the offline copy — pages opened inside Claude can’t contact other services';
const ENGINES = {
  local: {name: 'On-device (Tesseract)', desc: 'Free, private, works offline. Best for clear printed English. Can make the PDF searchable.', ok: () => true},
  claude: {name: 'Claude — your Claude account', desc: 'Best for handwriting, tables and poor scans. Uses your Claude plan; no key needed.', ok: () => !!SAMPLE,
    why: () => inClaude ? 'Claude isn’t available in this view' : 'Open the editor inside Claude to use your Claude account'},
  gemini: {name: 'Gemini (Google AI Studio key)', desc: 'Strong on scans and tables.', ok: () => !inClaude && !!AI.gemini.key, why: () => inClaude ? blocked : 'Add your Gemini key under AI accounts'},
  openai: {name: 'ChatGPT / OpenAI (API key)', desc: 'OpenAI vision model.', ok: () => !inClaude && !!AI.openai.key, why: () => inClaude ? blocked : 'Add your OpenAI key under AI accounts'},
  anthropic: {name: 'Claude API (API key)', desc: 'Claude through your own API key.', ok: () => !inClaude && !!AI.anthropic.key, why: () => inClaude ? blocked : 'Add your Anthropic key under AI accounts'}
};
const engineOk = k => ENGINES[k] && ENGINES[k].ok();
const PROMPTS = {
  text: 'This image is a scanned document page. Transcribe ALL of its text exactly as written, including handwriting, in natural reading order with the original line breaks. Do not translate, summarise or correct anything. Output only the transcribed text, with no commentary or code fences.',
  markdown: 'This image is a scanned document page. Transcribe ALL of its text as Markdown, in reading order: use headings where the page has headings, lists for lists, and reproduce every table as a Markdown table. Do not summarise or correct anything. Output only the Markdown, with no commentary or code fences.',
  csv: 'This image is a scanned document page. Extract every table on it as CSV (comma-separated; wrap a field in double quotes if it contains a comma, quote or line break). Put a header row first if the table has one. Separate multiple tables with one blank line. If there is no table, output nothing. Output only CSV, with no commentary or code fences.'
};
const stripFence = s => s.replace(/^\s*```[a-z]*\n?/i, '').replace(/\n?```\s*$/, '').trim();

let stopReq = false;
function busyStop(on) { stopReq = false; $('#busyStop').hidden = !on; }
$('#busyStop').onclick = () => { stopReq = true; if (aiCtl) aiCtl.abort(); $('#busyt').textContent = 'Stopping…'; };

async function pageCanvas(pg, maxSide) {
  const v = vpOf(pg, 1), sc = Math.min(4.2, maxSide / Math.max(v.width, v.height));
  const vp = pg.blank ? vpOf(pg, sc) : rvp(pg, sc), cv = document.createElement('canvas');
  cv.width = Math.floor(vp.width); cv.height = Math.floor(vp.height);
  const ctx = cv.getContext('2d', {willReadFrequently: true}); ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, cv.width, cv.height);
  if (!pg.blank) await info(pg).proxy.render({canvasContext: ctx, viewport: vp, annotationMode: L.AnnotationMode.ENABLE_FORMS}).promise;
  return {cv, sc};
}
function crop(cv, sc, b) {
  const x = Math.max(0, Math.floor(b.x * sc)), y = Math.max(0, Math.floor(b.y * sc)), w = Math.min(cv.width - x, Math.ceil(b.w * sc)), h = Math.min(cv.height - y, Math.ceil(b.h * sc));
  const o = document.createElement('canvas'); o.width = Math.max(1, w); o.height = Math.max(1, h); o.getContext('2d').drawImage(cv, x, y, w, h, 0, 0, w, h); return o;
}
function shrink(cv, maxSide) {
  const k = Math.min(1, maxSide / Math.max(cv.width, cv.height)); if (k === 1) return cv;
  const o = document.createElement('canvas'); o.width = Math.round(cv.width * k); o.height = Math.round(cv.height * k); o.getContext('2d').drawImage(cv, 0, 0, o.width, o.height); return o;
}
const toBlob = cv => new Promise(r => cv.toBlob(r, 'image/jpeg', .88));
const blobB64 = b => new Promise(r => { const fr = new FileReader(); fr.onload = () => r(String(fr.result).split(',')[1]); fr.readAsDataURL(b); });

/* Tesseract (bundled: engine, worker and English data are inside the app, nothing is downloaded) */
let TW = null, TWp = null, tessProg = null, assetsP = null;
function ocrAssets() {
  if (!assetsP) {
    assetsP = (async () => {
      const tag = document.getElementById('ocrassets');
      if (tag && tag.textContent.length > 1000) return JSON.parse(tag.textContent);
      const r = await fetch('ocr-assets.json'); if (!r.ok) throw new Error('OCR engine files missing'); return r.json();
    })();
    assetsP.catch(() => { assetsP = null; });
  }
  return assetsP;
}
function tess() {
  if (TW) return Promise.resolve(TW);
  if (!TWp) TWp = (async () => {
    const A = await ocrAssets();
    const shim = 'const __L=' + JSON.stringify(A.lang) + ';const __f=self.fetch&&self.fetch.bind(self);self.fetch=async function(u,o){if(String(u).indexOf("traineddata")>=0){const b=atob(__L),a=new Uint8Array(b.length);for(let i=0;i<b.length;i++)a[i]=b.charCodeAt(i);return new Response(a)}return __f(u,o)};\n';
    const url = URL.createObjectURL(new Blob([shim, A.core, '\n', A.worker], {type: 'text/javascript'}));
    TW = await Tesseract.createWorker('eng', 1, {workerPath: url, workerBlobURL: false, corePath: 'https://bundled/tesseract-core-simd-lstm.wasm.js', langPath: 'https://bundled', cacheMethod: 'none', gzip: true, logger: m => tessProg && tessProg(m)});
    return TW;
  })();
  TWp.catch(() => { TWp = null; });
  return TWp;
}
async function tessRead(cv, label) {
  tessProg = m => { if (m && m.status) $('#busyt').textContent = `${label} — ${m.status === 'recognizing text' ? 'reading' : m.status} ${Math.round((m.progress || 0) * 100)}%`; };
  try { const w = await tess(); const {data} = await w.recognize(cv, {}, {text: true, blocks: true}); return data; }
  catch (e) { throw new Error('On-device OCR could not start (' + (e && e.message || e) + '). Try the offline copy in Chrome or Edge, or another engine.'); }
  finally { tessProg = null; }
}
let aiCtl = null;
async function aiRead(engine, cv, prompt, label) {
  const blob = await toBlob(shrink(cv, 2000));
  $('#busyt').textContent = label + ' — asking ' + ENGINES[engine].name.split(' (')[0].split(' —')[0] + '…';
  if (engine === 'claude') {
    aiCtl = new AbortController();
    try { const r = await SAMPLE(prompt, {images: [blob], cache: false, signal: aiCtl.signal, onText: ({text}) => { $('#busyt').textContent = label + ' — ' + text.length + ' characters'; }}); return stripFence(r.text); }
    catch (e) { if (e && e.code === 'cancelled') throw new Error('Stopped'); if (e && e.code === 'not_granted') { SAMPLE = null; throw new Error('Claude wasn’t allowed for this page'); } throw new Error('Claude: ' + (e && (e.message || e.code) || e)); }
    finally { aiCtl = null; }
  }
  const b64 = await blobB64(blob); let r, j;
  aiCtl = new AbortController();
  try {
    if (engine === 'gemini') {
      r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(AI.gemini.model)}:generateContent`, {method: 'POST', signal: aiCtl.signal,
        headers: {'content-type': 'application/json', 'x-goog-api-key': AI.gemini.key},
        body: JSON.stringify({contents: [{parts: [{text: prompt}, {inline_data: {mime_type: 'image/jpeg', data: b64}}]}]})});
      j = await r.json(); if (!r.ok) throw new Error((j.error && j.error.message) || r.status);
      return stripFence(((j.candidates && j.candidates[0] && j.candidates[0].content && j.candidates[0].content.parts) || []).map(p => p.text || '').join(''));
    }
    if (engine === 'openai') {
      r = await fetch('https://api.openai.com/v1/responses', {method: 'POST', signal: aiCtl.signal,
        headers: {'content-type': 'application/json', authorization: 'Bearer ' + AI.openai.key},
        body: JSON.stringify({model: AI.openai.model, input: [{role: 'user', content: [{type: 'input_text', text: prompt}, {type: 'input_image', image_url: 'data:image/jpeg;base64,' + b64}]}]})});
      j = await r.json(); if (!r.ok) throw new Error((j.error && j.error.message) || r.status);
      return stripFence(j.output_text || (j.output || []).flatMap(o => o.content || []).filter(c => c.type === 'output_text').map(c => c.text).join(''));
    }
    if (engine === 'anthropic') {
      r = await fetch('https://api.anthropic.com/v1/messages', {method: 'POST', signal: aiCtl.signal,
        headers: {'content-type': 'application/json', 'x-api-key': AI.anthropic.key, 'anthropic-version': '2023-06-01', 'anthropic-dangerous-direct-browser-access': 'true'},
        body: JSON.stringify({model: AI.anthropic.model, max_tokens: 8000, messages: [{role: 'user', content: [{type: 'image', source: {type: 'base64', media_type: 'image/jpeg', data: b64}}, {type: 'text', text: prompt}]}]})});
      j = await r.json(); if (!r.ok) throw new Error((j.error && j.error.message) || r.status);
      return stripFence((j.content || []).map(c => c.text || '').join(''));
    }
  } catch (e) {
    if (e.name === 'AbortError') throw new Error('Stopped');
    if (e instanceof TypeError) throw new Error(ENGINES[engine].name + ': couldn’t connect. Check your internet connection' + (inClaude ? ' — and note that pages opened inside Claude can’t reach other services.' : '.'));
    throw new Error(ENGINES[engine].name + ': ' + e.message);
  } finally { aiCtl = null; }
}
const okey = pg => pg.blank ? null : pg.src + ':' + pg.idx;
async function ocrPage(pg, engine, mode, searchable, label) {
  const {cv, sc} = await pageCanvas(pg, engine === 'local' ? 3000 : 2400);
  if (engine !== 'local') return aiRead(engine, cv, PROMPTS[mode], label);
  const d = await tessRead(cv, label), words = [], lines = [];
  for (const b of d.blocks || []) for (const p of b.paragraphs || []) for (const ln of p.lines || []) {
    const t = ln.text.replace(/\s+$/, ''); if (!t.trim()) continue;
    const q = ln.bbox; lines.push([t, q.x0 / sc, q.y0 / sc, (q.x1 - q.x0) / sc, (q.y1 - q.y0) / sc]);
    for (const w of ln.words || []) { if (!w.text.trim() || w.confidence < 20) continue; const r = w.bbox; words.push([w.text, r.x0 / sc, r.y0 / sc, (r.x1 - r.x0) / sc, (r.y1 - r.y0) / sc]); }
  }
  const k = okey(pg); if (k) S.ocrData[k] = {rot: totRot(pg), words, lines, searchable};
  return (d.text || '').trim();
}
function ocrItems(pg) {
  const o = S.ocrData[okey(pg)]; if (!o || o.rot !== totRot(pg)) return [];
  return o.lines.map(([t, x, y, w, h]) => ({x, y, w, h, by: y + h * .8, size: Math.max(4, h * .82), str: t, fam: 'sans', bold: false, italic: false, key: null}));
}
function engineList(sel) {
  return '<div class="eng">' + Object.entries(ENGINES).map(([k, e]) => {
    const ok = e.ok();
    return `<label class="${ok ? '' : 'off'}"><input type="radio" name="eng" value="${k}" ${sel === k && ok ? 'checked' : ''} ${ok ? '' : 'disabled'}><span><b>${e.name}</b><br><span class="small">${ok ? e.desc : e.why()}</span></span></label>`;
  }).join('') + '</div>';
}
async function ocrDialog() {
  if (!S.pages.length) return;
  const nsel = S.psel.size, eng = engineOk(AI.engine) ? AI.engine : 'local';
  const f = await dialog('Recognise text (OCR)', `
    <label class="small" for="opg" style="display:block">Pages</label>
    <select id="opg" name="pg"><option value="cur">Current page</option>${nsel ? `<option value="sel" selected>Selected pages (${nsel})</option>` : ''}<option value="all">All pages (${S.pages.length})</option></select>
    <div class="small">Engine</div>${engineList(eng)}
    <button type="button" class="b" id="oai" style="align-self:flex-start;border:1px solid var(--line)">Set up AI accounts…</button>
    <label class="small" for="omd" style="display:block">Output (AI engines)</label>
    <select id="omd" name="md"><option value="text">Plain text</option><option value="markdown">Text with tables (Markdown)</option><option value="csv">Tables only (CSV)</option></select>
    <label><input type="checkbox" name="srch" checked> Make the saved PDF searchable (on-device engine)</label>`, 'Recognise');
  if (!f) return;
  const pick = document.querySelector('#dlgb [name=eng]:checked');
  const engine = pick ? pick.value : 'local', mode = f.md.value, srch = f.srch.checked;
  AI.engine = engine; AI.mode = mode; saveAI();
  const list = f.pg.value === 'all' ? S.pages : f.pg.value === 'sel' ? S.pages.filter(p => S.psel.has(p.id)) : S.pages.filter(p => p.id === S.cur);
  const targets = list.filter(p => !p.blank);
  if (!targets.length) return toast('Nothing to read on blank pages');
  busy('Preparing…'); busyStop(true);
  const out = []; let err = null, done = 0;
  for (const pg of targets) {
    if (stopReq) break;
    const n = S.pages.indexOf(pg) + 1;
    try { const t = await ocrPage(pg, engine, mode, srch, `Page ${n} (${done + 1} of ${targets.length})`); out.push(targets.length > 1 ? `--- Page ${n} ---\n${t}` : t); done++; }
    catch (e) { err = e; break; }
  }
  busy(); busyStop(false);
  if (S.tool === 'edittext') setTool('edittext');
  if (err && !out.length) return toast(err.message, 6000);
  if (err) toast(err.message + ' — showing what was read so far', 6000);
  const ext = engine !== 'local' && mode === 'csv' ? 'csv' : engine !== 'local' && mode === 'markdown' ? 'md' : 'txt';
  const extra = engine === 'local' && srch ? 'Text layer added — it will be included when you save, so the PDF becomes searchable. The "Edit text" tool now works on these pages too.' : '';
  showText(`Recognised text — ${done} page${done === 1 ? '' : 's'}`, out.join('\n\n'), ext, extra);
}
function showText(title, text, ext, note, onReplace) {
  const p = dialog(title, `${note ? `<div class="small">${esc(note)}</div>` : ''}<textarea class="res" id="rtx" spellcheck="false" aria-label="Recognised text"></textarea>
    <div style="display:flex;gap:8px;flex-wrap:wrap"><button type="button" class="b" id="rcp" style="border:1px solid var(--line)">Copy</button><button type="button" class="b" id="rsv" style="border:1px solid var(--line)">Save as .${ext}</button>${onReplace ? '<button type="button" class="b" id="rrp" style="border:1px solid var(--line)">Replace on page</button>' : ''}</div>`, 'Close');
  const ta = $('#rtx'); ta.value = text || '(no text found)';
  $('#dlg').querySelector('[value=cancel]').hidden = true;
  $('#rcp').onclick = async () => { try { await navigator.clipboard.writeText(ta.value); toast('Copied'); } catch (e) { ta.select(); toast('Press Ctrl+C to copy'); } };
  $('#rsv').onclick = () => saveFile(`${S.name}-ocr.${ext}`, ta.value, ext === 'csv' ? 'text/csv' : ext === 'md' ? 'text/markdown' : 'text/plain');
  if (onReplace) $('#rrp').onclick = () => { $('#dlg').close('ok'); onReplace(ta.value); };
  p.then(() => { $('#dlg').querySelector('[value=cancel]').hidden = false; });
  return p;
}
async function ocrRegion(pg, box) {
  const engine = engineOk(AI.engine) ? AI.engine : 'local';
  busy('Reading selection…'); busyStop(engine !== 'local');
  let text = '', hint = null;
  try {
    const {cv, sc} = await pageCanvas(pg, engine === 'local' ? 3000 : 2400), part = crop(cv, sc, box);
    if (engine === 'local') {
      const d = await tessRead(part, 'Selection'); text = (d.text || '').trim();
      const ls = []; for (const b of d.blocks || []) for (const p of b.paragraphs || []) for (const ln of p.lines || []) if (ln.text.trim()) ls.push(ln);
      if (ls.length) {
        const hs = ls.map(l => (l.bbox.y1 - l.bbox.y0) / sc).sort((x, y) => x - y), f = ls[0];
        hint = {size: hs[Math.floor(hs.length / 2)] * .82, x: f.bbox.x0 / sc, by: (f.baseline && f.baseline.y0 > 0 ? f.baseline.y0 : f.bbox.y1 - (f.bbox.y1 - f.bbox.y0) * .2) / sc,
          lw: Math.max(...ls.map(l => (l.bbox.x1 - l.bbox.x0) / sc)), lt: ls.reduce((m, l) => l.text.trim().length > m.length ? l.text.trim() : m, ''),
          gap: ls.length > 1 ? (ls[ls.length - 1].bbox.y0 - ls[0].bbox.y0) / sc / (ls.length - 1) : 0};
      }
    } else text = await aiRead(engine, part, 'This image is a cropped region of a scanned document. Transcribe its text exactly as written, including handwriting, with the original line breaks. Output only the text.', 'Selection');
  } catch (e) { busy(); busyStop(false); return toast(e.message, 6000); }
  busy(); busyStop(false);
  showText('Text in the selected area', text, 'txt', 'Engine: ' + ENGINES[engine].name, t => replaceRegion(pg, box, t, hint));
}
async function replaceRegion(pg, box, text, hint) {
  const c = cache.get(pg.id), lines = text.split('\n'); if (!text.trim()) return;
  const maxLen = Math.max(...lines.map(l => l.length), 1), M = await stdMetrics();
  let size = hint ? hint.size : Math.max(5, Math.min(40, box.h / (lines.length * 1.45), box.w / (maxLen * .52)));
  size = +Math.max(4, size).toFixed(1);
  let ssq = 1;
  if (hint && hint.lt) { let s = ''; for (const ch of hint.lt) { try { M.sans0.encodeText(ch); s += ch; } catch (e) { s += 'x'; } } const w = M.sans0.widthOfTextAtSize(s, size); if (w > 0) ssq = Math.max(.7, Math.min(1.3, hint.lw / w)); }
  const col = sample(c, {x: box.x, y: box.y, w: box.w, h: box.h}), vp1 = vpOf(pg, 1);
  const wo = {id: uid(), type: 'wo', a: vp1.convertToPdfPoint(box.x, box.y), b: vp1.convertToPdfPoint(box.x + box.w, box.y + box.h), color: col.bg};
  const blv = hint ? [box.x + hint.x, box.y + hint.by] : [box.x + 1, box.y + 1 + ascOf(FAM.sans) * size];
  const t = {id: uid(), type: 'text', bl: vp1.convertToPdfPoint(blv[0], blv[1]), text, size, color: col.fg, font: 'sans', fam: 'sans', bold: false, italic: false, ssq, link: wo.id};
  if (hint && hint.gap > size) t.lh = +(hint.gap / size).toFixed(3);
  pg.annots.push(wo, t); S.sel = {pid: pg.id, id: t.id}; setTool('select'); drawOv(pg); commit(); props();
}
async function aiDialog() {
  const st = SAMPLE ? 'Connected — the editor uses your Claude account when you pick the Claude engine.' : inClaude ? 'Claude isn’t available in this view.' : 'Available when the editor is opened inside Claude (the published artifact).';
  const prov = (id, title, link, linkText, note) => `<div class="prov"><h3>${title}</h3><div class="small">${note}</div>
     <input type="password" name="${id}k" value="${esc(AI[id].key)}" placeholder="Paste API key" autocomplete="off" aria-label="${title} API key">
     <label class="small" style="gap:6px">Model <input type="text" name="${id}m" value="${esc(AI[id].model)}" aria-label="${title} model" style="height:36px;font-size:14px"></label>
     <a href="${link}" target="_blank" rel="noopener">${linkText}</a></div>`;
  const f = await dialog('AI accounts for OCR', `
    <div class="prov"><h3>Claude — your Claude account</h3><div class="small">${st} No key needed.</div></div>
    ${inClaude ? `<div class="small" style="background:var(--accs);padding:10px;border-radius:8px">Inside Claude, this page can’t contact Google or OpenAI. Keys you save here are used by the offline copy (pdf-editor.html) opened in Chrome or Edge.</div>` : ''}
    ${prov('gemini', 'Gemini', 'https://aistudio.google.com/apikey', 'Get a key in Google AI Studio', 'Sign in with your Google account; AI Studio offers a free tier. A Gemini app subscription doesn’t include API access.')}
    ${prov('openai', 'ChatGPT / OpenAI', 'https://platform.openai.com/api-keys', 'Create a key on the OpenAI platform', 'API usage is billed separately from a ChatGPT Plus or Pro subscription.')}
    ${prov('anthropic', 'Claude API', 'https://console.anthropic.com/settings/keys', 'Create a key in the Claude Console', 'Optional — lets the offline copy use Claude. Billed per use, separately from a Claude plan.')}
    <div class="small">Keys stay in this browser on this device and are sent only to the service they belong to.</div>
    <button type="button" class="b" id="aiclr" style="align-self:flex-start;border:1px solid var(--line)">Forget all keys</button>`, 'Save');
  if (!f) return;
  for (const id of ['gemini', 'openai', 'anthropic']) { AI[id].key = f[id + 'k'].value.trim(); AI[id].model = f[id + 'm'].value.trim() || AI[id].model; }
  saveAI(); toast('AI accounts saved');
}
document.addEventListener('click', e => {
  if (e.target.closest('#aiclr')) { for (const id of ['gemini', 'openai', 'anthropic']) { AI[id].key = ''; const i = document.querySelector(`#dlgb [name=${id}k]`); if (i) i.value = ''; } saveAI(); toast('Keys removed from this device'); }
  if (e.target.closest('#oai')) { $('#dlg').close(''); setTimeout(aiDialog, 50); }
});
$('#bOcr').onclick = ocrDialog;
$('#bAi').onclick = aiDialog;

/* ---------- desktop install ---------- */
if (window.claude && claude.use) {
  getDL();
  claude.use('desktop').then(async d => { try { if (d && d.install && await d.install.state() === 'available') { const b = $('#bInstall'); b.hidden = false; b.onclick = () => d.install.request().catch(() => {}); } } catch (e) {} }).catch(() => {});
}
/* ---------- opened by the desktop launcher (…/pdf-editor.html?path=C:\...\file.pdf) ---------- */
function pathToUrl(p) {
  const s = p.replace(/\\/g, '/');
  if (s.startsWith('//')) return 'file:' + s.split('/').map((x, i) => i < 3 ? x : encodeURIComponent(x)).join('/');
  if (s.startsWith('/')) return 'file://' + s.split('/').map(encodeURIComponent).join('/');
  return 'file:///' + s.split('/').map((x, i) => i === 0 ? x : encodeURIComponent(x)).join('/');
}
function readLocal(url) {
  return new Promise((res, rej) => {
    const x = new XMLHttpRequest(); x.open('GET', url); x.responseType = 'arraybuffer';
    x.onload = () => x.response && x.response.byteLength ? res(new Uint8Array(x.response)) : rej(new Error('empty file'));
    x.onerror = () => rej(new Error('access blocked')); x.send();
  });
}
const launchPath = (() => { try { return new URLSearchParams(location.search).get('path'); } catch (e) { return null; } })();
if (launchPath) {
  const name = launchPath.split(/[\\/]/).pop() || 'document.pdf';
  readLocal(pathToUrl(launchPath)).then(b => openFile(new File([b], name)))
    .catch(e => toast('Couldn’t open ' + name + ' (' + e.message + '). Open it with the Open button instead.', 7000));
}
window.__pdfe = {AI: typeof AI !== 'undefined' ? AI : null, aiRead: typeof aiRead !== 'undefined' ? aiRead : null, S, build, layout, setTool, openFile, find, cache, pageAct, commit, mergeFiles};
props(); layout();
}
