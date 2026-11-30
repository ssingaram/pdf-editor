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
  return o.lines.map(([t, x, y, w, h]) => ({x, y, w, h, by: y + h * .8, size: Math.max(4, h * .82), str: t, fam: 'sans', bold: false}));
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
  const pick = f.eng && [...f.eng].find ? [...document.querySelectorAll('#dlgb [name=eng]')].find(x => x.checked) : null;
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
  let text = '';
  try {
    const {cv, sc} = await pageCanvas(pg, engine === 'local' ? 3000 : 2400), part = crop(cv, sc, box);
    text = engine === 'local' ? ((await tessRead(part, 'Selection')).text || '').trim()
      : await aiRead(engine, part, 'This image is a cropped region of a scanned document. Transcribe its text exactly as written, including handwriting, with the original line breaks. Output only the text.', 'Selection');
  } catch (e) { busy(); busyStop(false); return toast(e.message, 6000); }
  busy(); busyStop(false);
  showText('Text in the selected area', text, 'txt', 'Engine: ' + ENGINES[engine].name, t => replaceRegion(pg, box, t));
}
function replaceRegion(pg, box, text) {
  const c = cache.get(pg.id), lines = text.split('\n'); if (!text.trim()) return;
  const maxLen = Math.max(...lines.map(l => l.length), 1);
  const size = Math.max(5, Math.min(40, box.h / (lines.length * 1.2), box.w / (maxLen * .5)));
  const col = sample(c, {x: box.x, y: box.y, w: box.w, h: box.h}), vp1 = vpOf(pg, 1);
  const wo = {id: uid(), type: 'wo', a: vp1.convertToPdfPoint(box.x, box.y), b: vp1.convertToPdfPoint(box.x + box.w, box.y + box.h), color: col.bg};
  const t = {id: uid(), type: 'text', at: vp1.convertToPdfPoint(box.x + 1, box.y + 1), text, size: +size.toFixed(1), color: col.fg, font: 'sans', bold: false, link: wo.id};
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
