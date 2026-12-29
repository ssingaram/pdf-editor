import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'book.dart';
import 'files.dart';

/// Lays an e-book out as PDF pages, so that everything the app does with PDFs
/// (reading, highlighting, searching, signing, saving) works with books.

/// The text sizes offered, in points.
const bookSizes = {'Small': 9.5, 'Medium': 11.5, 'Large': 14.0, 'Extra large': 18.0};

class BookPdf {
  const BookPdf(this.bytes, this.missing);
  final Uint8List bytes;

  /// Characters no font on this device has (shown as gaps).
  final String missing;
}

/// Turn a book into a PDF, away from the screen's thread.
Future<BookPdf> bookToPdf(Uint8List bytes, BookKind kind, String name, double size) async {
  if (kind == BookKind.packedComic) {
    final pages = await _unpackComic(bytes);
    return compute(_comicJob, (pages, name));
  }
  final fonts = [
    for (final f in ['Serif-Regular', 'Serif-Bold', 'Serif-Italic', 'Serif-BoldItalic', 'Mono-Regular'])
      await rootBundle.load('assets/bookfonts/Liberation$f.ttf').then((d) => Uint8List.sublistView(d))
  ];
  return compute(_job, (bytes, kind, name, size, fonts));
}

BookPdf _job((Uint8List, BookKind, String, double, List<Uint8List>) a) => BookLayout(readBook(a.$1, a.$2, a.$3), a.$5, a.$4).run();
BookPdf _comicJob((Map<String, Uint8List>, String) a) {
  final b = comicOf(a.$1);
  if (b.blocks.isEmpty) throw const FileProblem('No pictures were found in this comic');
  b.title = docBase(a.$2);
  return BookLayout(b, const [], 11.5).run();
}

/// CBR and CB7: Windows and macOS come with a tool (tar) that reads RAR and 7z.
Future<Map<String, Uint8List>> _unpackComic(Uint8List bytes) async {
  const sorry = FileProblem('This comic is packed as RAR or 7z, which this device can’t unpack. Open it on a computer, or convert it to CBZ');
  if (kIsWeb || Platform.isAndroid || Platform.isIOS) throw sorry;
  final dir = await (await getTemporaryDirectory()).createTemp('comic');
  try {
    final from = File('${dir.path}${Platform.pathSeparator}comic.bin'), to = Directory('${dir.path}${Platform.pathSeparator}pages');
    await from.writeAsBytes(bytes);
    await to.create();
    // the system's own copy, wherever the app was started from
    final tool = Platform.isWindows ? '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}\\System32\\tar.exe' : '/usr/bin/tar';
    final ProcessResult r;
    try {
      r = await Process.run(tool, ['-xf', from.path, '-C', to.path]);
    } on ProcessException {
      throw sorry;
    }
    final out = <String, Uint8List>{};
    await for (final f in to.list(recursive: true, followLinks: false)) {
      if (f is File && RegExp(r'\.(jpe?g|png|gif|webp|bmp)$', caseSensitive: false).hasMatch(f.path)) out[f.path.replaceAll('\\', '/')] = await f.readAsBytes();
    }
    if (out.isEmpty && r.exitCode != 0) throw sorry;
    return out;
  } finally {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }
}

