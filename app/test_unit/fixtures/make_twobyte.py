"""twobyte.pdf: text as many publishers write it: two-byte codes in plain ( )
strings, spaces at a high code, an "fi" ligature, blanks inside < >, an entry
for code 0, all inside a form object. Run: python3 make_twobyte.py font.ttf"""
import io, sys, pikepdf
from pikepdf import Name, Dictionary, Array
from fontTools import subset
from fontTools.ttLib import TTFont

LINES = ["Thin films have a great impact on the modern era, and", "The field of coatings is defined, again and again, by", "Keywords: thin films, coatings, deposition"]
f = TTFont(sys.argv[1]); cm = f.getBestCmap()
opt = subset.Options(); opt.retain_gids = False; opt.notdef_outline = True; opt.glyph_names = False; opt.layout_features = []
s = subset.Subsetter(opt); s.populate(text="".join(LINES) + "\ufb01"); s.subset(f)
buf = io.BytesIO(); f.save(buf); cm = f.getBestCmap(); hm = f["hmtx"]; upm = f["head"].unitsPerEm
code = {" ": 0x0231, ",": 0x01F0, ":": 0x01F1, "\ufb01": 0x0119}
for i, c in enumerate(sorted(set("".join(LINES)) - set(code))): code[c] = 0x0003 + i if i < 7 else 0x008A + i
gidmap = bytearray(0x0240 * 2); W = Array()
for c, k in code.items():
    g = f.getGlyphID(cm[ord(c)]); gidmap[2 * k:2 * k + 2] = g.to_bytes(2, "big")
    W.append(k); W.append(Array([round(hm[cm[ord(c)]][0] * 1000 / upm)]))
bf = "\n".join(f"<{k:04X}>< {ord(c):04x}>" for c, k in code.items() if c != "\ufb01")
tu = f"/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n/CMapName /F1+0 def\n/CMapType 2 def\n1 begincodespacerange <0000><0240> endcodespacerange\n{len(code)} beginbfchar\n<0000>< 0000>\n{bf}\nendbfchar\n1 beginbfrange\n<0119><0119>[<00660069>]\nendbfrange\nendcmap CMapName currentdict /CMap defineresource pop end end"
def lit(t):
    b = b"".join(code[c].to_bytes(2, "big") for c in t.replace("fi", "\ufb01"))
    return b"(" + b.replace(b"\\", b"\\\\").replace(b"(", b"\\(").replace(b")", b"\\)").replace(b"\r", b"\\r") + b")"
pdf = pikepdf.new()
ff = pdf.make_stream(buf.getvalue()); ff.Length1 = len(buf.getvalue())
desc = pdf.make_indirect(Dictionary(Type=Name.FontDescriptor, FontName=Name("/ABCDEF+TestSerif"), Flags=6, StemV=0, ItalicAngle=0, Ascent=939, Descent=-236, CapHeight=729, FontBBox=Array([-200, -300, 1500, 1000]), FontFile2=ff))
cid = pdf.make_indirect(Dictionary(Type=Name.Font, Subtype=Name.CIDFontType2, BaseFont=Name("/ABCDEF+TestSerif"), CIDSystemInfo=Dictionary(Registry=pikepdf.String("Adobe"), Ordering=pikepdf.String("Identity"), Supplement=0), FontDescriptor=desc, DW=600, W=W, CIDToGIDMap=pdf.make_stream(bytes(gidmap))))
font = pdf.make_indirect(Dictionary(Type=Name.Font, Subtype=Name.Type0, BaseFont=Name("/ABCDEF+TestSerif"), Encoding=Name("/Identity-H"), DescendantFonts=Array([cid]), ToUnicode=pdf.make_stream(tu.encode())))
c = b"BT /F1 12 Tf\n" + b"".join(b"1 0 0 -1 40 %d Tm [%s] TJ\n" % (60 + 20 * i, lit(t)) for i, t in enumerate(LINES)) + b"ET"
form = pdf.make_stream(c); form.Type = Name.XObject; form.Subtype = Name.Form; form.BBox = Array([0, 0, 400, 200]); form.Resources = Dictionary(Font=Dictionary(F1=font))
p = pdf.add_blank_page(page_size=(420, 300))
p.Resources = Dictionary(XObject=Dictionary(I1=form)); p.Contents = pdf.make_stream(b"q 1 0 0 -1 10 290 cm /I1 Do Q")
pdf.save("twobyte.pdf", object_stream_mode=pikepdf.ObjectStreamMode.disable)
