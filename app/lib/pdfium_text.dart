import 'dart:convert';
import 'dart:ffi';
import 'dart:math' as math;
import 'dart:ui';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as pf;
import 'package:pdfrx/pdfrx.dart' as px;

import 'state.dart';

/// Text lines are read with Syncfusion's extractor, which misreads some files
/// (e.g. two-byte text written as plain strings: a stray character before every
/// letter, lost spaces, wrong ligatures). PDFium, which draws the page, also
/// reads its text: when the two disagree the lines are rebuilt from PDFium.

const _ligatures = {'\uFB00': 'ff', '\uFB01': 'fi', '\uFB02': 'fl', '\uFB03': 'ffi', '\uFB04': 'ffl', '\uFB05': 'st', '\uFB06': 'st'};

String _plain(String s) => s
    .replaceAllMapped(RegExp('[\uFB00-\uFB06]'), (m) => _ligatures[m[0]]!)
    .replaceAll(RegExp('[\u0002\u00AD\u2010\u2011]'), '-')
    .replaceAll(RegExp('[\u00A0\u2000-\u200A\u202F\u3000]'), ' ');

/// Share of characters that are no real text: control codes, unknown and private ones.
double _junk(String s) {
  if (s.isEmpty) return 0;
  final n = RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFD-\uFFFF\uE000-\uF8FF]').allMatches(s).length;
  return n / s.length;
}

double _overlap(Iterable<String> a, Iterable<String> b) {
  final c = <String, int>{};
  var na = 0, nb = 0, common = 0;
  for (final x in a) {
    c[x] = (c[x] ?? 0) + 1;
    na++;
  }
  for (final x in b) {
    nb++;
    final n = c[x] ?? 0;
    if (n > 0) {
      common++;
      c[x] = n - 1;
    }
  }
  return math.max(na, nb) == 0 ? 1 : common / math.max(na, nb);
}

/// True when the lines hold characters that can't be the page's text.
bool looksGarbled(List<TLine> lines) => _junk(lines.map((l) => l.text).join()) > .02;

/// True when [lines] say the same as PDFium's text of the page.
bool sameText(List<TLine> lines, String page) {
  final a = lines.map((l) => l.text).join('\n'), b = page;
  if (b.trim().isEmpty) return true; // nothing to compare with
  if (_junk(_plain(b)) > math.max(.02, _junk(_plain(a)))) return true; // PDFium does no better
  final pa = _plain(a), pb = _plain(b);
  if (_junk(pa) > .02) return false;
  final ws = RegExp(r'\s+');
  if (_overlap(pa.replaceAll(ws, '').split(''), pb.replaceAll(ws, '').split('')) < .97) return false;
  // widely spaced letters (S E R I A L) are one word
  final joined = pb.replaceAllMapped(RegExp(r'(?<!\S)\S(?: \S){3,}(?!\S)'), (m) => m[0]!.replaceAll(' ', ''));
  return _overlap(pa.split(ws).where((w) => w.isNotEmpty), joined.split(ws).where((w) => w.isNotEmpty)) >= .8;
}

/// [found] if it is right, else the lines as PDFium reads them.
Future<List<TLine>> verifiedLines(px.PdfDocument doc, int index, List<TLine> found, Future<List<List<double>>> Function() edges) async {
  try {
    final page = await doc.pages[index].ensureLoaded();
    final raw = (await page.loadText())?.fullText;
    if (raw == null || sameText(found, raw)) return found;
    final lines = await pdfiumLines(doc, index);
    return lines.isEmpty ? found : splitAtBorders(lines, await edges());
  } catch (e) {
    debugPrint('text check failed: $e');
    return found;
  }
}

pf.PDFium? _lib;

/// One character as PDFium reports it, in page points (top-left origin).
class _Ch {
  _Ch(this.text, this.box, this.x, this.along, this.across, this.size, this.font, this.flags, this.dir, this.hs);
  final String text;
  Rect box; // may reach out to the letter's ink
  double x; // where the letter starts
  final double along, across, size; // position along and across its direction of writing
  final String font;
  final int flags;
  final Offset dir;
  final double hs; // horizontal stretch
}

