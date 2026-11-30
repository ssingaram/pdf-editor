import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final name in ['emb.pdf', 'lo.pdf', 'a.pdf']) {
    test('fonts and text lines in $name', () async {
      final bytes = await File('test_unit/fixtures/$name').readAsBytes();
      final fonts = await PdfFontExtractor.extract(bytes);
      for (final e in fonts.entries) {
        final f = e.value;
        final pf = f.pdfFont(12);
        // ignore: avoid_print
        print('$name font ${e.key} name=${f.name} glyphs=${f.codepoints.length} pdfUsable=${pf != null} flutterFamily=${f.family} '
            'width("Hello")=${pf?.measureString('Hello').width.toStringAsFixed(2)}');
      }
      final d = sf.PdfDocument(inputBytes: bytes);
      final lines = sf.PdfTextExtractor(d).extractTextLines(startPageIndex: 0, endPageIndex: 0);
      for (final l in lines) {
        final n = normFontName(l.fontName);
        // ignore: avoid_print
        print('$name line "${l.text}" bounds=${l.bounds} font=${l.fontName} norm=$n size=${l.fontSize} style=${l.fontStyle} match=${fonts.containsKey(n) || fonts.keys.any((k) => k.startsWith(n) || n.startsWith(k))}');
      }
      d.dispose();
      expect(lines, isNotEmpty);
    });
  }
}