/// A TrueType font with the width of each of its characters.
class _Font {
  _Font(this.bytes) {
    final d = ByteData.sublistView(bytes);
    final at = <String, int>{};
    for (var i = 0; i < d.getUint16(4); i++) {
      at[String.fromCharCodes(bytes, 12 + 16 * i, 16 + 16 * i)] = d.getUint32(12 + 16 * i + 8);
    }
    if (!at.containsKey('glyf')) throw const FormatException('not TrueType');
    final units = d.getUint16(at['head']! + 18), hhea = at['hhea']!, hmtx = at['hmtx']!, n = d.getUint16(hhea + 34);
    ascent = d.getInt16(hhea + 4) / units;
    final cmap = at['cmap']!;
    int? f4, f12;
    for (var j = 0; j < d.getUint16(cmap + 2); j++) {
      final r = cmap + 4 + 8 * j, pid = d.getUint16(r), eid = d.getUint16(r + 2), off = cmap + d.getUint32(r + 4), f = d.getUint16(off);
      if (pid != 0 && !(pid == 3 && (eid == 1 || eid == 10))) continue;
      if (f == 12) f12 ??= off;
      if (f == 4) f4 ??= off;
    }
    void put(int c, int gid) {
      if (gid != 0) _w[c] = d.getUint16(hmtx + 4 * math.min(gid, n - 1)) / units;
    }

    // the PDF writer only looks characters up in the 16-bit table when there is one
    if (f4 != null) {
      final segs = d.getUint16(f4 + 6) ~/ 2, e = f4 + 14, s = e + 2 * segs + 2, delta = s + 2 * segs, range = delta + 2 * segs;
      for (var i = 0; i < segs; i++) {
        final a = d.getUint16(s + 2 * i), z = d.getUint16(e + 2 * i), ro = d.getUint16(range + 2 * i), dl = d.getUint16(delta + 2 * i);
        for (var c = a; c <= z && c != 0xFFFF; c++) {
          if (ro == 0) {
            put(c, (c + dl) & 0xFFFF);
          } else {
            final p = range + 2 * i + ro + 2 * (c - a);
            final g = p + 1 < bytes.length ? d.getUint16(p) : 0;
            put(c, g == 0 ? 0 : (g + dl) & 0xFFFF);
          }
        }
      }
    } else if (f12 != null) {
      for (var g = 0; g < d.getUint32(f12 + 12); g++) {
        final p = f12 + 16 + 12 * g, a = d.getUint32(p), z = d.getUint32(p + 4), id = d.getUint32(p + 8);
        for (var c = a; c <= z && c - a < 70000; c++) {
          put(c, id + c - a);
        }
      }
    }
  }
  final Uint8List bytes;
  late final double ascent;
  final Map<int, double> _w = {};
  final Map<double, sf.PdfFont> _sized = {};

  bool has(int r) => _w.containsKey(r);
  double width(int r) => _w[r] ?? 0;
  sf.PdfFont at(double size) => _sized[size] ??= sf.PdfTrueTypeFont(bytes, size);

  /// A font file, or the first font in a collection (.ttc) taken out as a file.
  static _Font? open(Uint8List b) {
    try {
      final d = ByteData.sublistView(b);
      if (d.getUint32(0) != 0x74746366) return _Font(b);
      final from = d.getUint32(12), n = d.getUint16(from + 4);
      final out = BytesBuilder()..add(Uint8List.sublistView(b, from, from + 12));
      final dir = ByteData(16 * n);
      var at = 12 + 16 * n;
      final parts = <Uint8List>[];
      for (var i = 0; i < n; i++) {
        final r = from + 12 + 16 * i, off = d.getUint32(r + 8), len = d.getUint32(r + 12);
        dir
          ..setUint32(16 * i, d.getUint32(r))
          ..setUint32(16 * i + 4, d.getUint32(r + 4))
          ..setUint32(16 * i + 8, at)
          ..setUint32(16 * i + 12, len);
        parts.add(Uint8List.sublistView(b, off, off + len));
        parts.add(Uint8List(-len & 3));
        at += len + (-len & 3);
      }
      out.add(dir.buffer.asUint8List());
      parts.forEach(out.add);
      return _Font(out.takeBytes());
    } catch (_) {
      return null;
    }
  }
}

/// A piece of a line in one font.
class _Bit {
  _Bit(this.text, this.font, this.size, this.width, {this.rise = 0, this.underline = false, this.strike = false});
  String text;
  final _Font font;
  final double size, rise;
  double width;
  final bool underline, strike;
}

class BookLayout {
  BookLayout(this.book, List<Uint8List> fonts, this.size) : _own = [for (final f in fonts) _Font(f)];
  final Book book;
  final double size;
  final List<_Font> _own;

  static const _page = Size(420, 595), _mx = 40.0, _top = 40.0, _bottom = 46.0;
  double get _width => _page.width - 2 * _mx;
  double get _end => _page.height - _bottom;

  final sf.PdfDocument _doc = sf.PdfDocument();
  sf.PdfPage? _now;
  double _y = _top;
  final Map<String, (sf.PdfPage, double)> _places = {};
  final Set<int> _missing = {};