/// The page's lines, split into runs of one font, size and style.
Future<List<TLine>> pdfiumLines(px.PdfDocument doc, int index) => doc.useNativeDocumentHandle((h) {
      final f = _lib ??= pf.getPdfium(modulePath: px.Pdfrx.pdfiumModulePath);
      final page = f.FPDF_LoadPage(pf.FPDF_DOCUMENT.fromAddress(h), index);
      if (page == nullptr) return <TLine>[];
      final tp = f.FPDFText_LoadPage(page);
      try {
        return tp == nullptr ? <TLine>[] : _build(_chars(f, page, tp));
      } finally {
        if (tp != nullptr) f.FPDFText_ClosePage(tp);
        f.FPDF_ClosePage(page);
      }
    });

/// Exactly how a line is set: left edge and width of every character, baseline,
/// size and horizontal stretch (page points).
class ExactLine {
  ExactLine(this.x, this.w, this.base, this.size, this.hs);
  final List<double> x, w;
  final double base, size, hs;
}

/// The settings of [l] as stored in the page, or null if its characters can't be told apart there.
Future<ExactLine?> exactLine(px.PdfDocument doc, int index, TLine l) async {
  final chars = await doc.useNativeDocumentHandle((h) {
    final f = _lib ??= pf.getPdfium(modulePath: px.Pdfrx.pdfiumModulePath);
    final page = f.FPDF_LoadPage(pf.FPDF_DOCUMENT.fromAddress(h), index);
    if (page == nullptr) return <_Ch?>[];
    final tp = f.FPDFText_LoadPage(page);
    try {
      return tp == nullptr ? <_Ch?>[] : _chars(f, page, tp);
    } finally {
      if (tp != nullptr) f.FPDFText_ClosePage(tp);
      f.FPDF_ClosePage(page);
    }
  });
  final r = l.bounds;
  final on = [
    for (final c in chars)
      if (c != null && c.dir.dx > .999 && c.across > r.top && c.across < r.bottom + 1 && c.box.center.dx > r.left - 1 && c.box.center.dx < r.right + 1) c
  ]..sort((a, b) => a.x.compareTo(b.x));
  if (on.isEmpty) return null;
  final first = on.first;
  if (on.any((c) => (c.across - first.across).abs() > .1 || (c.size - first.size).abs() > .1 || (c.hs - first.hs).abs() > .01)) return null;
  final x = <double>[], w = <double>[];
  var i = 0;
  for (var k = 0; k < l.text.length; k++) {
    final ch = l.text[k];
    if (ch.trim().isEmpty) {
      if (x.isEmpty || i >= on.length) return null;
      final left = x.last + w.last;
      x.add(left);
      w.add(math.max(0, on[i].x - left));
      continue;
    }
    if (i >= on.length || _plain(on[i].text) != _plain(ch)) return null;
    x.add(on[i].x);
    w.add(math.max(0, on[i].box.right - on[i].x));
    i++;
  }
  return i == on.length ? ExactLine(x, w, first.across, first.size, first.hs) : null;
}

