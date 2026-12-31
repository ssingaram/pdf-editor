import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'fonts.dart';
import 'page_view.dart' show annotTextStyle, textBaseline;
import 'state.dart';

/// How a line of the PDF was set where it was picked up for editing: the place
/// of every character, the baseline, letter and word spacing and horizontal
/// stretch. Characters that aren't changed stay exactly there; in the page they
/// are the original ones, neither covered nor redrawn.
class LineOrigin {
  const LineOrigin({
    required this.text,
    required this.x,
    required this.base,
    required this.at,
    required this.size,
    required this.font,
    required this.bold,
    required this.italic,
    required this.color,
    this.hs = 1,
    this.ls = 0,
    this.ws = 0,
  });
  final String text;

  /// Left edge of each character from the line's start, then the right end.
  final List<double> x;

  /// The baseline, below the top of the item.
  final double base;

  /// Where the line sat on the page.
  final Offset at;
  final double size;
  final String font;
  final bool bold, italic;
  final Color color;

  /// Horizontal stretch (1 = none), extra space after a letter, and after a space (points).
  final double hs, ls, ws;

  LineOrigin withFont(String f) =>
      LineOrigin(text: text, x: x, base: base, at: at, size: size, font: f, bold: bold, italic: italic, color: color, hs: hs, ls: ls, ws: ws);
}

String fontKeyOf(Annot a, EditorState s) => a.font == 'doc' ? normFontName(s.docFontByKey(a.docFont)?.name ?? '') : a.font;

/// Letters are placed one by one, so the font must not move or join them itself.
const plainGlyphs = [FontFeature.disable('kern'), FontFeature.disable('liga'), FontFeature.disable('clig'), FontFeature.disable('calt')];

TextStyle glyphStyle(Annot a, double zoom, EditorState s) => annotTextStyle(a, zoom, s).copyWith(letterSpacing: 0, wordSpacing: 0, fontFeatures: plainGlyphs);

final Map<String, double> _adv = {};

/// Natural width of a character in the item's font and size.
double advanceOf(Annot a, EditorState s, String ch) {
  final st = glyphStyle(a, 1, s);
  final k = '${st.fontFamily}|${st.fontWeight}|${st.fontStyle}|$ch';
  final w = _adv[k] ??= () {
    final tp = TextPainter(text: TextSpan(text: ch, style: st.copyWith(fontSize: 100)), textDirection: TextDirection.ltr)..layout();
    final r = tp.computeLineMetrics().isEmpty ? 0.0 : tp.size.width;
    tp.dispose();
    return r / 100;
  }();
  return w * a.size;
}

/// Characters drawn in one go: evenly spaced, in one font.
class GlyphRun {
  GlyphRun(this.text, this.x, this.own);
  String text;
  final double x;

  /// In the document's font (else the closest standard one).
  final bool own;
}

/// An edited line laid out against the original.
class GlyphLine {
  GlyphLine(this.o, this.text, this.x, this.from, this.to, this.x0, this.x1);
  final LineOrigin o;
  final String text;
  final List<double> x;

  /// The changed characters; those outside can stay as they are in the page.
  final int from, to;

  /// The part of the original line that is replaced, from the line's start.
  final double x0, x1;
  double get width => x.last;
  bool get unchanged => from >= to && x1 <= x0;

  /// The characters [a]..[b] as evenly spaced runs.
  List<GlyphRun> runs(Annot an, EditorState s, int a, int b) {
    final df = an.font == 'doc' ? s.docFontByKey(an.docFont) : null;
    final out = <GlyphRun>[];
    var at = 0.0; // where the next character of the run would fall by itself
    var word = true;
    for (var i = a; i < b; i++) {
      final ch = text[i], u = ch.codeUnitAt(0);
      if (u >= 0xDC00 && u < 0xE000 && out.isNotEmpty) {
        out.last.text += ch; // second half of a surrogate pair
        continue;
      }
      final pair = u >= 0xD800 && u < 0xDC00 && i + 1 < b ? text.substring(i, i + 2) : ch;
      final space = ch.trim().isEmpty;
      final own = df == null || df.covers(pair) && (!space || df.coversAll(pair));
      if (out.isEmpty || word && !space || out.last.own != own || (x[i] - at).abs() > an.size * .012) {
        if (space && (out.isEmpty || !own)) {
          word = true;
          continue; // nothing to draw
        }
        out.add(GlyphRun('', x[i], own));
        at = x[i];
      }
      out.last.text += ch;
      at += advanceOf(an, s, pair) * o.hs + o.ls;
      word = space;
    }
    return out;
  }
}