  BookPdf run() {
    _doc.pageSettings
      ..size = _page
      ..margins.all = 0;
    _doc.documentInformation
      ..title = book.title
      ..author = book.author;
    final blocks = book.blocks;
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      switch (b) {
        case PageBreak():
          if (_now != null && _y > _top) _now = null;
          _mark(b);
        case Rule():
          _need(size * 1.6);
          _mark(b);
          _now!.graphics.drawLine(sf.PdfPen(sf.PdfColor(170, 170, 170), width: .6), Offset(_page.width * .35, _y + size * .8), Offset(_page.width * .65, _y + size * .8));
          _y += size * 1.6;
        case Pic():
          _picture(b);
        case BTable():
          _table(b);
        case Para():
          _para(b, next: i + 1 < blocks.length ? blocks[i + 1] : null);
      }
    }
    if (_doc.pages.count == 0) _new();
    _contents();
    final out = Uint8List.fromList(_doc.saveSync());
    _doc.dispose();
    return BookPdf(out, String.fromCharCodes(_missing.take(8)));
  }

  void _new() {
    _now = _doc.pages.add();
    _y = _top;
  }

  void _need(double h) {
    if (_now == null || _y + h > _end && _y > _top) _new();
  }

  void _mark(Block b) {
    if (b.ids.isEmpty) return;
    if (_now == null) _new();
    for (final id in b.ids) {
      _places.putIfAbsent(id, () => (_now!, _y));
    }
  }

  void _contents() {
    final open = <(int, sf.PdfBookmark)>[];
    for (final t in book.toc) {
      final at = _places[t.target] ?? _places[t.target.split('#').first];
      if (at == null) continue;
      while (open.isNotEmpty && open.last.$1 >= t.level) {
        open.removeLast();
      }
      final m = open.isEmpty ? _doc.bookmarks.add(t.title) : open.last.$2.add(t.title);
      m.destination = sf.PdfDestination(at.$1, Offset(0, math.max(0, at.$2 - 10)));
      open.add((t.level, m));
    }
  }

  // ---------- text ----------

  static const _fallbacks = [
    (r'[\u3040-\u30ff\u31f0-\u31ff\u3400-\u9fff\uf900-\ufaff\u3000-\u303f\uff00-\uffef]', r'msyh\.tt|simsun|yugoth|meiryo|msgothic|deng\.ttf|heiti|pingfang|songti|hiragino|droidsansfallback|notosans(cjk|sc|jp|tc)|wqy'),
    (r'[\uac00-\ud7af\u1100-\u11ff\u3130-\u318f]', r'malgun|gulim|batang|applesdgothic|applegothic|notosans(cjk|kr)|nanum'),
    (r'[\u0600-\u06ff\u0750-\u077f\ufb50-\ufdff\ufe70-\ufeff]', r'(^|/)(arial|times|tahoma|segoeui)\.ttf|geeza|notonaskharabic|notosansarabic'),
    (r'[\u0900-\u0dff]', r'nirmala|latha|mangal|vijaya|kohinoor|sangam|notosans(devanagari|tamil|telugu|bengali|malayalam|kannada|gujarati|gurmukhi)|notoserif(devanagari|tamil)'),
    (r'[\u0e00-\u0eff]', r'tahoma\.ttf|leelaw|thonburi|notosans(thai|lao)'),
    (r'[\s\S]', r'seguisym|(^|/)(segoeui|arial|times|cambria)\.ttf|arial ?unicode|arialuni|apple ?symbols|symbola|dejavusans\.ttf|notosanssymbols|notosansmath|roboto-regular'),
  ];
  static List<String>? _files;
  static List<String> _fontFiles() => _files ??= () {
        final env = Platform.environment;
        final dirs = Platform.isWindows
            ? ['${env['WINDIR'] ?? r'C:\Windows'}\\Fonts', if (env['LOCALAPPDATA'] != null) '${env['LOCALAPPDATA']}\\Microsoft\\Windows\\Fonts']
            : Platform.isMacOS
                ? ['/System/Library/Fonts', '/Library/Fonts']
                : Platform.isAndroid
                    ? ['/system/fonts', '/product/fonts']
                    : ['/usr/share/fonts'];
        final out = <String>[];
        for (final d in dirs) {
          try {
            out.addAll([for (final f in Directory(d).listSync(recursive: true, followLinks: false)) if (f is File && RegExp(r'\.(ttf|ttc)$', caseSensitive: false).hasMatch(f.path)) f.path]);
          } catch (_) {}
        }
        return out..sort();
      }();

  final Map<String, _Font?> _opened = {};
  final Map<int, _Font?> _found = {};

  /// A font of this device for a character the book fonts don't have.
  _Font? _other(int r) => _found.putIfAbsent(r, () {
        for (final f in _opened.values) {
          if (f != null && f.has(r)) return f;
        }
        final ch = String.fromCharCode(r);
        for (final (chars, names) in _fallbacks) {
          if (!RegExp(chars).hasMatch(ch)) continue;
          final re = RegExp(names, caseSensitive: false);
          for (final p in _fontFiles()) {
            if (_opened.containsKey(p) || !re.hasMatch(p.replaceAll('\\', '/'))) continue;
            try {
              final f = _opened[p] = _Font.open(File(p).readAsBytesSync());
              if (f != null && f.has(r)) return f;
            } catch (_) {
              _opened[p] = null;
            }
          }
        }
        _missing.add(r);
        return null;
      });

  static bool _wide(int r) => r >= 0x3000 && r <= 0x9FFF || r >= 0xF900 && r <= 0xFAFF || r >= 0xFF00 && r <= 0xFFEF;
  static final _rtl = RegExp(r'[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufeff]');

  /// [runs] broken into lines no wider than [width] ([first]: less room on the first line).
  List<List<_Bit>> _lines(List<Run> runs, double size, double width, {double first = 0, bool pre = false}) {
    final lines = <List<_Bit>>[[]];
    var x = first;
    final word = <_Bit>[]; // since the last place where the line may break
    var wordW = 0.0;
    void place() {
      if (word.isEmpty) return;
      if (x + wordW > width + .01 && lines.last.isNotEmpty) {
        lines.add([]);
        x = 0;
      }
      for (final b in word) {
        final l = lines.last;
        if (l.isNotEmpty && l.last.font == b.font && l.last.size == b.size && l.last.rise == b.rise && l.last.underline == b.underline && l.last.strike == b.strike) {
          l.last
            ..text += b.text
            ..width += b.width;
        } else {
          l.add(b);
        }
      }
      x += wordW;
      word.clear();
      wordW = 0;
    }

    for (final r in runs) {
      final own = _own[r.mono ? 4 : (r.bold ? 1 : 0) + (r.italic ? 2 : 0)];
      final z = (size * r.scale * 4).round() / 4;
      for (final c in r.text.runes) {
        if (c == 0x0A) {
          place();
          lines.add([]);
          x = 0;
          continue;
        }
        if (c < 0x20) continue;
        final ch = c == 0xA0 || c == 0x2007 || c == 0x202F ? 0x20 : c == 0x2011 ? 0x2D : c;
        final f = own.has(ch) ? own : _other(ch);
        if (f == null) continue;
        final w = f.width(ch) * z;
        if (_wide(c)) place(); // Chinese and Japanese break between any two characters
        if (word.isNotEmpty && wordW + w > width - (lines.last.isEmpty ? first : 0)) place(); // longer than a line
        if (word.isNotEmpty && word.last.font == f && word.last.size == z && word.last.rise == r.rise * z && word.last.underline == r.underline && word.last.strike == r.strike) {
          word.last
            ..text += String.fromCharCode(ch)
            ..width += w;
        } else {
          word.add(_Bit(String.fromCharCode(ch), f, z, w, rise: r.rise * size, underline: r.underline, strike: r.strike));
        }
        wordW += w;
        if (c == 0x20 || c == 0x2D || c == 0x2014 || c == 0x2013 || _wide(c)) {
          // a space at the end of a line needs no room
          if (c == 0x20 && !pre && x + wordW > width && x + wordW - w <= width) {
            place0(lines, word);
            x += wordW;
            word.clear();
            wordW = 0;
          } else {
            place();
          }
        }
      }
    }
    place();
    if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
    return lines;
  }

  static void place0(List<List<_Bit>> lines, List<_Bit> word) => lines.last.addAll(word);

  static double _lineWidth(List<_Bit> l) {
    var w = l.fold(0.0, (s, b) => s + b.width);
    if (l.isNotEmpty) {
      final t = l.last.text, cut = t.length - t.trimRight().length;
      w -= cut * l.last.font.width(0x20) * l.last.size;
    }
    return w;
  }

  void _drawLine(List<_Bit> l, double x, double baseline, {int grey = 0}) {
    final g = _now!.graphics;
    final brush = sf.PdfSolidBrush(sf.PdfColor(grey, grey, grey));
    for (final b in l) {
      final y = baseline - b.rise;
      if (b.text.trim().isNotEmpty) g.drawString(b.text, b.font.at(b.size), brush: brush, bounds: Rect.fromLTWH(x, y - b.font.ascent * b.size, 0, 0), format: sf.PdfStringFormat(measureTrailingSpaces: true)..wordWrap = sf.PdfWordWrapType.none);
      for (final (on, up) in [(b.underline, -.12), (b.strike, .28)]) {
        if (on) g.drawLine(sf.PdfPen(sf.PdfColor(grey, grey, grey), width: b.size * .05), Offset(x, y - up * b.size), Offset(x + b.width, y - up * b.size));
      }
      x += b.width;
    }
  }

  static double _tallest(List<_Bit> l, double size) => l.fold(size, (m, b) => b.rise == 0 ? math.max(m, b.size) : m);

  void _para(Para p, {Block? next}) {
    final h = p.heading;
    final z = h == 0 ? size : size * const [1.75, 1.5, 1.3, 1.15, 1.05, 1.0][h - 1];
    final left = math.min(p.left * size, _width * .5), width = _width - left;
    if (_y > _top) _y += (h > 0 ? math.max(p.before, h < 3 ? 1.4 : 1.0) : p.before) * size;
    final right = _rtl.allMatches(p.text).length > p.text.length * .3;
    final first = p.bullet == null && !right ? math.min(p.indent * size, width * .4) : 0.0;
    final lines = _lines(p.runs, z, width, first: first, pre: p.pre);
    final heights = [for (final l in lines) _tallest(l, z) * (p.pre ? 1.2 : h > 0 ? 1.22 : 1.38)];
    // a heading stays with what follows it
    if (h > 0 && next != null) {
      final all = heights.fold(0.0, (a, b) => a + b);
      if (all < _end - _top - 4 * size) _need(all + 4 * size);
    }
    for (var i = 0; i < lines.length; i++) {
      // no single first or last line of a paragraph on a page by itself
      _need(heights[i] + (i == 0 && lines.length > 1 || i == lines.length - 2 && lines.length > 2 ? heights[i + 1] : 0));
      if (i == 0) _mark(p);
      final l = lines[i], w = _lineWidth(l);
      final base = _y + heights[i] * .76;
      if (right) {
        _drawRtl(l, left, width, base);
      } else {
        final x = _mx + left + switch (p.align) { BAlign.center => math.max(0, (width - w) / 2), BAlign.right => math.max(0, width - w), _ => i == 0 ? first : 0.0 };
        if (i == 0 && p.bullet != null) {
          final b = _lines([Run(p.bullet!)], size, 100).first;
          _drawLine(b, _mx + left - _lineWidth(b) - size * .45, base);
        }
        _drawLine(l, x, base);
      }
      _y += heights[i];
    }
    _y += p.after * size;
  }

  /// Arabic and Hebrew: the PDF writer joins the letters and orders them from right to left.
  void _drawRtl(List<_Bit> l, double left, double width, double base) {
    if (l.isEmpty) return;
    final text = l.map((b) => b.text).join().trim();
    final f = l.where((b) => _rtl.hasMatch(b.text)).firstOrNull ?? l.first;
    if (text.isEmpty) return;
    _now!.graphics.drawString(text, f.font.at(f.size),
        brush: sf.PdfSolidBrush(sf.PdfColor(0, 0, 0)),
        bounds: Rect.fromLTWH(_mx + left - 20, base - f.font.ascent * f.size, width + 20, f.size * 2),
        format: sf.PdfStringFormat(textDirection: sf.PdfTextDirection.rightToLeft, alignment: sf.PdfTextAlignment.right)..wordWrap = sf.PdfWordWrapType.none);
  }

  // ---------- tables ----------

  void _table(BTable t) {
    final n = t.rows.fold(0, (m, r) => math.max(m, r.length));
    final z = n > 4 ? size * .75 : size * .88, pad = z * .45;
    // room for each column by what is in it
    final want = [
      for (var c = 0; c < n; c++) t.rows.fold(4.0, (m, r) => c < r.length ? math.max(m, math.min(40.0, r[c].text.length.toDouble())) : m)
    ];
    final sum = want.fold(0.0, (a, b) => a + b);
    final widths = [for (final w in want) _width * w / sum];
    final pen = sf.PdfPen(sf.PdfColor(190, 190, 190), width: .5);
    _y += size * .3;
    for (var k = 0; k < t.rows.length; k++) {
      final row = t.rows[k];
      final cells = [for (var c = 0; c < row.length; c++) _lines(row[c].runs, z, math.max(8, widths[c] - 2 * pad))];
      final lh = z * 1.3;
      final most = cells.fold(1, (m, c) => math.max(m, c.length));
      for (var from = 0; from < most;) {
        _need(lh + 2 * pad);
        final fit = math.max(1, ((_end - _y - 2 * pad) / lh).floor()), to = math.min(most, from + (most - from <= fit || most * lh > (_end - _top) * .6 ? fit : 0));
        if (to == from) {
          _new(); // the whole row fits on the next page
          continue;
        }
        if (k == 0 && from == 0) _mark(t);
        final h = (to - from) * lh + 2 * pad;
        var x = _mx;
        for (var c = 0; c < n; c++) {
          _now!.graphics.drawRectangle(pen: pen, bounds: Rect.fromLTWH(x, _y, widths[c], h));
          if (c < cells.length) {
            for (var i = from; i < math.min(to, cells[c].length); i++) {
              final w = _lineWidth(cells[c][i]), room = widths[c] - 2 * pad;
              final dx = switch (row[c].align) { BAlign.center => math.max(0.0, (room - w) / 2), BAlign.right => math.max(0.0, room - w), _ => 0.0 };
              _drawLine(cells[c][i], x + pad + dx, _y + pad + (i - from) * lh + lh * .76);
            }
          }
          x += widths[c];
        }
        _y += h;
        from = to;
      }
    }
    _y += size * .8;
  }

  // ---------- pictures ----------

  sf.PdfBitmap? _bitmap(Uint8List b) {
    final jpg = b.length > 2 && b[0] == 0xFF && b[1] == 0xD8, png = b.length > 2 && b[0] == 0x89 && b[1] == 0x50;
    if (jpg || png) {
      try {
        return sf.PdfBitmap(b);
      } catch (_) {}
    }
    try {
      final i = img.decodeImage(b);
      return i == null ? null : sf.PdfBitmap(i.hasAlpha ? img.encodePng(i) : img.encodeJpg(i, quality: 90));
    } catch (_) {
      return null;
    }
  }

  void _picture(Pic p) {
    final b = _bitmap(p.bytes);
    if (b == null) return _mark(p);
    final w = math.max(1, b.width).toDouble(), h = math.max(1, b.height).toDouble();
    if (p.full) {
      // a page in the shape of the picture
      final k = 595 / math.max(w, h) * (w > h * 1.2 ? 1.4 : 1);
      final sec = _doc.sections!.add();
      sec.pageSettings = sf.PdfPageSettings(Size(w * k, h * k), w > h ? sf.PdfPageOrientation.landscape : sf.PdfPageOrientation.portrait)..margins.all = 0;
      _now = sec.pages.add();
      _y = 0;
      _mark(p);
      _now!.graphics.drawImage(b, Rect.fromLTWH(0, 0, w * k, h * k));
      _now = null;
      return;
    }
    var k = math.min(.75, _width / w);
    k = math.min(k, (_end - _top) / h);
    _need(h * k + size * .5);
    _mark(p);
    _now!.graphics.drawImage(b, Rect.fromLTWH(_mx + (_width - w * k) / 2, _y, w * k, h * k));
    _y += h * k + size * .7;
  }
}
