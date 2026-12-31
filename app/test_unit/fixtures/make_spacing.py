"""spacing.pdf: lines set with letter spacing, word spacing, horizontal stretch,
kerning and a raised baseline. Run: python3 make_spacing.py font.ttf"""
import io, sys, pikepdf
from pikepdf import Name, Dictionary, Array
from fontTools import subset
from fontTools.ttLib import TTFont
L = ["Letter spaced words in this line", "Justified text has wide spaces here", "Condensed text is eighty percent wide", "Kerned text: AVATAR Total 2025 end"]
f = TTFont(sys.argv[1]); o = subset.Options(); o.layout_features = []; o.glyph_names = False
s = subset.Subsetter(o); s.populate(text="".join(L) + "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"); s.subset(f)
for r in f["name"].names:
    if r.nameID in (1, 4, 6, 16): r.string = "TestSpaced"
b = io.BytesIO(); f.save(b); cm = f.getBestCmap(); upm = f["head"].unitsPerEm
W = [round(f["hmtx"][cm[c]][0] * 1000 / upm) if c in cm else 0 for c in range(32, 127)]
pdf = pikepdf.new(); ff = pdf.make_stream(b.getvalue()); ff.Length1 = len(b.getvalue())
fd = pdf.make_indirect(Dictionary(Type=Name.FontDescriptor, FontName=Name("/ABCDEF+TestSpaced"), Flags=32, StemV=80, ItalicAngle=0, Ascent=939, Descent=-236, CapHeight=729, FontBBox=Array([-200, -300, 1500, 1000]), FontFile2=ff))
font = pdf.make_indirect(Dictionary(Type=Name.Font, Subtype=Name.TrueType, BaseFont=Name("/ABCDEF+TestSpaced"), Encoding=Name.WinAnsiEncoding, FirstChar=32, LastChar=126, Widths=Array(W), FontDescriptor=fd))
c = f"""BT /F1 11 Tf 0.9 Tc 1 0 0 1 50 240 Tm ({L[0]}) Tj 0 Tc
5.5 Tw 1 0 0 1 50 210 Tm ({L[1]}) Tj 0 Tw
80 Tz 1 0 0 1 50 180 Tm ({L[2]}) Tj 100 Tz
1 0 0 1 50 150 Tm [(Kerned text: A) 90 (V) 110 (A) 60 (TAR T) 120 (otal 2025 end)] TJ ET"""
p = pdf.add_blank_page(page_size=(420, 300)); p.Resources = Dictionary(Font=Dictionary(F1=font)); p.Contents = pdf.make_stream(c.encode())
pdf.save("spacing.pdf", object_stream_mode=pikepdf.ObjectStreamMode.disable)