bool _gap(String t, int i) => i <= 0 || i >= t.length || t[i].trim().isEmpty;

/// The layout of an edited line, or null when it is no longer set like the
/// original (another font or size, several lines) or never was a line of the PDF.
GlyphLine? layoutLine(Annot a, EditorState s) {
  final o = a.orig;
  if (o == null || a.text.contains('\n') || a.text.isEmpty) return null;
  if ((a.size - o.size).abs() > .001 || a.bold != o.bold || a.italic != o.italic || fontKeyOf(a, s) != o.font) return null;
  final t = a.text, u = o.text, n = t.length, m = u.length;
  if (t == u) return GlyphLine(o, t, o.x, n, n, 0, 0);
  var p = 0;
  while (p < n && p < m && t[p] == u[p]) {
    p++;
  }
  var q = 0;
  while (q < n - p && q < m - p && t[n - 1 - q] == u[m - 1 - q]) {
    q++;
  }
  // whole words are replaced, so that the joins fall in the spaces between them
  while (p > 0 && t[p - 1].trim().isNotEmpty && !(_gap(t, p) && _gap(u, p))) {
    p--;
  }
  while (q > 0 && t[n - q].trim().isNotEmpty) {
    q--;
  }
  final x = o.x.sublist(0, p + 1);
  for (var i = p; i < n - q; i++) {
    final c = t.codeUnitAt(i);
    final low = c >= 0xDC00 && c < 0xE000;
    final ch = c >= 0xD800 && c < 0xDC00 && i + 1 < n ? t.substring(i, i + 2) : t[i];
    x.add(low ? x.last : x.last + advanceOf(a, s, ch) * o.hs + o.ls + (ch.trim().isEmpty ? o.ws : 0));
  }
  var shift = x.last - o.x[m - q];
  final stays = q > 0 && shift.abs() < a.size * .015; // e.g. 2025 -> 2026
  if (stays) shift = 0;
  if (stays) x[x.length - 1] = o.x[m - q];
  for (var i = m - q + 1; i <= m; i++) {
    x.add(o.x[i] + shift);
  }
  final edge = math.min(1.0, a.size * .1);
  return GlyphLine(o, t, x, p, stays ? n - q : n, p == 0 ? -1 : o.x[p] - (_gap(u, p - 1) ? edge : 0), stays ? o.x[m - q] + edge : o.x[m] + 1);
}

/// The unchanged characters are still the page's own: the line is where it was,
/// in its own colour, and not being typed into.
bool staysInPage(Annot a, PageItem p, EditorState s) {
  final o = a.orig;
  return o != null && a.link != null && a.id != s.editingText && a.bg == null && a.color == o.color && (a.a - o.at).distance < .01 && s.totalRot(p) == 0;
}

/// The part of the page a white-out really covers: for an edited line only what
/// was changed. Null: nothing.
Rect? coverOf(PageItem p, Annot wo, EditorState s) {
  for (final a in p.annots) {
    if (a.type != AType.text || a.link != wo.id) continue;
    if (!staysInPage(a, p, s)) return wo.rect;
    final g = layoutLine(a, s);
    if (g == null) return wo.rect;
    if (g.unchanged) return null;
    final r = Rect.fromLTRB(a.a.dx + g.x0, wo.rect.top, a.a.dx + g.x1, wo.rect.bottom).intersect(wo.rect);
    return r.width <= 0 ? null : r;
  }
  return wo.rect;
}

