import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/docs.dart';
import 'package:pdf_editor/main.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('password to open: asks, retries, unlocks', (tester) async {
    final s = EditorState();
    final asked = <bool>[];
    s.askPassword = (name, retry) async {
      asked.add(retry);
      return retry ? 'secret' : 'wrong';
    };
    await tester.runAsync(() => s.openPath('test_unit/fixtures/locked.pdf'));
    final src = s.sources.first;
    print('LOCKED asked=$asked prot=${src.protection.label} ${src.protection.method} restr=${src.protection.restrictions}');
    expect(asked, [false, true]);
    expect(src.protection.encrypted, isTrue);
    expect(src.protection.openPassword, isTrue);
    expect(src.protection.method, 'AES-256');
    expect(latin1.decode(src.bytes, allowInvalid: true).contains('/Encrypt'), isFalse);
    expect(s.pages, hasLength(1));
    await tester.runAsync(() => s.clear());
  });

  testWidgets('cancelling the password does not open', (tester) async {
    final s = EditorState()..askPassword = (n, r) async => null;
    Object? err;
    await tester.runAsync(() async {
      try {
        await s.openPath('test_unit/fixtures/locked.pdf');
      } catch (e) {
        err = e;
      }
    });
    print('CANCEL $err');
    expect(err, isNotNull);
    expect(s.hasDoc, isFalse);
  });

  testWidgets('restrictions only: opens without asking, reports what was blocked', (tester) async {
    final s = EditorState()..askPassword = (n, r) async => fail('should not ask');
    await tester.runAsync(() => s.openPath('test_unit/fixtures/restricted.pdf'));
    final p = s.sources.first.protection;
    print('RESTRICTED ${p.label} ${p.method} ${p.restrictions}');
    expect(p.encrypted, isTrue);
    expect(p.openPassword, isFalse);
    expect(p.method, 'AES-128');
    expect(p.restrictions, contains('printing'));
    expect(latin1.decode(s.sources.first.bytes, allowInvalid: true).contains('/Encrypt'), isFalse);
    await tester.runAsync(() => s.clear());
  });

  testWidgets('plain PDF is reported as not protected', (tester) async {
    final s = EditorState();
    await tester.runAsync(() => s.openPath('test_unit/fixtures/img.pdf'));
    expect(s.sources.first.protection.encrypted, isFalse);
    await tester.runAsync(() => s.clear());
  });

  testWidgets('tabs: open in a new tab, close a document, start page lists earlier documents, last folder remembered', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    final img = File('test_unit/fixtures/img.pdf').absolute.path, chrome = File('test_unit/fixtures/chrome.pdf').absolute.path;
    await tester.pumpWidget(PdfEditorApp(args: [img]));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
    }
    final shell = tester.state(find.byType(PdfEditorApp)) as dynamic;
    print('TABS ${shell.tabs.length} hasDoc=${shell.tabs[0].hasDoc} title=${shell.tabs[0].title} pending=${shell.tabs[0].pending} recents=${shell.recents.items.length}');
    for (var i = 0; i < 10 && shell.recents.items.isEmpty; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
    }
    print('TABS2 hasDoc=${shell.tabs[0].hasDoc} recents=${shell.recents.items.length}');
    expect(shell.recents.items.map((r) => r.name), contains('img.pdf'));
    expect(find.text('No password'), findsOneWidget);
    await shell.openInNewTab(path: chrome);
    for (var i = 0; i < 20 && !(shell.tabs.length == 2 && shell.tabs[1].hasDoc && shell.recents.items.length == 2); i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
    }
    expect(find.text('chrome.pdf'), findsWidgets);
    expect(find.text('img.pdf'), findsWidgets);
    expect(shell.recents.lastDir, File(chrome).parent.path);
    // close the current document: the tab shows the documents opened before
    await tester.tap(find.byTooltip('Close document (Ctrl+W)').last);
    for (var i = 0; i < 10 && shell.tabs[1].hasDoc; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.pump();
    expect(find.text('Recent documents'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'chrome.pdf'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'img.pdf'), findsOneWidget);
    // reopen from the list
    await tester.tap(find.widgetWithText(ListTile, 'img.pdf'));
    for (var i = 0; i < 20 && !shell.tabs[1].hasDoc; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
    }
    expect(find.text('Recent documents'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