/// Null: a space or line end.
List<_Ch?> _chars(pf.PDFium f, pf.FPDF_PAGE page, pf.FPDF_TEXTPAGE tp) => using((mem) {
      final r = mem<pf.FS_RECTF>(), m = mem<pf.FS_MATRIX>(), x = mem<Double>(), y = mem<Double>(), flags = mem<Int>(), name = mem<Uint8>(256);
      var left = 0.0, top = 0.0;
      if (f.FPDF_GetPageBoundingBox(page, r) != 0) {
        left = math.min(r.ref.left, r.ref.right);
        top = math.max(r.ref.top, r.ref.bottom);
      }
      final out = <_Ch?>[];
      final n = f.FPDFText_CountChars(tp);
      for (var i = 0; i < n; i++) {
        var c = f.FPDFText_GetUnicode(tp, i);
        if (c == 2 || c == 0xAD) c = 0x2D; // a hyphen at the end of a line
        if (c == 0 || c >= 0xFFFE && c <= 0xFFFF) continue;
        if (String.fromCharCode(c).trim().isEmpty) {
          out.add(null);
          continue;
        }
        if (f.FPDFText_GetLooseCharBox(tp, i, r) == 0 || f.FPDFText_GetMatrix(tp, i, m) == 0 || f.FPDFText_GetCharOrigin(tp, i, x, y) == 0) continue;
        final box = Rect.fromLTRB(math.min(r.ref.left, r.ref.right) - left, top - math.max(r.ref.top, r.ref.bottom), math.max(r.ref.left, r.ref.right) - left, top - math.min(r.ref.top, r.ref.bottom));
        final size = f.FPDFText_GetFontSize(tp, i) * math.sqrt(m.ref.c * m.ref.c + m.ref.d * m.ref.d);
        final len = math.sqrt(m.ref.a * m.ref.a + m.ref.b * m.ref.b);
        if (size <= 0 || len <= 0) continue;
        final dir = Offset(m.ref.a / len, -m.ref.b / len); // y down
        final got = f.FPDFText_GetFontInfo(tp, i, name.cast(), 256, flags);
        final font = got > 1 && got <= 256 ? utf8.decode(name.asTypedList(got - 1), allowMalformed: true).replaceFirst(RegExp(r'^[A-Z]{6}\+'), '') : '';
        final ox = x.value - left, oy = top - y.value;
        out.add(_Ch(String.fromCharCode(c), box, ox, ox * dir.dx + oy * dir.dy, oy * dir.dx - ox * dir.dy, size, font, got > 1 ? flags.value : 0, dir, len / math.sqrt(m.ref.c * m.ref.c + m.ref.d * m.ref.d)));
      }
      // a ligature is reported as its letters, all with the same box: share it out
      for (var i = 0; i < out.length;) {
        final a = out[i];
        var j = i + 1;
        while (a != null && j < out.length && out[j] != null && out[j]!.along == a.along && out[j]!.across == a.across && out[j]!.box == a.box) {
          j++;
        }
        if (a != null && j - i > 1 && a.dir.dx > .99) {
          final b = a.box, w = b.width / (j - i);
          for (var k = i; k < j; k++) {
            out[k]!
              ..box = Rect.fromLTWH(b.left + (k - i) * w, b.top, w, b.height)
              ..x = a.x + (k - i) * w;
          }
        }
        i = j;
      }
      return out;
    });

List<TLine> _build(List<_Ch?> chars) {
  final out = <TLine>[];
  final text = StringBuffer();
  var boxes = <Rect>[];
  _Ch? first, prev;
  var space = false, row = -1, rowAcross = 0.0, rowSize = 0.0;
  Offset? rowDir;

  // Same convention as the other extractor: from 3/4 of the size above the
  // baseline to 1/4 below it.
  Rect std(_Ch c) => c.dir.dx > .99 ? Rect.fromLTRB(c.box.left, c.across - c.size * .75, c.box.right, c.across + c.size * .25) : c.box;
  bool bold(_Ch c) => c.flags & 0x40000 != 0 || RegExp(r'bold|black|heavy|semibold', caseSensitive: false).hasMatch(c.font);
  bool italic(_Ch c) => c.flags & 0x40 != 0 || RegExp(r'italic|oblique', caseSensitive: false).hasMatch(c.font);

  void flush() {
    final a = first;
    if (a != null) {
      out.add(TLine(
          text: text.toString(), bounds: boxes.reduce((p, q) => p.expandToInclude(q)), size: a.size, font: a.font, bold: bold(a), italic: italic(a), boxes: boxes, row: row));
    }
    text.clear();
    boxes = [];
    first = prev = null;
  }

  for (final c in chars) {
    if (c == null) {
      space = true;
      continue;
    }
    final p = prev;
    final b = std(c);
    final gap = p == null ? 0.0 : (c.dir.dx > .99 ? c.box.left - p.box.right : 0.0);
    final joins = p != null &&
        c.font == p.font &&
        (c.size - p.size).abs() < .3 &&
        (c.dir - p.dir).distance < .02 &&
        (c.across - p.across).abs() < c.size * .15 &&
        c.along > p.along - c.size * .5 &&
        gap < c.size * 1.5;
    if (!joins) {
      flush();
      final sameRow = rowDir != null && (c.dir - rowDir).distance < .02 && (c.across - rowAcross).abs() < math.max(c.size, rowSize) * .5;
      if (!sameRow) {
        row++;
        rowAcross = c.across;
        rowSize = c.size;
        rowDir = c.dir;
      }
      first = c;
    } else if (space || gap > c.size * .2) {
      text.write(' ');
      final l = boxes.last.right;
      boxes.add(Rect.fromLTRB(l, b.top, math.max(l, b.left), b.bottom));
    }
    space = false;
    text.write(c.text);
    for (var k = 0; k < c.text.length; k++) {
      boxes.add(b);
    }
    prev = c;
  }
  flush();
  return joinPieces(out);
}
