import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  String? clip;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
    return null;
  });

  Future<(EditorState, Offset)> open(WidgetTester tester, [String file = 'chrome.pdf']) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    PageRenderer.reset();
    final s = EditorState();
    // installed fonts (as the app does at start-up, here outside the test clock)
    await tester.runAsync(() async {
      for (final n in ['DejaVuSans', 'DejaVuSans-Bold', 'Helvetica-Bold', 'Helvetica']) {
        await SystemFonts.find(n);
      }
    });
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.pump();
    await tester.runAsync(() => s.openPath('test_unit/fixtures/$file'));
    s.zoom = 1;
    s.tool = Tool.select;
    s.touch();
    await tester.pump();
    s.linesOf(s.pages.first);
    s.ensureLines(s.pages.first);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    print('lines: ${s.linesOf(s.pages.first).map((l) => l.text).toList()}');
    return (s, tester.getTopLeft(find.byType(PageWidget).first));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('Normal mode: drag across text selects it, copy and highlight', (tester) async {
    final (s, origin) = await open(tester);
    expect(s.editorMode, isFalse);
    final lines = s.linesOf(s.pages.first);
    final l = lines.firstWhere((x) => x.text.contains('Prismark'));
    print('line "${l.text}" boxes=${l.boxes?.length} len=${l.text.length}');
    final bx = l.charBoxes;
    final i = l.text.indexOf('Prismark'), j = l.text.indexOf(' the');
    final from = Offset(bx[i].left + 1, l.bounds.center.dy), to = Offset(bx[j - 1].right - 1, l.bounds.center.dy);
    final g = await tester.startGesture(origin + from, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump();
    for (var k = 1; k <= 10; k++) {
      await g.moveTo(origin + Offset.lerp(from, to, k / 10)!);
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    final ts = s.textSel!;
    print('selected "${ts.text(lines)}"');
    expect(ts.text(lines), 'Prismark: AI Reshapes');
    expect(s.pages.first.annots, isEmpty, reason: 'Normal mode does not pick up the text');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(clip, 'Prismark: AI Reshapes');
    await tester.tap(find.text('Highlight'));
    await tester.pump();
    expect(s.pages.first.annots.where((a) => a.type == AType.highlight), hasLength(1));
    await finish(tester);
  });

  testWidgets('Normal mode: double-click selects a word, across lines copies with a line break', (tester) async {
    final (s, origin) = await open(tester);
    final lines = s.linesOf(s.pages.first);
    final l = lines.firstWhere((x) => x.text.contains('Substrate'));
    final bx = l.charBoxes;
    final at = origin + Offset(bx[l.text.indexOf('Substrate') + 3].center.dx, l.bounds.center.dy);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(s.textSel!.text(lines), 'Substrate');
    // shift-click on the next line extends the selection
    final l2 = lines.firstWhere((x) => x.text.contains('Original'));
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tapAt(origin + Offset(l2.charBoxes[8].left + .5, l2.bounds.center.dy), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    print('extended "${s.textSel!.text(lines)}"');
    expect(s.textSel!.text(lines), 'Substrate Industry — ABF\nOriginal');
    await finish(tester);
  });

  testWidgets('switching to Editor mode picks up text; Edit text tool only in Editor mode', (tester) async {
    final (s, origin) = await open(tester);
    expect(find.byTooltip('Edit existing text (E)'), findsNothing);
    await tester.tap(find.text('Editor'));
    await tester.pump();
    expect(s.editorMode, isTrue);
    expect(find.byTooltip('Edit existing text (E)'), findsOneWidget);
    final l = s.linesOf(s.pages.first).firstWhere((x) => x.text.contains('Substrate'));
    await tester.tapAt(origin + l.bounds.center, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(s.pages.first.annots.where((a) => a.type == AType.text), hasLength(1));
    await tester.tap(find.text('Normal'));
    await tester.pump();
    expect(s.editorMode, isFalse);
    await finish(tester);
  });

  for (final (file, text, rebuilt) in [('grad.pdf', 'gradient', true), ('chrome.pdf', 'Substrate', false)]) {
    testWidgets('picking up text in $file: background ${rebuilt ? 'rebuilt' : 'plain colour'}, text transparent', (tester) async {
      final (s, origin) = await open(tester, file);
      s.editorMode = true;
      s.touch();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      final l = s.linesOf(s.pages.first).firstWhere((x) => x.text.contains(text));
      await tester.tapAt(origin + l.bounds.center, kind: PointerDeviceKind.mouse);
      for (var i = 0; i < 80 && !s.pages.first.annots.any((x) => x.type == AType.text); i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      final cover = s.pages.first.annots.firstWhere((a) => a.type == AType.whiteout);
      final t = s.pages.first.annots.firstWhere((a) => a.type == AType.text);
      print('$file cover=${cover.color} patch=${cover.imageKey}');
      expect(cover.imageKey != null, rebuilt);
      expect(t.bg, isNull);
      print('$file size original=${l.size} edited=${t.size}');
      expect(t.size, lessThanOrEqualTo(l.size), reason: 'edited text is never bigger than the original');
      await finish(tester);
    });
  }

  testWidgets('new text takes the document font of the nearest text', (tester) async {
    final (s, origin) = await open(tester);
    s.editorMode = true;
    s.tool = Tool.text;
    s.touch();
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    final l = s.linesOf(s.pages.first).firstWhere((x) => x.text.contains('Substrate'));
    await tester.tapAt(origin + Offset(l.bounds.right + 30, l.bounds.center.dy), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 80 && !s.pages.first.annots.any((x) => x.type == AType.text && x.font == 'doc'); i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    final a = s.pages.first.annots.firstWhere((x) => x.type == AType.text);
    final df = s.docFontByKey(a.docFont);
    print('NEW TEXT font=${a.font} key=${a.docFont} name=${df?.name} size=${a.size} bold=${a.bold} line=${l.font} ${l.size}');
    expect(a.font, 'doc');
    expect(df, isNotNull);
    expect(df!.name.toLowerCase().replaceAll(RegExp(r'[^a-z]'), ''), contains('dejavusans'));
    expect(a.size, closeTo(l.size, .5));
    expect(a.size, lessThanOrEqualTo(l.size));
    expect(a.bold, l.bold);
    await finish(tester);
  });

  testWidgets('typing letters the embedded font lacks keeps the document font', (tester) async {
    final (s, origin) = await open(tester);
    s.editorMode = true;
    s.tool = Tool.edittext;
    s.touch();
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    final l = s.linesOf(s.pages.first).firstWhere((x) => x.text.contains('Original'));
    await tester.tapAt(origin + l.bounds.center, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 80 && !s.pages.first.annots.any((x) => x.type == AType.text); i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    final a = s.pages.first.annots.firstWhere((x) => x.type == AType.text);
    expect(a.font, 'doc');
    a.text = '${a.text} QZ Kj';
    await tester.tapAt(origin + const Offset(500, 700), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    final df = s.docFontByKey(a.docFont)!;
    print('AFTER TYPING font=${a.font} name=${df.name} missing=${df.missing(a.text)} fallback=${a.fallback}');
    expect(a.font, 'doc');
    expect(a.fallback, isFalse);
    expect(df.missing(a.text), isEmpty, reason: 'switched to the installed copy of the font');
    await finish(tester);
  });

  testWidgets('every line picked up keeps its size or smaller', (tester) async {
    for (final file in ['chrome.pdf', 'table.pdf', 'img.pdf', 'lo.pdf', 'emb.pdf']) {
      final (s, origin) = await open(tester, file);
      s.editorMode = true;
      s.touch();
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      final lines = s.linesOf(s.pages.first).take(8).toList();
      for (final l in lines) {
        final before = s.pages.first.annots.length;
        await tester.tapAt(origin + l.bounds.center * s.zoom, kind: PointerDeviceKind.mouse);
        for (var i = 0; i < 60 && s.pages.first.annots.length == before; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
          await tester.pump();
        }
        final t = s.pages.first.annots.lastWhere((x) => x.type == AType.text);
        print('SIZE $file "${l.text}" ${l.size} -> ${t.size}');
        expect(t.size, lessThanOrEqualTo(l.size + 1e-9));
        await tester.pump(const Duration(milliseconds: 600)); // not a double-click
      }
      await finish(tester);
    }
  });
}