/// What is needed to set changed letters like their neighbours. [x]: left edge
/// of every character of [text] on the page; [hs]: the stretch stored there.
({double hs, double ls, double ws}) spacingOf(Annot a, EditorState s, String text, List<double> x, double hs) {
  double median(List<double> v) {
    if (v.isEmpty) return 0;
    final o = [...v]..sort();
    return o[o.length ~/ 2];
  }

  bool space(int i) => text[i].trim().isEmpty;
  final step = <double>[], own = <double>[], spaces = <double>[];
  for (var i = 0; i + 1 < text.length; i++) {
    if (space(i)) {
      // from the end of the word before to the next one
      if (i > 0 && !space(i - 1) && !space(i + 1)) spaces.add(x[i + 1] - x[i - 1] - advanceOf(a, s, text[i - 1]) * hs);
    } else if (!space(i + 1)) {
      step.add(x[i + 1] - x[i]);
      own.add(advanceOf(a, s, text[i]) * hs);
    }
  }
  final extra = [for (var i = 0; i < step.length; i++) step[i] - own[i]];
  var ls = median(extra);
  final off = median([for (final e in extra) (e - ls).abs()]);
  if (off > a.size * .012) {
    // not the same letterforms (a similar font): as wide as the original on average
    final sum = own.fold(0.0, (p, v) => p + v);
    if (sum > 0) hs *= (step.fold(0.0, (p, v) => p + v) / sum).clamp(.8, 1.25);
    ls = 0;
  }
  if (ls.abs() < a.size * .008) ls = 0;
  final ws = spaces.isEmpty ? 0.0 : median(spaces) - advanceOf(a, s, ' ') * hs - ls * 2;
  return (hs: (hs - 1).abs() < .005 ? 1 : hs, ls: ls, ws: ws.abs() < a.size * .008 ? 0 : ws);
}

/// Draw characters [from]..[to] of a laid-out line; the origin is the item's corner.
void paintGlyphs(Canvas canvas, Annot a, EditorState s, GlyphLine g, int from, int to) {
  final hs = g.o.hs;
  final st = glyphStyle(a, 1, s).copyWith(letterSpacing: g.o.ls / hs);
  for (final r in g.runs(a, s, from, to)) {
    final tp = TextPainter(text: TextSpan(text: r.text, style: st), textDirection: TextDirection.ltr)..layout();
    canvas.save();
    canvas.translate(r.x, g.o.base - tp.computeDistanceToActualBaseline(TextBaseline.alphabetic));
    if (hs != 1) canvas.scale(hs, 1);
    tp.paint(canvas, Offset.zero);
    canvas.restore();
    tp.dispose();
  }
}

/// The text as typed into the page: every letter where it will end up.
TextSpan typingSpan(Annot a, EditorState s, String text, double zoom, TextStyle plain) {
  final g = layoutLine(a, s);
  if (g == null || g.text != text) return TextSpan(text: text, style: plain);
  final st = glyphStyle(a, zoom, s);
  final kids = <TextSpan>[];
  final b = StringBuffer();
  double? cur;
  void flush() {
    if (b.isEmpty) return;
    kids.add(TextSpan(text: b.toString(), style: st.copyWith(letterSpacing: cur)));
    b.clear();
  }

  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    final pair = c >= 0xD800 && c < 0xDC00 && i + 1 < text.length;
    final ch = pair ? text.substring(i, i + 2) : text[i];
    final v = (g.x[i + (pair ? 2 : 1)] - g.x[i] - advanceOf(a, s, ch)) * zoom;
    if (cur == null || (v - cur!).abs() > .02) {
      flush();
      cur = v;
    }
    b.write(ch);
    if (pair) i++;
  }
  flush();
  return TextSpan(style: st, children: kids);
}

/// How far the item's own font puts the baseline from the line's.
double baselineShift(Annot a, EditorState s) => layoutLine(a, s) == null ? 0 : a.orig!.base - textBaseline(a, s);
