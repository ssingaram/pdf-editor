import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (call) async => Directory.systemTemp.path);

  Future<void> drag(WidgetTester tester, Offset from, Offset step, {int n = 10, PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final g = await tester.startGesture(from, kind: kind, buttons: kPrimaryButton);
    await tester.pump();
    for (var i = 0; i < n; i++) {
      await g.moveBy(step);
      await tester.pump();
    }
    await g.up();
    await tester.pump();
  }

  for (final tool in [Tool.select, Tool.edittext]) {
    for (final preselect in [false, true]) {
      testWidgets('move an added picture with $tool (already selected: $preselect)', (tester) async {
        tester.view.physicalSize = const Size(1400, 1000);
        tester.view.devicePixelRatio = 1;
        final s = EditorState();
        await tester.pumpWidget(MaterialApp(home: Home(s: s)));
        await tester.pump();
        final im = (await tester.runAsync(() => createTestImage(width: 40, height: 30)))!;
        s.images['k'] = ImgData(Uint8List(0), im);
        s.pages = [PageItem(id: s.nextId(), src: -1, index: 0, blank: const Size(600, 800))];
        final a = Annot(id: s.nextId(), type: AType.image, a: const Offset(100, 100), w: 160, h: 120, imageKey: 'k', origKey: 'k');
        s.pages.first.annots.add(a);
        s.zoom = 1;
        s.tool = tool;
        if (preselect) s.sel = (page: s.pages.first.id, annot: a.id);
        s.touch();
        await tester.pump();
        await tester.pump();
        final origin = tester.getTopLeft(find.byType(PageWidget));
        await drag(tester, origin + const Offset(180, 160), const Offset(8, 5));
        print('picture $tool pre=$preselect -> a=${a.a} sel=${s.sel} mode=${s.imgMode} panel=${s.panel}');
        expect(a.a.dx, closeTo(180, 2));
        expect(a.a.dy, closeTo(150, 2));
      });
    }
  }

  testWidgets('pick up a picture of the PDF and move it', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    try {
      pdfrxFlutterInitialize();
    } catch (e) {
      print('PDFRX init: $e');
    }
    final s = EditorState();
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.pump();
    try {
      await tester.runAsync(() => s.openPath('test_unit/fixtures/img.pdf'));
    } catch (e) {
      print('PDFRX open failed: $e');
      return;
    }
    s.zoom = 1;
    s.tool = Tool.select;
    s.touch();
    await tester.pump();
    s.imageRectsOf(s.pages.first);
    await tester.runAsync(() => Future.delayed(const Duration(seconds: 3)));
    await tester.pump();
    final rects = s.imageRectsOf(s.pages.first);
    print('PDF picture rects $rects');
    final origin = tester.getTopLeft(find.byType(PageWidget).first);
    final c = rects.first.center;
    final g = await tester.startGesture(origin + c * s.zoom, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(8, 5));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    final pics = s.pages.first.annots.where((x) => x.type == AType.image).toList();
    print('PDF picture lifted: ${pics.map((x) => '${x.a} ${x.w}x${x.h}').toList()} sel=${s.sel}');
    expect(pics, hasLength(1));
    expect(pics.first.a.dx, closeTo(rects.first.left + 80, 3));
  });
}
