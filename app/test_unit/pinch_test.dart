import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'large_test.dart' show bigPdf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  Future<EditorState> open(WidgetTester tester) async {
    PageRenderer.reset();
    tester.view.physicalSize = const Size(412, 900); // a phone
    tester.view.devicePixelRatio = 1;
    final s = EditorState();
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.runAsync(() async {
      await s.openBytes(await bigPdf(30), 'big.pdf');
      await s.ready();
    });
    s.zoom = .6;
    s.touch();
    await tester.pump();
    return s;
  }

  Finder page(EditorState s, int i) => find.byWidgetPredicate((w) => w is PageWidget && w.page == s.pages[i]);

  /// Where on the screen a point of a page (0..1 of its size) is.
  Offset spot(WidgetTester tester, Finder f, Offset at) {
    final b = tester.renderObject<RenderBox>(f);
    return b.localToGlobal(Offset(b.size.width * at.dx, b.size.height * at.dy));
  }

  Offset rel(WidgetTester tester, Finder f, Offset global) {
    final b = tester.renderObject<RenderBox>(f), l = b.globalToLocal(global);
    return Offset(l.dx / b.size.width, l.dy / b.size.height);
  }

  Future<void> finish(WidgetTester tester, EditorState s) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => s.clear());
  }

  testWidgets('pinch zoom in: smooth, follows the fingers, nothing jumps on release', (tester) async {
    final s = await open(tester);
    final list = tester.widget<ListView>(find.descendant(of: find.byType(Scrollbar), matching: find.byType(ListView)).first);
    list.controller!.jumpTo(3000);
    await tester.pump();
    const mid = Offset(180, 500);
    final target = [for (var i = 0; i < 30; i++) i].firstWhere((i) => page(s, i).evaluate().isNotEmpty && tester.getRect(page(s, i)).contains(mid));
    final f = page(s, target), at = rel(tester, f, mid);
    var rebuilds = 0;
    final a = await tester.startGesture(mid - const Offset(0, 40), pointer: 1);
    final b = await tester.startGesture(mid + const Offset(0, 40), pointer: 2);
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50)); // text of the shown pages finishes loading
    }
    s.addListener(() => rebuilds++);
    for (var i = 1; i <= 30; i++) {
      final off = Offset(0, 40 + i * 4);
      await a.moveTo(mid - off);
      await b.moveTo(mid + off);
      await tester.pump(const Duration(milliseconds: 16));
      expect((spot(tester, f, at) - mid).distance, lessThan(1), reason: 'step $i: the spot stays between the fingers');
    }
    print('PINCH rebuilds while moving: $rebuilds, zoom before release ${s.zoom}');
    expect(rebuilds, 0, reason: 'the app is not rebuilt for every movement');
    final before = tester.getRect(f);
    await a.up();
    await b.up();
    await tester.pump();
    print('PINCH zoom ${s.zoom} rect $before -> ${tester.getRect(f)}');
    expect(s.zoom, closeTo(.6 * 4, .01));
    expect((spot(tester, f, at) - mid).distance, lessThan(1));
    expect((tester.getRect(f).topLeft - before.topLeft).distance, lessThan(1));
    expect((tester.getRect(f).bottomRight - before.bottomRight).distance, lessThan(1));
    expect(s.pinching, isFalse);
    await tester.pump(const Duration(milliseconds: 100));
    expect((spot(tester, f, at) - mid).distance, lessThan(1));
    // one finger scrolls again
    final v = list.controller!.offset;
    await tester.dragFrom(const Offset(200, 600), const Offset(0, -150));
    await tester.pump();
    expect(list.controller!.offset, greaterThan(v + 50));
    await finish(tester, s);
  });

  testWidgets('pinch zoom out fills the screen on the way, moving two fingers moves the page', (tester) async {
    final s = await open(tester);
    s.zoom = 3;
    s.touch();
    await tester.pump();
    final list = tester.widget<ListView>(find.descendant(of: find.byType(Scrollbar), matching: find.byType(ListView)).first);
    list.controller!.jumpTo(9000);
    await tester.pump();
    var rebuilds = 0;
    const mid = Offset(200, 480);
    final a = await tester.startGesture(mid - const Offset(0, 300), pointer: 1);
    final b = await tester.startGesture(mid + const Offset(0, 300), pointer: 2);
    await tester.pump();
    s.addListener(() => rebuilds++);
    Rect? last;
    PageItem? lastPage;
    for (var i = 1; i <= 50; i++) {
      final off = Offset(0, 300 - i * 4.0), m = mid + Offset(0, i * 1.0);
      await a.moveTo(m - off);
      await b.moveTo(m + off);
      await tester.pump(const Duration(milliseconds: 16));
      final w = tester.widgetList<PageWidget>(find.byType(PageWidget)).firstWhere((w) => tester.getRect(find.byWidget(w)).contains(m), orElse: () => tester.widget(find.byType(PageWidget).first));
      final r = tester.getRect(find.byWidget(w));
      if (last != null && identical(lastPage, w.page)) {
        expect((r.top - last.top).abs(), lessThan(90), reason: 'step $i: no jump');
        expect((r.height - last.height).abs(), lessThan(60), reason: 'step $i: size changes smoothly');
      }
      last = r;
      lastPage = w.page;
    }
    print('PINCH OUT layouts: $rebuilds of 50 steps');
    expect(rebuilds, lessThan(15));
    await a.up();
    await b.up();
    await tester.pump();
    expect(s.zoom, closeTo(1, .02));
    expect(tester.takeException(), isNull);
    await finish(tester, s);
  });

  testWidgets('zoom buttons keep the centre of the view in place', (tester) async {
    final s = await open(tester);
    final list = tester.widget<ListView>(find.descendant(of: find.byType(Scrollbar), matching: find.byType(ListView)).first);
    list.controller!.jumpTo(2500);
    await tester.pump();
    final box = tester.getRect(find.byType(Scrollbar).first);
    final i = [for (var i = 0; i < 30; i++) i].firstWhere((i) => page(s, i).evaluate().isNotEmpty && tester.getRect(page(s, i)).contains(box.center));
    final at = rel(tester, page(s, i), box.center);
    for (var k = 0; k < 4; k++) {
      await tester.tap(find.byTooltip('Zoom in (Ctrl +)'));
      await tester.pump();
      expect((spot(tester, page(s, i), at) - box.center).distance, lessThan(1.5), reason: 'press ${k + 1}, in the very next frame');
    }
    await finish(tester, s);
  });
}
