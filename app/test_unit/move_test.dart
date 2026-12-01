import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  Future<(EditorState, Offset)> setUpEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    final s = EditorState();
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.pump();
    s.pages = [PageItem(id: s.nextId(), src: -1, index: 0, blank: const Size(600, 800))];
    s.zoom = 1;
    s.tool = Tool.select;
    s.touch();
    await tester.pump();
    await tester.pump();
    final origin = tester.getTopLeft(find.byType(PageWidget));
    return (s, origin);
  }

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    for (final type in [AType.text, AType.whiteout, AType.highlight, AType.rect]) {
      testWidgets('select and move $type with $kind', (tester) async {
        final (s, origin) = await setUpEditor(tester);
        final a = Annot(id: s.nextId(), type: type, a: const Offset(100, 100), b: const Offset(250, 140), text: 'Hello world', size: 20);
        s.pages.first.annots.add(a);
        s.touch();
        await tester.pump();
        final grab = origin + (type == AType.rect ? const Offset(100, 120) : const Offset(110, 112)) * s.zoom;
        final g = await tester.startGesture(grab, kind: kind, buttons: kPrimaryButton);
        await tester.pump();
        for (var i = 0; i < 10; i++) {
          await g.moveBy(const Offset(8, 5));
          await tester.pump();
        }
        await g.up();
        await tester.pump();
        print('$type $kind -> sel=${s.sel} a=${a.a} b=${a.b}');
        expect(s.sel?.annot, a.id, reason: 'selected');
        expect(a.a.dx, closeTo(180, 2), reason: 'moved');
        expect(a.a.dy, closeTo(150, 2), reason: 'moved');
      });
    }
  }

  testWidgets('move an edited-text item after leaving the edit tool', (tester) async {
    final (s, origin) = await setUpEditor(tester);
    final a = Annot(id: s.nextId(), type: AType.text, a: const Offset(100, 100), text: 'Edited line', size: 20);
    s.pages.first.annots.add(a);
    s.tool = Tool.edittext;
    s.sel = (page: s.pages.first.id, annot: a.id);
    s.editingText = a.id;
    s.touch();
    await tester.pump();
    // click away to finish editing, then drag the item with the edit tool still active
    await tester.tapAt(origin + const Offset(400, 600));
    await tester.pump();
    final g = await tester.startGesture(origin + const Offset(110, 112), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(8, 5));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    print('edittext-tool drag -> tool=${s.tool} sel=${s.sel} a=${a.a} editing=${s.editingText}');
    expect(a.a.dx, closeTo(180, 2));
    expect(s.sel?.annot, a.id);
    // a plain click on it types into it again
    await tester.tapAt(origin + const Offset(190, 162));
    await tester.pump();
    expect(s.editingText, a.id);
  });

  testWidgets('drawing tools still draw over items', (tester) async {
    final (s, origin) = await setUpEditor(tester);
    s.pages.first.annots.add(Annot(id: s.nextId(), type: AType.text, a: const Offset(100, 100), text: 'Under', size: 20));
    s.tool = Tool.rect;
    s.touch();
    await tester.pump();
    final g = await tester.startGesture(origin + const Offset(110, 112), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(8, 5));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    expect(s.pages.first.annots.length, 2);
  });

  testWidgets('drag the frame of text being edited to move it, still editing', (tester) async {
    final (s, origin) = await setUpEditor(tester);
    final a = Annot(id: s.nextId(), type: AType.text, a: const Offset(100, 100), text: 'Edited line', size: 20);
    s.pages.first.annots.add(a);
    s.sel = (page: s.pages.first.id, annot: a.id);
    s.editingText = a.id;
    s.touch();
    await tester.pump();
    await tester.pump();
    final box = tester.getTopLeft(find.byType(InlineText));
    print('inline at ${box - origin}');
    final g = await tester.startGesture(box + const Offset(6, 6), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(4, 2));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    print('frame drag -> a=${a.a} editing=${s.editingText}');
    expect(s.editingText, a.id);
    expect(a.a.dx, greaterThan(125));
    expect(a.a.dy, greaterThan(110));
  });
}
