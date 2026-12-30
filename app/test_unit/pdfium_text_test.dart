import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/cloud_accounts.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/pdfium_text.dart';
import 'package:pdf_editor/state.dart';
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

const want = ['Thin films have a great impact on the modern era, and', 'The field of coatings is defined, again and again, by', 'Keywords: thin films, coatings, deposition'];

Future<Uint8List> file(String n) => File('test_unit/fixtures/$n').readAsBytes();

List<TLine> syncfusion(Uint8List b) {
  final d = sf.PdfDocument(inputBytes: b);
  final l = buildLines(sf.PdfTextExtractor(d).extractTextLines(startPageIndex: 0, endPageIndex: 0));
  d.dispose();
  return l;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  testWidgets('two-byte text in plain strings is read correctly', (tester) async {
    await tester.runAsync(() async {
      final bytes = await file('twobyte.pdf');
      final bad = syncfusion(bytes);
      print('SYNCFUSION READS ${bad.map((l) => l.text.codeUnits.take(24).toList()).toList()}');
      expect(sameText(bad, want.join('\r\n')), isFalse, reason: 'the fault this guards against');
      final s = EditorState();
      await s.openBytes(bytes, 'twobyte.pdf');
      await s.ensureLines(s.pages.first);
      final lines = s.linesOf(s.pages.first);
      print('LINES ${lines.map((l) => '${l.text} ${l.bounds} ${l.size} ${l.font}').toList()}');
      expect(lines.map((l) => l.text), want);
      for (final (i, l) in lines.indexed) {
        expect(l.size, closeTo(12, .01));
        expect(l.font, 'TestSerif');
        expect(l.charBoxes, hasLength(l.text.length));
        expect(l.bounds.left, closeTo(50, .1));
        expect(l.bounds.bottom, closeTo(70 + 20 * i + 3, .1), reason: 'baseline + a quarter of the size');
        expect(l.bounds.right, lessThan(400));
      }
      final df = await s.docFontFor(0, 'TestSerif');
      expect(df, isNotNull);
      expect(df!.coversAll(want[1]), isTrue, reason: 'the font in the file has every letter: ${df.missing(want[1])}');
    });
  });

  testWidgets('PDFium lines sit exactly where the other extractor puts them', (tester) async {
    await tester.runAsync(() async {
      for (final f in ['a.pdf', 'chrome.pdf', 'lo.pdf', 'emb.pdf', 'skia.pdf', 'scaled.pdf', 'table.pdf']) {
        final bytes = await file(f);
        final a = syncfusion(bytes);
        final d = await px.PdfDocument.openData(bytes);
        final b = await pdfiumLines(d, 0);
        final raw = (await d.pages.first.loadText())!.fullText;
        print('$f same=${sameText(a, raw)} PDFIUM ${b.map((l) => '${l.text} ${l.bounds} ${l.size} ${l.font} ${l.bold}').toList()}');
        expect(b, isNotEmpty);
        expect(sameText(a, raw), isTrue, reason: '$f was read correctly before');
        var matched = 0;
        for (final l in b) {
          for (final o in a.where((o) => o.text == l.text)) {
            if ((o.bounds.left - l.bounds.left).abs() > 1 || (o.bounds.top - l.bounds.top).abs() > 5) continue;
            matched++;
            expect(l.bounds.top, closeTo(o.bounds.top, .6), reason: '$f ${l.text}');
            expect(l.bounds.bottom, closeTo(o.bounds.bottom, .6), reason: '$f ${l.text}');
            expect(l.bounds.right, closeTo(o.bounds.right, 2), reason: '$f ${l.text}');
            expect(l.bold, o.bold, reason: '$f ${l.text}');
          }
        }
        expect(matched, greaterThan(0), reason: f);
        await d.dispose();
      }
    });
  });

  testWidgets('deleted text inside a nested form is really removed', (tester) async {
    await tester.runAsync(() async {
      final bytes = await file('twobyte.pdf');
      final d = await px.PdfDocument.openData(bytes);
      final before = await pdfiumLines(d, 0);
      final out = PdfRedactor.redact(bytes, {
        0: [before[1].bounds.inflate(1)]
      });
      final e = await px.PdfDocument.openData(out);
      final after = await pdfiumLines(e, 0);
      print('AFTER ${after.map((l) => l.text).toList()}');
      expect(after.map((l) => l.text), [want[0], want[2]]);
      expect(after[1].bounds.top, closeTo(before[2].bounds.top, .1));
      expect(after[1].bounds.right, closeTo(before[2].bounds.right, .1));
      await d.dispose();
      await e.dispose();
    });
  });

  testWidgets('clicking a line to edit keeps its words and its baseline', timeout: const Timeout(Duration(seconds: 90)), (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    PageRenderer.reset();
    final s = EditorState();
    await tester.runAsync(() => SystemFonts.find('TestSerif')); // before the app starts its own scan on the test clock
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.pump();
    await tester.runAsync(() async {
      await s.openPath('test_unit/fixtures/twobyte.pdf');
      await s.docFontFor(0, 'TestSerif');
    });
    s.zoom = 1;
    s.editorMode = true;
    s.tool = Tool.edittext;
    s.touch();
    await tester.pump();
    // the page asks for its lines on the test clock, PDFium answers on the real one
    for (var i = 0; i < 40 && s.linesOf(s.pages.first).isEmpty; i++) {
      s.ensureLines(s.pages.first);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    }
    final l = s.linesOf(s.pages.first)[1];
    final at = tester.getTopLeft(find.byType(PageWidget).first) + l.bounds.center;
    final g = await tester.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await g.up();
    for (var i = 0; i < 12 && s.pages.first.annots.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    final t = s.pages.first.annots.firstWhere((a) => a.type == AType.text);
    print('EDIT "${t.text}" size=${t.size} at=${t.a} font=${t.font} baseline=${t.a.dy + textBaseline(t, s)}');
    expect(t.text, want[1]);
    expect(t.size, closeTo(12, .1));
    expect(t.a.dy + textBaseline(t, s), closeTo(90, .05), reason: 'same baseline as the original');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  test('a wrong app registration is recognised before opening the browser', () {
    String? g(String id, [String secret = 'GOCSPX-abc']) => CloudSetup.problem(CloudKind.gdrive, id, secret);
    expect(g('123456789012-abcdefgh1234.apps.googleusercontent.com'), isNull);
    expect(g(' 123456789012-abcdefgh1234.apps.googleusercontent.com '), isNull);
    expect(g('abcdefgh1234.apps.googleusercontent.com'), contains('complete'));
    expect(g('pdf-editor-441207'), contains('complete'));
    expect(g('GOCSPX-abcdef'), contains('client secret'));
    expect(g('someone@example.com'), contains('e-mail'));
    expect(g('123456789012-abcdefgh1234.apps.googleusercontent.com', ''), contains('missing'));
    expect(CloudSetup.problem(CloudKind.onedrive, '1a2b3c4d-1234-1234-1234-1a2b3c4d5e6f'), isNull);
    expect(CloudSetup.problem(CloudKind.onedrive, '123-a.apps.googleusercontent.com'), contains('Google'));
  });

  test('a built-in registration replaces a wrong one typed earlier', () {
    const good = {'gdrive.id': '123-abc.apps.googleusercontent.com', 'gdrive.secret': 'GOCSPX-built'};
    String pick(String key, Map<String, String> typed, Map<String, String> built) => CloudSetup.choose(key, (k) => typed[k] ?? '', built);
    const wrong = {'gdrive.id': 'pdf-editor', 'gdrive.secret': 'x'};
    expect(pick('gdrive.id', wrong, good), good['gdrive.id']);
    expect(pick('gdrive.secret', wrong, good), 'GOCSPX-built', reason: 'never one half of each');
    expect(pick('gdrive.id', const {}, good), good['gdrive.id']);
    const own = {'gdrive.id': '9-own.apps.googleusercontent.com', 'gdrive.secret': 'GOCSPX-own'};
    expect(pick('gdrive.secret', own, good), 'GOCSPX-own');
    expect(pick('gdrive.id', wrong, const {}), 'pdf-editor', reason: 'shown for correction');
  });
}
