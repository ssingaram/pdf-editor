import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:pdf_editor/state.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('system font names', () {
    final idx = SystemFonts.scan(['/usr/share/fonts']);
    print('SYSFONTS ${idx.length} ${idx.keys.where((k) => k.contains('dejavusans')).take(6).toList()}');
  });
  for (final name in ['emb.pdf', 'lo.pdf', 'a.pdf', 'skia.pdf', 'scaled.pdf', 'chrome.pdf', 'nospace.pdf']) {
    test('fonts and text lines in $name', () async {
      final bytes = await File('test_unit/fixtures/$name').readAsBytes();
      final fonts = await PdfFontExtractor.extract(bytes);
      final d = sf.PdfDocument(inputBytes: bytes);
      final lines = sf.PdfTextExtractor(d).extractTextLines(startPageIndex: 0, endPageIndex: 0);
      for (final e in fonts.entries) {
        final f = e.value;
        final pf = f.pdfFont(12);
        print('$name FONT ${e.key} name=${f.name} glyphs=${f.codepoints.length} space=${f.codepoints.contains(32)} '
            'pdfUsable=${pf != null} flutterFamily=${f.family} width("Ae")=${pf?.measureString('Ae').width.toStringAsFixed(2)}');
      }
      // Round trip: redraw every line with its matched document font, save, extract again.
      final out = sf.PdfDocument();
      final page = out.pages.add();
      for (final l in lines) {
        final n = normFontName(l.fontName);
        final key = fonts.keys.where((k) => k == n || k.startsWith(n) || n.startsWith(k)).firstOrNull;
        final f = key == null ? null : fonts[key];
        final covers = f?.covers(l.text) ?? false;
        print('$name LINE "${l.text}" bounds=${l.bounds} font=${l.fontName} size=${l.fontSize} style=${l.fontStyle} match=$key covers=$covers');
        if (f != null && covers) {
          final pf = f.pdfFont(l.fontSize);
          if (pf != null) {
            final w = pf.measureString(l.text).width;
            print('   width original=${l.bounds.width.toStringAsFixed(1)} docfont=${w.toStringAsFixed(1)}');
            page.graphics.drawString(l.text, pf, bounds: Rect.fromLTWH(l.bounds.left, l.bounds.top, 0, 0));
          }
        }
      }
      final saved = Uint8List.fromList(await out.save());
      out.dispose();
      final back = sf.PdfDocument(inputBytes: saved);
      print('$name ROUNDTRIP "${sf.PdfTextExtractor(back).extractText().replaceAll('\n', ' | ')}"');
      back.dispose();
      if (name == 'chrome.pdf' || name == 'nospace.pdf') {
        for (final l in lines.take(3)) {
          final ws = l.wordCollection;
          for (var i = 0; i < ws.length; i++) {
            final w = ws[i];
            final gg = <String>[];
            for (var j = 1; j < w.glyphs.length; j++) {
              gg.add('${w.glyphs[j - 1].text}${w.glyphs[j].text}:${(w.glyphs[j].bounds.left - w.glyphs[j - 1].bounds.right).toStringAsFixed(1)}');
            }
            print('$name GAP word="${w.text}" l=${w.bounds.left.toStringAsFixed(1)} r=${w.bounds.right.toStringAsFixed(1)} ${gg.join(' ')}');
          }
        }
      }
      for (final l in buildLines(lines)) {
        print('$name BUILT "${l.text}" font=${l.font} size=${l.size.toStringAsFixed(1)}');
        if (name == 'nospace.pdf' && l.text.contains('Prismark')) expect(l.text, '2026 IMPACT | Prismark: AI Reshapes the Global');
      }
      for (final l in lines) {
        print('$name SIZE reported=${l.fontSize} height=${l.bounds.height.toStringAsFixed(2)} used=${plausibleSize(l.fontSize, l.bounds.height).toStringAsFixed(2)} "${l.text}"');
        expect(plausibleSize(l.fontSize, l.bounds.height), lessThan(l.bounds.height * 1.06));
      }
      d.dispose();
      expect(lines, isNotEmpty);
    });
  }
}
