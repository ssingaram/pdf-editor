import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/convert.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String part(List<int> zip, String name) => utf8.decode(ZipDecoder().decodeBytes(zip).findFile(name)!.content as List<int>);

  testWidgets('export to Word, PowerPoint, Excel, text and HTML', (tester) async {
    final o = ExportOptions()..ocr = false;
    final out = <String, List<int>>{};
    await tester.runAsync(() async {
      for (final name in ['chrome.pdf', 'table.pdf', 'img.pdf']) {
        final pdf = await File('test_unit/fixtures/$name').readAsBytes();
        for (final f in [ExportFormat.word, ExportFormat.powerpoint, ExportFormat.excel, ExportFormat.text, ExportFormat.html]) {
          final (b, ext) = await exportPdf(pdf, f, o, name);
          out['${name.replaceAll('.pdf', '')}.$ext'] = b;
        }
        final (pp, _) = await exportPdf(pdf, ExportFormat.powerpoint, ExportOptions()..slidesAsPictures = true, name);
        out['${name.replaceAll('.pdf', '')}-pictures.pptx'] = pp;
        final (png, e) = await exportPdf(pdf, ExportFormat.png, o, name);
        out['${name.replaceAll('.pdf', '')}.$e'] = png;
      }
    });
    expect(part(out['chrome.docx']!, 'word/document.xml'), contains('Prismark: AI Reshapes the Global'));
    expect(part(out['chrome.pptx']!, 'ppt/slides/slide1.xml'), contains('Prismark'));
    final xl = part(out['table.xlsx']!, 'xl/worksheets/sheet1.xml');
    print('XLSX $xl');
    expect(xl, contains('Price 30'));
    expect(utf8.decode(out['table.txt']!), contains('Qty 12'));
    expect(utf8.decode(out['chrome.txt']!), contains('Original Article By SemiVision Research'));
    expect(part(out['img.docx']!, 'word/_rels/document.xml.rels'), contains('media/image1'));
    expect(utf8.decode(out['img.html']!), contains('data:image/'));
    expect(utf8.decode(out['img.txt']!), contains('Some text before the picture'));
    out.forEach((k, v) => print('EXPORT_FILE $k ${base64Encode(v)} END'));
  });

  test('font family names from PDF font names', () {
    expect(familyName('ABCDEF+TimesNewRomanPS-BoldMT'), 'Times New Roman');
    expect(familyName('ArialMT'), 'Arial');
    expect(familyName('SegoeUI-Bold'), 'Segoe UI');
    expect(familyName('Helvetica-Bold'), 'Arial');
  });
}
