import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:pdf_editor/state.dart';
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

List<TLine> linesOf(Uint8List b) {
  final d = sf.PdfDocument(inputBytes: b);
  final l = buildLines(sf.PdfTextExtractor(d).extractTextLines(startPageIndex: 0, endPageIndex: 0));
  d.dispose();
  return l;
}

/// Box of [word] inside the line that contains it.
Rect wordBox(List<TLine> lines, String word) {
  final l = lines.firstWhere((x) => x.text.contains(word));
  final i = l.text.indexOf(word), bx = l.charBoxes;
  return Rect.fromLTRB(bx[i].left, l.bounds.top, bx[i + word.length - 1].right, l.bounds.bottom);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (file, gone, kept) in [
    ('chrome.pdf', 'Prismark:', ['2026 IMPACT', 'Reshapes the Global', 'Substrate']),
    ('lo.pdf', 'SR-2291', ['Service Report', 'Engineer notes']),
    ('table.pdf', 'Qty 12', ['Price 30', 'Boxed text']),
    ('emb.pdf', 'Evatec', ['Invoice number 1001', 'TOTAL DUE']),
  ]) {
    test('deleting "$gone" removes it from $file and leaves the rest in place', () async {
      final pdf = await File('test_unit/fixtures/$file').readAsBytes();
      final before = linesOf(pdf);
      final r = wordBox(before, gone);
      final out = PdfRedactor.redact(pdf, {0: [r.inflate(.5)]});
      expect(out.length, greaterThan(pdf.length));
      final after = linesOf(out);
      final all = after.map((l) => l.text).join('\n');
      print('$file AFTER: ${after.map((l) => l.text).toList()}');
      expect(all.contains(gone), isFalse);
      for (final k in kept) {
        expect(all.replaceAll(' ', ''), contains(k.replaceAll(' ', '')));
        final w = k.split(' ').last;
        final b0 = wordBox(before, w), b1 = wordBox(after, w);
        expect((b0.left - b1.left).abs(), lessThan(.6), reason: '"$w" stays where it was');
        expect((b0.top - b1.top).abs(), lessThan(.6));
      }
      if (file == 'chrome.pdf') print('REDACTED_PDF ${base64Encode(out)} END');
    });
  }

  test('a covered picture is removed; pictures elsewhere stay', () async {
    for (final file in ['img.pdf', 'img_objstm.pdf', 'rl.pdf']) {
      final pdf = await File('test_unit/fixtures/$file').readAsBytes();
      final before = PdfImageFinder.findAll(pdf)[0]!;
      final b = before.first;
      final out = PdfRedactor.redact(pdf, {0: [Rect.fromLTRB(b[0] - 1, b[1] - 1, b[2] + 1, b[3] + 1)]});
      final after = PdfImageFinder.findAll(out)[0] ?? const [];
      print('$file pictures ${before.length} -> ${after.length}');
      expect(after.length, before.length - 1);
    }
  });

  testWidgets('the result opens and renders', (tester) async {
    await tester.runAsync(() async {
      for (final file in ['chrome.pdf', 'img_objstm.pdf']) {
        final pdf = await File('test_unit/fixtures/$file').readAsBytes();
        final b = PdfImageFinder.findAll(pdf)[0];
        final r = b == null ? wordBox(linesOf(pdf), 'Prismark:') : Rect.fromLTRB(b.first[0], b.first[1], b.first[2], b.first[3]);
        final out = PdfRedactor.redact(pdf, {0: [r]});
        final d = await px.PdfDocument.openData(out);
        expect(d.pages.length, 1);
        final im = await d.pages[0].render(width: 200, height: 280, fullWidth: 200, fullHeight: 280);
        expect(im, isNotNull);
        im!.dispose();
        await d.dispose();
      }
    });
  });
}
