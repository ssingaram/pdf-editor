import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/edit_text.dart';
import 'package:pdf_editor/export.dart';
import 'package:pdf_editor/fonts.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/pdfium_text.dart';
import 'package:pdf_editor/state.dart';
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

typedef Ch = ({String c, double x, double w, double base, double size});

/// Every letter in the file: where it is, how wide and how big, by line.
Future<List<List<Ch>>> letters(Uint8List b) async {
  final d = await px.PdfDocument.openData(b);
  final out = <int, List<Ch>>{};
  for (final l in await pdfiumLines(d, 0)) {
    for (final (i, r) in l.charBoxes.indexed) {
      if (l.text[i].trim().isEmpty) continue;
      final base = l.bounds.bottom - l.size * .25;
      (out[(base / 5).round()] ??= []).add((c: l.text[i], x: r.left, w: r.width, base: base, size: l.size));
    }
  }
  await d.dispose();
  final keys = out.keys.toList()..sort();
  return [for (final k in keys) out[k]!..sort((a, b) => a.x.compareTo(b.x))];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  Future<EditorState> open(WidgetTester tester, String file) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    PageRenderer.reset();
    final s = EditorState();
    await tester.runAsync(() => SystemFonts.find('TestSpaced'));
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.pump();
    await tester.runAsync(() => s.openPath('test_unit/fixtures/$file'));
    s.zoom = 1;
    s.editorMode = true;
    s.touch();
    for (var i = 0; i < 40 && s.linesOf(s.pages.first).isEmpty; i++) {
      s.ensureLines(s.pages.first);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    }
    await tester.pump();
    return s;
  }

  Future<Annot> pick(WidgetTester tester, EditorState s, TLine l) async {
    final before = {for (final a in s.pages.first.annots) a.id};
    final at = tester.getTopLeft(find.byType(PageWidget).first) + l.bounds.center;
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    bool found() => s.pages.first.annots.any((a) => a.type == AType.text && !before.contains(a.id));
    for (var i = 0; i < 60 && !found(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pump(const Duration(milliseconds: 600)); // not a double-click
    return s.pages.first.annots.firstWhere((a) => a.type == AType.text && !before.contains(a.id));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  void same(List<Ch> got, List<Ch> want, {double dx = 0, String why = ''}) {
    expect(got.map((c) => c.c).join(), want.map((c) => c.c).join(), reason: why);
    for (final (i, g) in got.indexed) {
      final w = want[i];
      expect(g.x, closeTo(w.x + dx, .16), reason: '$why: place of "${g.c}" ($i)');
      expect(g.w, closeTo(w.w, .08), reason: '$why: width of "${g.c}" ($i)');
      expect(g.base, closeTo(w.base, .05), reason: '$why: baseline of "${g.c}" ($i)');
      expect(g.size, closeTo(w.size, .02), reason: '$why: size of "${g.c}" ($i)');
    }
  }

  testWidgets('a line that is only selected leaves the page as it was', timeout: const Timeout(Duration(seconds: 90)), (tester) async {
    final s = await open(tester, 'spacing.pdf');
    final orig = (await tester.runAsync(() => letters(s.sources.first.bytes)))!;
    final p = s.pages.first;
    for (final l in s.linesOf(p).toList()) {
      final a = await pick(tester, s, l);
      final o = a.orig;
      print('PICK "${a.text}" size=${a.size} hs=${o?.hs} ls=${o?.ls} ws=${o?.ws} font=${o?.font}');
      expect(o, isNotNull, reason: l.text);
      expect(coverOf(p, p.annots.firstWhere((w) => w.id == a.link), s), isNull);
    }
    final o = [for (final a in p.annots) if (a.orig != null) a.orig!];
    expect(o[0].ls, closeTo(.9, .02));
    expect(o[1].ws, closeTo(5.5, .1));
    expect(o[2].hs, closeTo(.8, .005));
    expect(o[3].hs, 1);
    final out = (await tester.runAsync(() async => letters(await buildPdf(s, s.pages))))!;
    for (final (i, l) in out.indexed) {
      same(l, orig[i], why: 'line $i untouched');
    }
    await close(tester);
  });

  testWidgets('a moved line is redrawn exactly like the original', timeout: const Timeout(Duration(seconds: 90)), (tester) async {
    final s = await open(tester, 'spacing.pdf');
    final orig = (await tester.runAsync(() => letters(s.sources.first.bytes)))!;
    for (final l in s.linesOf(s.pages.first).toList()) {
      (await pick(tester, s, l)).shift(const Offset(30, 0));
    }
    final out = (await tester.runAsync(() async => letters(await buildPdf(s, s.pages))))!;
    expect(out, hasLength(orig.length));
    for (final (i, l) in out.indexed) {
      same(l, orig[i], dx: 30, why: 'line $i moved');
    }
    await close(tester);
  });

  testWidgets('changing a word leaves the rest of the line in place', timeout: const Timeout(Duration(seconds: 90)), (tester) async {
    final s = await open(tester, 'spacing.pdf');
    final orig = (await tester.runAsync(() => letters(s.sources.first.bytes)))!;
    final p = s.pages.first;
    const swap = [('words', 'letters'), ('wide', 'big'), ('eighty', 'some'), ('2025', '2026')];
    for (final (i, l) in s.linesOf(p).toList().indexed) {
      final a = await pick(tester, s, l);
      a.text = a.text.replaceFirst(swap[i].$1, swap[i].$2);
      final g = layoutLine(a, s)!;
      final c = coverOf(p, p.annots.firstWhere((w) => w.id == a.link), s)!;
      print('EDIT "${a.text}" redrawn="${a.text.substring(g.from, g.to)}" cover=$c');
      expect(c.left, greaterThan(l.bounds.left + 5), reason: 'the words before stay');
      expect(c.height, closeTo(13, .1), reason: 'covers the full height of the letters');
    }
    // same width: the words after it stay too
    final last = p.annots.lastWhere((a) => a.type == AType.text);
    final g = layoutLine(last, s)!;
    expect(last.text.substring(g.from, g.to), '2026');
    final bytes = (await tester.runAsync(() => buildPdf(s, s.pages)))!;
    final out = (await tester.runAsync(() => letters(bytes)))!;
    for (final (i, l) in out.indexed) {
      final (was, now) = swap[i];
      final t = orig[i].map((c) => c.c).join(), at = t.indexOf(was);
      expect(l.map((c) => c.c).join(), t.replaceFirst(was, now));
      same(l.sublist(0, at), orig[i].sublist(0, at), why: 'line $i before');
      final after = orig[i].sublist(at + was.length), got = l.sublist(at + now.length);
      same(got, after, dx: got.first.x - after.first.x, why: 'line $i after');
      for (final c in l.sublist(at, at + now.length)) {
        expect(c.base, closeTo(orig[i].first.base, .05), reason: 'new letters on the line');
        expect(c.size, closeTo(orig[i].first.size, .02), reason: 'new letters as big');
      }
      // the gaps on both sides of the new word are the line's own
      double gap(List<Ch> x, int k) => x[k].x - x[k - 1].x - x[k - 1].w;
      expect(gap(l, at), closeTo(gap(orig[i], at), .2), reason: 'line $i gap before');
      expect(gap(l, at + now.length), closeTo(gap(orig[i], at + was.length), .2), reason: 'line $i gap after');
    }
    // opened again, each line can still be picked up as one
    final d = sf.PdfDocument(inputBytes: bytes);
    final again = buildLines(sf.PdfTextExtractor(d).extractTextLines(startPageIndex: 0, endPageIndex: 0));
    d.dispose();
    expect({for (final l in again) l.text}, {for (final a in p.annots) if (a.type == AType.text) a.text});
    print('REOPENED ${again.map((l) => '"${l.text}" ${l.font}').toList()}');
    await close(tester);
  });

  testWidgets('typing shows every unchanged letter where it was', timeout: const Timeout(Duration(seconds: 90)), (tester) async {
    final s = await open(tester, 'spacing.pdf');
    final a = await pick(tester, s, s.linesOf(s.pages.first)[1]);
    s.editingText = a.id;
    s.touch();
    await tester.pump();
    final ed = tester.state<EditableTextState>(find.descendant(of: find.byType(InlineText), matching: find.byType(EditableText)));
    final ro = ed.renderEditable;
    double at(int i) => ro.localToGlobal(ro.getLocalRectForCaret(TextPosition(offset: i)).topLeft).dx;
    final x0 = tester.getTopLeft(find.byType(PageWidget).first).dx;
    print('TYPING start=${at(0) - x0 - a.a.dx} end=${at(a.text.length) - x0 - a.a.dx} want=${a.orig!.x.last}');
    for (final i in [0, 5, 10, 15, 25, a.text.length]) {
      expect(at(i) - x0 - a.a.dx, closeTo(a.orig!.x[i], 1.2), reason: 'letter $i while typing');
    }
    await close(tester);
  });
}
