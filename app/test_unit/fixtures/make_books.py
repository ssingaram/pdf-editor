"""Makes the e-books the tests read (all text written for this purpose).
The .cbr files were made with rars, the .cb7 with 7-Zip, sample.djvu with DjVuLibre
and sample.kfx with boko (from old.epub/sample.epub made here)."""
import base64, io, os, struct, zipfile
from PIL import Image, ImageDraw
D = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'books'); os.makedirs(D, exist_ok=True)

def pic(w, h, t, fmt='JPEG', c=(60, 110, 170)):
    i = Image.new('RGB', (w, h), c); d = ImageDraw.Draw(i)
    d.rectangle([10, 10, w - 10, h - 10], outline='white', width=4); d.text((w // 3, h // 2), t, fill='white')
    b = io.BytesIO(); i.save(b, fmt); return b.getvalue()

LOREM = ('The lamp in the harbour office burned until morning, and nobody could say who had lit it. '
         'Marta counted the boats twice, wrote the number down, and then counted them again. ')

# ---- EPUB
css = '''/* styles */ p { text-indent: 1.5em; margin: 0 } p.first, .noindent { text-indent: 0 }
.it { font-style: italic } .boxed b { color: red } h1 { text-align: center; page-break-before: always } .r { text-align: right } .gone { display: none }'''
def xh(body, title='x'):
    return f'''<?xml version="1.0" encoding="utf-8"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title/><link rel="stylesheet" type="text/css" href="../css/main.css"/></head><body>{body}</body></html>'''
ch1 = '<h1 id="c1">Chapter One</h1><p class="first">' + LOREM + '<b>Bold words</b>, <i>slanted words</i>, <b><i>both</i></b> and a note<sup><a id="r1" href="ch2.xhtml#n1">1</a></sup>.</p>' + ''.join(f'<p>{i}. {LOREM * 3}</p>' for i in range(1, 9)) + '<p class="gone">INVISIBLE</p><p class="r it">right and slanted</p><hr/>' \
    '<ul><li>first item</li><li>second item<ol><li>inner one</li><li>inner two</li></ol></li></ul><p class="noindent"><img src="../img/a%20picture.png" alt="p"/></p>'
ch2 = '<a id="c2"/><h1>Chapter Two</h1><h2 id="c2s">A section</h2><p id="n1">Note text. Ελληνικά, Русский, ĄĆĘŁŃÓŚŹŻ, “quotes” — dash… co\u00adoperate.</p>' \
    '<table><tr><th>Part</th><th>What it does</th><th>Qty</th></tr><tr><td>Pump</td><td>Moves the water from the lower tank to the upper tank and keeps the pressure steady</td><td align="right">2</td></tr><tr><td>Valve</td><td>Opens and closes</td><td align="right">14</td></tr></table>' \
    '<pre>def add(a, b):\n    return a + b</pre><blockquote><p>Quoted words stand further in.</p></blockquote><p dir="rtl">שלום עולם זה ספר קטן</p>'
opf = '''<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>The Harbour Lamp</dc:title><dc:creator>A. Tester</dc:creator></metadata>
<manifest><item id="cov" href="text/cover.xhtml" media-type="application/xhtml+xml"/><item id="a" href="text/ch1.xhtml" media-type="application/xhtml+xml"/><item id="b" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>%s<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest><spine toc="ncx"><itemref idref="cov"/><itemref idref="a"/><itemref idref="b"/></spine></package>'''
nav = '<nav epub:type="toc"><ol><li><a href="ch1.xhtml">Chapter One</a></li><li><a href="ch2.xhtml#c2">Chapter Two</a><ol><li><a href="ch2.xhtml#c2s">A section</a></li></ol></li></ol></nav>'
ncx = '''<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap><navPoint><navLabel><text>Old One</text></navLabel><content src="text/ch1.xhtml"/></navPoint><navPoint><navLabel><text>Old Two</text></navLabel><content src="text/ch2.xhtml#c2"/></navPoint></navMap></ncx>'''
def epub(name, with_nav, extra={}):
    with zipfile.ZipFile(f'{D}/{name}', 'w', zipfile.ZIP_DEFLATED) as z:
        z.writestr('mimetype', 'application/epub+zip', zipfile.ZIP_STORED)
        z.writestr('META-INF/container.xml', '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr('OEBPS/book.opf', opf % ('<item id="nav" href="text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>' if with_nav else ''))
        z.writestr('OEBPS/toc.ncx', ncx)
        if with_nav: z.writestr('OEBPS/text/nav.xhtml', xh(nav))
        z.writestr('OEBPS/css/main.css', css)
        z.writestr('OEBPS/text/cover.xhtml', xh('<div><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 300 400"><image width="300" height="400" xlink:href="../img/cover.jpg"/></svg></div>'))
        z.writestr('OEBPS/text/ch1.xhtml', xh(ch1)); z.writestr('OEBPS/text/ch2.xhtml', xh(ch2))
        z.writestr('OEBPS/img/cover.jpg', pic(300, 400, 'COVER')); z.writestr('OEBPS/img/a picture.png', pic(200, 120, 'PNG', 'PNG', (150, 90, 40)))
        for k, v in extra.items(): z.writestr(k, v)
epub('sample.epub', True); epub('old.epub', False)
epub('locked.epub', True, {'META-INF/encryption.xml': '<encryption><EncryptedData><CipherData><CipherReference URI="OEBPS/text/ch1.xhtml"/></CipherData></EncryptedData></encryption>'})

# ---- Kindle
def palm(t):
    """PalmDOC compression."""
    o = bytearray(); i = 0
    while i < len(t):
        best = 0
        if i > 10:
            lo = max(0, i - 2047)
            for n in range(min(10, len(t) - i), 2, -1):
                p = t.rfind(t[i:i + n], lo, i)
                if p >= 0: best = n; back = i - p; break
        if best: v = 0x8000 | back << 3 | best - 3; o += bytes([v >> 8, v & 255]); i += best; continue
        c = t[i]
        if c == 32 and i + 1 < len(t) and 64 <= t[i + 1] < 128: o.append(t[i + 1] ^ 128); i += 2; continue
        if c == 0 or 9 <= c < 128: o.append(c); i += 1; continue
        n = 1
        while n < 8 and i + n < len(t) and (1 <= t[i + n] < 9 or t[i + n] >= 128): n += 1
        o.append(n); o += t[i:i + n]; i += n
    return bytes(o)

def huffrecs():
    """A dictionary with one phrase a byte, plus one compressed phrase; long and short codes."""
    # 7-bit codes for the 64 commonest bytes would be usual; here: 8 bits for all but byte 0xFF, whose slot leads to 9-bit codes
    d1 = b''.join(struct.pack('>I', (((255 - i) << 0) & 0) | 8 | 0x80 | ((255) << 8)) if i > 0 else struct.pack('>I', 9) for i in range(256))
    mins = [0] * 64
    # length 8: codes 1..255, maxcode 255 -> index 255-code ; length 9: codes 0..1, maxcode such that index continues at 255
    mins[2 * 7], mins[2 * 7 + 1] = 1, 255
    mins[2 * 8], mins[2 * 8 + 1] = 0, 256
    h = b'HUFF' + struct.pack('>III', 24, 24, 24 + 1024) + b'\0' * 8
    h += d1 + b''.join(struct.pack('>I', m) for m in mins)
    words = [(bytes([i]), True) for i in range(255)]           # index 0..254 : byte value
    words += [(b'\xff', True), (enc8(b'harbour'), False)]      # index 255 and 256: 9-bit codes 1 and 0
    off = b''; body = b''
    for w, plain in words:
        off += struct.pack('>H', 2 * len(words) + len(body)); body += struct.pack('>H', len(w) | (0x8000 if plain else 0)) + w
    return [h, b'CDIC' + struct.pack('>III', 16, len(words), 9) + off + body]
def bits(s): s += '1' * (-len(s) % 8) if False else '0' * 0; return s
def enc8(t): return bytes(255 - c for c in t)
def huff(t):
    s = ''; i = 0
    while i < len(t):
        if t[i:i + 7] == b'harbour': s += '000000000'; i += 7
        elif t[i] == 255: s += '000000001'; i += 1
        else: s += format(255 - t[i], '08b'); i += 1
    # padding must not look like a code: fewer than 8 bits are left over, which ends the text
    s += '1' * (-len(s) % 8)
    return bytes(int(s[k:k + 8], 2) for k in range(0, len(s), 8))

def mobi(name, raw, pics, how, version=6, drm=0, flows=None, tail=False):
    parts = [raw[i:i + 4096] for i in range(0, len(raw), 4096)]
    f = {1: lambda t: t, 2: palm, 17480: huff}[how]
    # each text record ends in a multibyte note and one index entry, as real books do
    recs = [f(p) + (b'\x00' + b'\x05\x82' if tail else b'') for p in parts]
    flags = 0b11 if tail else 0
    first = 1 + len(recs); hrec = 0xFFFFFFFF; hn = 0
    recs += pics; at = first + len(pics)
    if how == 17480: h = huffrecs(); hrec, hn = at, 2; recs += h; at += 2
    fd = 0xFFFFFFFF
    if flows: fd = at; recs.append(b'FDST' + struct.pack('>II', 12, len(flows)) + b''.join(struct.pack('>II', a, b) for a, b in flows))
    title = 'The Harbour Lamp (Kindle)'.encode()
    ex = b''.join(struct.pack('>II', t, 8 + len(v)) + v for t, v in [(100, b'A. Tester'), (503, title), (201, struct.pack('>I', 0))])
    ex = b'EXTH' + struct.pack('>II', 12 + len(ex), 3) + ex; ex += b'\0' * (-len(ex) % 4)
    h = bytearray(16 + 232)
    struct.pack_into('>HHIHHHH', h, 0, how, 0, len(raw), len(parts), 4096, drm, 0)
    h[16:20] = b'MOBI'
    for o, v in [(20, 232), (24, 2), (28, 65001), (32, 7), (36, version), (84, 16 + 232 + len(ex)), (88, len(title)), (108, first), (112, hrec), (116, hn), (128, 0x40), (192, fd), (196, len(flows or []))]: struct.pack_into('>I', h, o, v)
    struct.pack_into('>H', h, 242, flags)
    recs = [bytes(h) + ex + title + b'\0\0'] + recs
    o = 78 + 8 * len(recs) + 2; tab = b''; k = o
    for i, r in enumerate(recs): tab += struct.pack('>II', k, i); k += len(r)
    open(f'{D}/{name}', 'wb').write(b'Harbour'.ljust(32, b'\0') + struct.pack('>HHIIIIII', 0, 0, 0, 0, 0, 0, 0, 0) + b'BOOKMOBI' + struct.pack('>IIH', 1, 0, len(recs)) + tab + b'\0\0' + b''.join(recs))

pics = [pic(300, 400, 'COVER'), pic(220, 130, 'PIC', 'GIF')]
m6 = ('<html><head><guide><reference type="toc" title="Contents" filepos=@@TOC@@ /></guide></head><body><h1>Chapter One</h1><p width="1em">' + LOREM + '<b>Bold words</b> and “quotes”.</p>' + ''.join(f'<p width="1em">{i}. {LOREM * 4}</p>' for i in range(1, 12)) +
      '<img recindex="00002"/><mbp:pagebreak/>@@C2@@<h1>Chapter Two</h1><p>Русский and Ελληνικά in the harbour.</p><mbp:pagebreak/>@@T@@<p><a filepos=@@P2@@>Second chapter</a></p></body></html>').encode()
for _ in range(1):
    m6 = m6.replace(b'@@TOC@@', b'0000000000').replace(b'@@P2@@', b'0000000000')
    c2 = m6.index(b'@@C2@@'); m6 = m6.replace(b'@@C2@@', b''); t = m6.index(b'@@T@@'); m6 = m6.replace(b'@@T@@', b'')
    m6 = m6.replace(b'filepos=0000000000 /', b'filepos=%010d /' % t).replace(b'<a filepos=0000000000', b'<a filepos=%010d' % c2)
mobi('sample.mobi', m6, pics, 2, tail=True)
mobi('huff.mobi', m6, pics, 17480)
mobi('locked.azw', m6, pics, 2, drm=2)
k1 = '<?xml version="1.0"?><html><head><title>x</title></head><body class="calibre"></body></html><h1 class="c">Chapter One</h1><p class="b">' + LOREM * 5 + '</p><p><span class="strong">Heavy words</span></p><img src="kindle:embed:0002?mime=image/gif"/>'
k2 = '<html><body></body></html><h1>Chapter Two</h1><p>In the harbour.</p>'
kc = '.strong { font-weight: bold } h1.c { text-align: center }'
w = (k1 + k2).encode(); kr = w + kc.encode()
mobi('sample.azw3', kr, pics, 2, version=8, flows=[(0, len(w)), (len(w), len(kr))])

# ---- FictionBook, in the old Russian encoding
fb = f'''<?xml version="1.0" encoding="windows-1251"?><FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink"><description><title-info><author><first-name>Анна</first-name><last-name>Тестова</last-name></author><book-title>Лампа в порту</book-title><coverpage><image l:href="#c.jpg"/></coverpage></title-info></description>
<body><title><p>Лампа в порту</p></title><section><title><p>Глава первая</p><p>Начало</p></title><epigraph><p>Свет виден издалека.</p><text-author>Марта</text-author></epigraph><p>Лампа горела <strong>до утра</strong>, и <emphasis>никто</emphasis> не знал почему.</p><empty-line/><poem><stanza><v>Строка один,</v><v>строка два.</v></stanza></poem><image l:href="#c.jpg"/></section><section><title><p>Глава вторая</p></title><p>Конец.</p></section></body><binary id="c.jpg" content-type="image/jpeg">{base64.b64encode(pic(200, 280, 'FB2')).decode()}</binary></FictionBook>'''.encode('cp1251')
open(f'{D}/sample.fb2', 'wb').write(fb)
with zipfile.ZipFile(f'{D}/packed.fb2.zip', 'w', zipfile.ZIP_DEFLATED) as z: z.writestr('b.fb2', fb)
# ---- comic
with zipfile.ZipFile(f'{D}/comic.cbz', 'w') as z:
    for n, w_, h_ in [(10, 400, 600), (2, 900, 600), (1, 400, 600)]: z.writestr(f'Issue/page{n}.' + ('png' if n == 2 else 'jpg'), pic(w_, h_, f'PAGE {n}', 'PNG' if n == 2 else 'JPEG'))
    z.writestr('Issue/ComicInfo.xml', '<x/>'); z.writestr('__MACOSX/Issue/._page1.jpg', b'x')
open(f'{D}/plain.txt', 'w').write('CHAPTER ONE\n\n' + '\n\n'.join('\n'.join((LOREM * 2)[i:i + 66] for i in range(0, 330, 66)) for _ in range(6)))
