import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/export.dart';
import 'package:pdf_editor/files.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

/// A long document: [n] pages of text with incompressible data, the last one
/// landscape, and a form field on page 3.
Future<Uint8List> bigPdf(int n) async {
  final d = sf.PdfDocument();
  d.compressionLevel = sf.PdfCompressionLevel.none;
  final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 12);
  for (var i = 0; i < n; i++) {
    if (i == n - 1) {
      d.pageSettings.orientation = sf.PdfPageOrientation.landscape;
      d.pageSettings.margins.all = 0;
      final sec = d.sections!.add();
      sec.pageSettings = sf.PdfPageSettings(const Size(400, 900), sf.PdfPageOrientation.landscape);
      sec.pages.add().graphics.drawString('Last page', font, bounds: const Rect.fromLTWH(40, 40, 300, 20));
      continue;
    }
    final g = d.pages.add().graphics;
    g.drawString('Page number ${i + 1} starts here', font, bounds: const Rect.fromLTWH(40, 40, 400, 20));
    for (var k = 0; k < 40; k++) {
      g.drawString('Row $k of page ${i + 1}: some text to make the file larger ${i * k}', font, bounds: Rect.fromLTWH(40, 70 + k * 15, 460, 15));
    }
  }
  d.form.fields.add(sf.PdfTextBoxField(d.pages[2], 'who', const Rect.fromLTWH(100, 700, 200, 20), text: 'Suresh'));
  final b = Uint8List.fromList(await d.save());
  d.dispose();
  return b;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  testWidgets('large file: first page at once, the rest, its fields and text in the background', (tester) async {
    await tester.runAsync(() async {
      final bytes = await bigPdf(400);
      print('LARGE ${bytes.length} bytes');
      expect(bytes.length, greaterThan(EditorState.workerFrom));
      final s = EditorState();
      final w = Stopwatch()..start();
      await s.openBytes(bytes, 'big.pdf');
      print('LARGE opened in ${w.elapsedMilliseconds} ms, all ready=${s.isReady}');
      expect(s.pages, hasLength(400));
      expect(s.sources.first.worker, isNotNull);
      await s.ready();
      print('LARGE complete in ${w.elapsedMilliseconds} ms');
      expect(s.isReady, isTrue);
      expect(s.sources.first.fields.map((f) => (f.name, f.page, f.value)), [('who', 2, 'Suresh')]);
      expect(s.viewSize(s.pages.last).width, closeTo(900, 1));
      w.reset();
      await s.ensureLines(s.pages[250]);
      print('LARGE text of page 251 in ${w.elapsedMilliseconds} ms: ${s.linesOf(s.pages[250]).first.text}');
      expect(s.linesOf(s.pages[250]).first.text, 'Page number 251 starts here');
      expect(s.linesOf(s.pages[250]), hasLength(41));
      final im = await PageRenderer.render(s, s.pages.last, 256);
      expect(im!.width, 256);
      expect(im.height, closeTo(256 * 400 / 900, 2));
      im.dispose();
      expect(await PageRenderer.render(s, s.pages[300], 256, wanted: () => false), isNull, reason: 'pages scrolled past are skipped');
      s.pages[1].rot = 1;
      final out = await buildPdf(s, s.pages);
      final t = EditorState();
      await t.openBytes(out, 'saved.pdf');
      await t.ready();
      expect(t.pages, hasLength(400));
      expect(t.viewSize(t.pages.last).width, closeTo(900, 1));
      await t.clear();
      // closing while still loading is fine
      final u = EditorState();
      await u.openBytes(bytes, 'big.pdf');
      final pending = u.ensureLines(u.pages.first);
      await u.clear();
      await pending;
      expect(u.lines, isEmpty);
      await s.clear();
    });
  });

  testWidgets('the same text is found with and without the background reader', (tester) async {
    await tester.runAsync(() async {
      for (final f in ['chrome.pdf', 'lo.pdf', 'table.pdf', 'emb.pdf', 'img_objstm.pdf']) {
        final a = EditorState();
        await a.openPath('test_unit/fixtures/$f');
        EditorState.workerFrom = 0;
        final b = EditorState();
        await b.openPath('test_unit/fixtures/$f');
        EditorState.workerFrom = 1 << 20;
        await b.ready();
        await a.ensureLines(a.pages.first);
        await b.ensureLines(b.pages.first);
        List<(String, Rect, double)> t(EditorState s) => [for (final l in s.linesOf(s.pages.first)) (l.text, l.bounds, l.size)];
        expect(t(b), t(a), reason: f);
        a.imageRectsOf(a.pages.first);
        b.imageRectsOf(b.pages.first);
        await Future<void>.delayed(const Duration(milliseconds: 700));
        expect(b.imageRectsOf(b.pages.first), a.imageRectsOf(a.pages.first), reason: f);
        for (final l in a.linesOf(a.pages.first).take(3)) {
          expect((await b.docFontFor(0, l.font))?.name, (await a.docFontFor(0, l.font))?.name, reason: f);
        }
        await a.clear();
        await b.clear();
      }
    });
  });

  testWidgets('jumping through a long document keeps every shown page intact', (tester) async {
    PageRenderer.reset();
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    final s = EditorState();
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.runAsync(() async {
      await s.openBytes(await bigPdf(200), 'big.pdf');
      await s.ready();
    });
    await tester.pump();
    final list = find.descendant(of: find.byType(Scrollbar), matching: find.byType(ListView)).first;
    final c = tester.widget<ListView>(list).controller!;
    for (final at in [0.0, .5, 1.0, .2, 0.0]) {
      c.jumpTo(c.position.maxScrollExtent * at);
      await tester.pump();
      bool shown() => tester.widgetList<RawImage>(find.descendant(of: find.byType(PageWidget), matching: find.byType(RawImage))).where((i) => i.image != null).length >= find.byType(PageWidget).evaluate().length;
      for (var i = 0; i < 40 && !shown(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(shown(), isTrue, reason: 'pages at $at are drawn');
      expect(tester.takeException(), isNull);
      expect(find.byType(PageWidget).evaluate().length, lessThan(8));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => s.clear());
  });

  test('files that are missing or not downloaded yet give a clear message', () async {
    final d = await Directory.systemTemp.createTemp();
    final e = await File('${d.path}/empty.pdf').create();
    await expectLater(readPdfFile(e.path), throwsA(isA<FileProblem>().having((x) => x.message, 'message', contains('hasn’t downloaded'))));
    await expectLater(readPdfFile('${d.path}/gone.pdf'), throwsA(isA<FileProblem>().having((x) => x.message, 'message', contains('isn’t there'))));
    final big = await File('${d.path}/big.bin').writeAsBytes(Uint8List(9 << 20)..[9000000] = 7);
    final got = await readPdfFile(big.path);
    expect((got.length, got[9000000]), (9 << 20, 7));
    await d.delete(recursive: true);
  });

  test('a document handed over by Android is read from its temporary file, which is removed', () async {
    final d = await Directory.systemTemp.createTemp();
    final f = await File('${d.path}/doc.pdf').writeAsBytes([1, 2, 3]);
    final p = await fromAndroid({'path': f.path, 'name': 'x.pdf', 'uri': 'content://a/1'});
    expect((p!.name, p.uri, p.bytes!.length), ('x.pdf', 'content://a/1', 3));
    expect(f.existsSync(), isFalse);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(openChannel, (call) async => throw PlatformException(code: 'read', message: 'No connection'));
    await expectLater(androidOpen('content://a/1'), throwsA(isA<FileProblem>().having((x) => x.message, 'message', 'No connection')));
    expect(fileProgress.value, isNull);
    await d.delete(recursive: true);
  });
}
