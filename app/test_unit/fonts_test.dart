import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:pdf_editor/state.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('pictures placed on pages', () async {
    final r = PdfImageFinder.findAll(await File('test_unit/fixtures/img.pdf').readAsBytes());
    print('IMAGES $r');
    expect(r[0], hasLength(1));
    final b = r[0]!.first;
    expect(b[0], closeTo(67.5, 1.5));
    expect(b[1], closeTo(52.5, 1.5));
    expect(b[2], closeTo(217.5, 1.5));
    expect(b[3], closeTo(142.5, 1.5));
    expect(PdfImageFinder.findAll(await File('test_unit/fixtures/chrome.pdf').readAsBytes()), isEmpty);
    final os = PdfImageFinder.findAll(await File('test_unit/fixtures/img_objstm.pdf').readAsBytes());
    print('IMAGES objstm $os');
    expect(os[0]!.first[0], closeTo(67.5, 1.5));
    final rl = PdfImageFinder.findAll(await File('test_unit/fixtures/rl.pdf').readAsBytes());
    print('IMAGES reportlab $rl');
    expect(rl[0], hasLength(2));
    expect(rl[0]![0], [closeTo(100, 1), closeTo(252, 1), closeTo(250, 1), closeTo(342, 1)]);
    expect(rl[0]![1], [closeTo(300, 1), closeTo(482, 1), closeTo(400, 1), closeTo(542, 1)]);
    final lo = PdfImageFinder.findAll(await File('test_unit/fixtures/lo_img.pdf').readAsBytes());
    print('IMAGES libreoffice $lo');
    expect(lo[0]!.first[0], closeTo(94, 2));
    expect(lo[0]!.first[1], closeTo(54, 2));
  });
  test('text in different boxes stays apart', () async {
    final bytes = await File('test_unit/fixtures/table.pdf').readAsBytes();
    final edges = PdfImageFinder.findEdges(bytes);
    print('EDGES $edges');
    final d = sf.PdfDocument(inputBytes: bytes);
    final raw = buildLines(sf.PdfTextExtractor(d).extractTextLines(startPageIndex: 0, endPageIndex: 0));
    print('RAW ${raw.map((l) => l.text).toList()}');
    final split = splitAtBorders(raw, edges[0] ?? const []);
    print('SPLIT ${split.map((l) => l.text).toList()}');
    expect(split.map((l) => l.text), containsAll(['Qty 12', 'Price 30', 'Boxed text', 'outside']));
    // chrome output clips with rectangles but draws no borders
    expect(PdfImageFinder.findEdges(await File('test_unit/fixtures/chrome.pdf').readAsBytes()).values.expand((e) => e), isEmpty);
    d.dispose();
  });
  test('font segments', () {
    final f = DocFont('X', Uint8List(0), {0x41, 0x42});
    expect(f.segments('AB CA'), [('AB', true), (' C', false), ('A', true)]);
    expect(f.coversAll('AB'), isTrue);
    expect(f.coversAll('A B'), isFalse);
  });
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
      for (final l in buildLines(lines)) {
        print('$name BUILT "${l.text}" font=${l.font} size=${l.size.toStringAsFixed(1)}');
        if (l.text.contains('Prismark')) expect(l.text, '2026 IMPACT | Prismark: AI Reshapes the Global');
        if (l.text.contains('Substrate')) expect(l.text, 'IC Packaging Substrate Industry — ABF');
        if (l.text.contains('Original')) expect(l.text, 'Original Article By SemiVision Research');
        if (name == 'chrome.pdf' || name == 'skia.pdf' || name == 'scaled.pdf') expect(l.size, closeTo(l.text.contains('Original') ? 13 : 26, 6.6));
      }
      for (final l in lines) {
        print('$name SIZE reported=${l.fontSize} height=${l.bounds.height.toStringAsFixed(2)} used=${plausibleSize(l.fontSize, l.bounds.height).toStringAsFixed(2)} "${l.text}"');
        expect(plausibleSize(l.fontSize, l.bounds.height), lessThan(l.bounds.height * 1.61));
      }
      d.dispose();
      expect(lines, isNotEmpty);
    });
  }
}
