import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/book.dart';
import 'package:pdf_editor/book_pdf.dart';
import 'package:pdf_editor/files.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

Uint8List fixture(String n) => File('test_unit/fixtures/books/$n').readAsBytesSync();
Book read(String n) => readBook(fixture(n), bookKind(fixture(n), n)!, n);
String textOf(Book b) => b.blocks.map((x) => x is Para ? x.text : x is BTable ? x.rows.map((r) => r.map((c) => c.text).join('|')).join('\n') : '').join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  test('EPUB: order, styles, pictures, tables, both kinds of contents', () {
    final b = read('sample.epub');
    expect((b.title, b.author), ('The Harbour Lamp', 'A. Tester'));
    expect(b.toc.map((t) => (t.title, t.level)), [('Chapter One', 0), ('Chapter Two', 0), ('A section', 1)]);
    expect(read('old.epub').toc.map((t) => t.title), ['Old One', 'Old Two']);
    final t = textOf(b);
    expect(t.indexOf('Chapter One'), lessThan(t.indexOf('Chapter Two')));
    expect(t, isNot(contains('INVISIBLE')));
    expect(t, contains('Ελληνικά, Русский, ĄĆĘŁŃÓŚŹŻ, “quotes” — dash… cooperate.'));
    expect((b.blocks.first as Pic).full, isTrue, reason: 'the cover fills a page');
    expect(b.blocks.whereType<Pic>(), hasLength(2));
    final p = b.blocks.whereType<Para>().firstWhere((p) => p.text.startsWith('The lamp'));
    expect([for (final r in p.runs) if (r.bold || r.italic) (r.text, r.bold, r.italic)], [('Bold words', true, false), ('slanted words', false, true), ('both', true, true)]);
    expect(p.runs.any((r) => r.rise > 0 && r.text == '1'), isTrue);
    expect(p.indent, 0);
    expect(b.blocks.whereType<Para>().firstWhere((p) => p.text.startsWith('1. ')).indent, 1.5);
    expect(b.blocks.whereType<Para>().where((p) => p.bullet != null).map((p) => (p.bullet, p.text)), [('•', 'first item'), ('•', 'second item'), ('1.', 'inner one'), ('2.', 'inner two')]);
    expect(b.blocks.whereType<BTable>().single.rows, hasLength(3));
    expect(b.blocks.whereType<Para>().firstWhere((p) => p.pre).text, 'def add(a, b):\n    return a + b');
  });

  test('Kindle: MOBI with both compressions, AZW3', () {
    final b = read('sample.mobi');
    expect((b.title, b.author), ('The Harbour Lamp (Kindle)', 'A. Tester'));
    expect(textOf(b), contains('Русский and Ελληνικά in the harbour.'));
    expect(textOf(b), contains('11. The lamp in the harbour office burned until morning'));
    expect(textOf(b), isNot(contains('\u0005')));
    expect(b.blocks.whereType<Pic>(), hasLength(2));
    expect(b.toc.map((t) => t.title), ['Second chapter']);
    expect(textOf(read('huff.mobi')), textOf(b));
    final k = read('sample.azw3');
    expect(k.toc.map((t) => t.title), ['Chapter One', 'Chapter Two']);
    expect(k.blocks.whereType<Para>().firstWhere((p) => p.text == 'Heavy words').runs.single.bold, isTrue);
    expect(textOf(k), isNot(contains('font-weight')));
  });

  test('FictionBook in Russian, zipped or not; text; comics in page order', () {
    for (final n in ['sample.fb2', 'packed.fb2.zip']) {
      final b = read(n);
      expect((b.title, b.author), ('Лампа в порту', 'Анна Тестова'));
      expect(textOf(b), contains('Лампа горела до утра, и никто не знал почему.'));
      expect(b.toc.map((t) => t.title), ['Лампа в порту', 'Глава первая Начало', 'Глава вторая']);
    }
    final t = read('plain.txt');
    expect(t.blocks.whereType<Para>().first.heading, 2);
    expect(t.blocks, hasLength(7), reason: 'hand-broken lines are joined');
    expect(read('comic.cbz').blocks, hasLength(3));
    expect((['p10', 'p2', 'P1']..sort(naturalOrder)), ['P1', 'p2', 'p10']);
  });

  test('RAR (old, new, text packing) and 7z comics give the same pages', () {
    final want = read('rar5.cbr').blocks.cast<Pic>().map((p) => base64.encode(p.bytes)).toList();
    expect(want, hasLength(3));
    for (final n in ['rar4.cbr', 'rar4_ppmd.cbr', 'comic.cb7']) {
      expect(read(n).blocks.cast<Pic>().map((p) => base64.encode(p.bytes)).toList(), want, reason: n);
    }
  });

  test('KFX: text, looks, lists, table, picture and contents', () {
    final b = read('sample.kfx'), t = textOf(b);
    expect((b.title, b.author), ('The Harbour Lamp', 'A. Tester'));
    expect(b.toc.map((t) => t.title), ['Old One', 'Old Two']);
    expect(t, contains('Ελληνικά, Русский, ĄĆĘŁŃÓŚŹŻ, “quotes” — dash… cooperate.'));
    expect(b.blocks.whereType<Para>().where((p) => p.heading > 0).map((p) => (p.text.trim(), p.heading)), [('Chapter One', 1), ('Chapter Two', 1), ('A section', 2)]);
    final p = b.blocks.whereType<Para>().firstWhere((p) => p.text.startsWith('The lamp'));
    expect([for (final r in p.runs) if (r.bold || r.italic) (r.text, r.bold, r.italic)], [('Bold words', true, false), ('slanted words', false, true), ('both', true, true)]);
    expect(b.blocks.whereType<Para>().where((p) => p.bullet != null).map((p) => (p.bullet, p.text.trim())), [('•', 'first item'), ('•', 'second item'), ('1.', 'inner one'), ('2.', 'inner two')]);
    expect(b.blocks.whereType<BTable>().single.rows.map((r) => r.first.text.trim()), ['Part', 'Pump', 'Valve']);
    expect(b.blocks.whereType<Pic>(), hasLength(1));
  });

  test('copy-protected and unsupported books say so; PDFs and other files are left alone', () {
    Matcher says(String s) => throwsA(isA<FileProblem>().having((e) => e.message, 'message', contains(s)));
    expect(() => read('locked.epub'), says('copy-protected'));
    expect(() => read('locked.azw'), says('copy-protected'));
    expect(() => read('locked.kfx'), says('copy-protected'));
    expect(() => read('locked.cbr'), says('password'));
    expect(() => read('locked.cb7'), says('password'));
    expect(() => bookKind(Uint8List.fromList([0xEA, 0x44, 0x52, 0x4D, 0x49, 0x4F, 0x4E, 0xEE]), 'x.kfx'), says('copy-protected'));
    for (final n in ['rar5.cbr', 'comic.cb7', 'sample.kfx']) {
      expect(() => readBook(Uint8List.sublistView(fixture(n), 0, 5000), bookKind(fixture(n), n)!, n), throwsA(isA<FileProblem>()), reason: 'cut off: $n');
    }
    expect(() => bookKind(Uint8List.fromList([1, 2, 3, 4]), 'x.epub'), says('damaged'));
    expect(bookKind(File('test_unit/fixtures/chrome.pdf').readAsBytesSync(), 'x.epub'), isNull, reason: 'the content decides');
    expect(bookKind(Uint8List.fromList(ascii.encode('Rar!....')), 'x.cbr'), BookKind.packedComic);
    expect((docBase('A book.fb2.zip'), docBase('x.PDF'), isReadable('a.azw3'), isReadable('a.docx')), ('A book', 'x', true, false));
  });

  testWidgets('books open as pages with contents, text size and a safe Save', (tester) async {
    await tester.runAsync(() async {
      for (final n in ['sample.epub', 'sample.mobi', 'sample.azw3', 'sample.fb2', 'comic.cbz', 'plain.txt', 'sample.kfx', 'rar4.cbr', 'sample.djvu']) {
        final w = Stopwatch()..start();
        final s = EditorState();
        await s.openPath('test_unit/fixtures/books/$n');
        await s.ready();
        print('BOOK $n ${s.pages.length} pages in ${w.elapsedMilliseconds} ms, ${s.sources.first.bytes.length} bytes, missing "${s.missingChars}"');
        expect(s.pages, isNotEmpty);
        expect(s.saveTarget, isNull, reason: 'the book itself is never overwritten');
        if (n == 'comic.cbz') expect([for (final p in s.pages) s.viewSize(p).width > s.viewSize(p).height], [false, true, false]);
        if (n == 'sample.djvu') {
          expect(s.pages, hasLength(2));
          await s.ensureLines(s.pages.first);
          expect(s.linesOf(s.pages.first).map((l) => l.text).join(' '), contains('Scanned line 1 of a page'));
          expect((await s.sources.first.doc.loadOutline()).map((e) => e.title), ['First page', 'Colour']);
          final im = await PageRenderer.render(s, s.pages.first, 400);
          final px = (await im!.toByteData())!.buffer.asUint8List();
          expect([for (var i = 0; i < px.length; i += 4) if (px[i] < 100) 1].length, greaterThan(1000), reason: 'the scan shows');
        }
        if (n == 'sample.epub') {
          expect(s.viewSize(s.pages[1]).width, 420);
          final o = await s.sources.first.doc.loadOutline();
          expect(o.map((e) => e.title), ['Chapter One', 'Chapter Two']);
          expect(o.first.dest!.pageNumber, 2);
          expect(o.last.children.single.title, 'A section');
          await s.ensureLines(s.pages[1]);
          expect(s.linesOf(s.pages[1]).map((l) => l.text).join('\n'), contains('Chapter One'));
          final few = s.pages.length;
          await s.resizeBook(18);
          print('BOOK large text: ${s.pages.length} pages instead of $few');
          expect(s.pages.length, greaterThan(few + 2));
          await s.resizeBook(11.5);
          expect(s.pages.length, few);
        }
        await s.clear();
      }
    });
  });

  testWidgets('a long novel', (tester) async {
    await tester.runAsync(() async {
      final words = 'the lamp in harbour office burned until morning and nobody could say who had lit it Marta counted boats twice wrote number down'.split(' ');
      final t = StringBuffer('<html><body>');
      for (var c = 0; c < 40; c++) {
        t.write('<h1>Chapter ${c + 1}</h1>');
        for (var p = 0; p < 50; p++) {
          t.write('<p>${[for (var i = 0; i < 60; i++) words[(c * 7 + p * 3 + i * i) % words.length]].join(' ')}.</p>');
        }
      }
      final w = Stopwatch()..start();
      final r = await bookToPdf(Uint8List.fromList(utf8.encode('$t')), BookKind.html, 'novel.html', 11.5);
      final d = sf.PdfDocument(inputBytes: r.bytes);
      print('BOOK novel of 120,000 words: ${d.pages.count} pages in ${w.elapsedMilliseconds} ms, ${r.bytes.length} bytes');
      expect(d.pages.count, greaterThan(250));
      expect(w.elapsedMilliseconds, lessThan(60000));
      d.dispose();
    });
  });

  testWidgets('in the app: the contents list jumps to a chapter', (tester) async {
    PageRenderer.reset();
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    final s = EditorState();
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    await tester.runAsync(() => s.openPath('test_unit/fixtures/books/sample.epub'));
    await tester.pump();
    expect(find.byTooltip('Text size of this e-book'), findsOneWidget);
    await tester.tap(find.byTooltip('Contents'));
    for (var i = 0; i < 40 && find.text('A section').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('A section'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(s.currentPage, s.pages.length - 1 >= 4 ? greaterThan(3) : greaterThan(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => s.clear());
  });
}
