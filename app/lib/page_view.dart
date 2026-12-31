import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:image/image.dart' as imgp;
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart' as px;

import 'image_edit.dart';
import 'edit_text.dart';
import 'state.dart';

class _RenderJob {
  _RenderJob(this.s, this.p, this.width, this.key) : doc = s.sources[p.src].doc;
  final EditorState s;
  final PageItem p;
  final px.PdfDocument doc;
  final int width;
  final String key;
  final List<(bool Function(), Completer<ui.Image?>)> waiting = [];
}

/// Renders a source page (unrotated) to a ui.Image at a given pixel width.
/// Pages asked for last come first, and pages scrolled past are skipped.
class PageRenderer {
  static final Map<String, ui.Image> _cache = {}; // oldest use first
  static final Map<String, _RenderJob> _jobs = {};
  static final List<_RenderJob> _queue = [];
  static int _running = 0, _bytes = 0;

  /// Memory for rendered pages: counted in bytes, as one zoomed-in page can take 90 MB.
  static final int maxBytes = !kIsWeb && Platform.isAndroid ? 160 << 20 : 512 << 20;

  static int _size(ui.Image i) => i.width * i.height * 4;

  /// The returned image belongs to the caller, who disposes it. Null if it
  /// failed or [wanted] had turned false by the time its turn came.
  static Future<ui.Image?> render(EditorState s, PageItem p, int pxWidth, {bool Function()? wanted}) {
    final key = '${identityHashCode(s.sources[p.src].doc)}:${p.index}:$pxWidth'; // unique across tabs
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // most recently used
      return Future.value(hit.clone());
    }
    var job = _jobs[key];
    if (job == null) {
      job = _jobs[key] = _RenderJob(s, p, pxWidth, key);
      _queue.add(job);
    }
    final c = Completer<ui.Image?>();
    job.waiting.add((wanted ?? () => true, c));
    scheduleMicrotask(_next);
    return c.future;
  }

  static void _next() {
    while (_running < 2 && _queue.isNotEmpty) {
      final job = _queue.removeLast();
      if (!job.waiting.any((w) => w.$1())) {
        _finish(job, null);
        continue;
      }
      _running++;
      _draw(job).then((im) {
        _running--;
        _finish(job, im);
        _next();
      });
    }
  }

  static void _finish(_RenderJob job, ui.Image? im) {
    _jobs.remove(job.key);
    for (final (_, c) in job.waiting) {
      c.complete(im?.clone());
    }
    if (im == null) return;
    _cache[job.key] = im;
    _bytes += _size(im);
    while (_bytes > maxBytes && _cache.isNotEmpty) {
      final old = _cache.remove(_cache.keys.first)!;
      _bytes -= _size(old);
      old.dispose();
    }
  }

  static Future<ui.Image?> _draw(_RenderJob job) async {
    try {
      final page = await job.doc.pages[job.p.index].waitForLoaded(timeout: const Duration(seconds: 30));
      if (page == null) return null;
      final turned = page.rotation.index.isOdd;
      final bw = turned ? page.height : page.width, bh = turned ? page.width : page.height;
      final w = job.width, h = (job.width * bh / bw).round();
      final im = await page.render(width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(),
          backgroundColor: 0xFFFFFFFF, rotationOverride: px.PdfPageRotation.none);
      if (im == null) return null;
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(im.pixels, im.width, im.height, ui.PixelFormat.bgra8888, c.complete);
      final out = await c.future;
      im.dispose();
      return out;
    } catch (e) {
      debugPrint('render failed: $e');
      return null;
    }
  }

  /// Forget unfinished work of an earlier test, whose clock has stopped.
  @visibleForTesting
  static void reset() {
    clear();
    _jobs.clear();
    _queue.clear();
    _running = 0;
  }

  static void clear() {
    for (final i in _cache.values) {
      i.dispose();
    }
    _cache.clear();
    _bytes = 0;
  }
}

const _stdFallback = {
  'serif': ['Times', 'Liberation Serif', 'Noto Serif', 'serif'],
  'mono': ['Courier', 'Liberation Mono', 'monospace'],
  'sans': ['Helvetica', 'Liberation Sans', 'Roboto', 'sans-serif'],
};

TextStyle annotTextStyle(Annot a, double zoom, EditorState s) {
  final fam = a.font == 'doc' ? a.fam : a.font;
  final df = a.font == 'doc' ? s.docFontByKey(a.docFont) : null;
  if (df != null && df.family != null) {
    return TextStyle(
        fontSize: a.size * zoom,
        color: a.color,
        fontFamily: df.family,
        fontFamilyFallback: _stdFallback[fam],
        // bold text in a font without a bold face is made bold (as in the saved PDF)
        fontWeight: a.bold && !df.isBold ? FontWeight.w700 : null,
        letterSpacing: a.lsDoc * zoom,
        wordSpacing: a.wsDoc * zoom);
  }
  return TextStyle(
    fontSize: a.size * zoom,
    color: a.color,
    letterSpacing: a.lsStd * zoom,
    fontWeight: a.bold ? FontWeight.w700 : FontWeight.w400,
    fontStyle: a.italic ? FontStyle.italic : FontStyle.normal,
    fontFamily: fam == 'serif' ? 'Times New Roman' : fam == 'mono' ? 'Courier New' : 'Arial',
    fontFamilyFallback: _stdFallback[fam],
  );
}

/// Distance from the top of a text item to the baseline of its first line.
double textBaseline(Annot a, EditorState s) {
  final tp = TextPainter(text: TextSpan(text: a.text.isEmpty ? ' ' : a.text, style: annotTextStyle(a, 1, s)), textDirection: TextDirection.ltr)..layout();
  final b = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  tp.dispose();
  return b;
}

/// The baselines of a text item's lines, from its top.
List<double> lineBaselines(Annot a, EditorState s) {
  final tp = TextPainter(text: TextSpan(text: a.text, style: annotTextStyle(a, 1, s)), textDirection: TextDirection.ltr)..layout();
  final r = [for (final m in tp.computeLineMetrics()) m.baseline];
  tp.dispose();
  return r.isEmpty ? [0] : r;
}

Size textSize(Annot a, EditorState s) {
  final line = layoutLine(a, s);
  final tp = TextPainter(text: TextSpan(text: a.text.isEmpty ? ' ' : a.text, style: annotTextStyle(a, 1, s)), textDirection: TextDirection.ltr)..layout();
  return line == null ? tp.size : Size(line.width, tp.height);
}

/// Point p (unrotated page points) expressed in the upright frame of a text/image anchored at a.
Offset _toLocal(Offset p, Offset a, int turns) {
  final d = p - a, t = turns * math.pi / 2; // inverse of rotating by -turns
  return Offset(d.dx * math.cos(t) - d.dy * math.sin(t), d.dx * math.sin(t) + d.dy * math.cos(t));
}

double _segDist(Offset p, Offset a, Offset b) {
  final ab = b - a, l2 = ab.distanceSquared;
  if (l2 == 0) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / l2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

Annot? hitTest(EditorState s, PageItem p, Offset pt, double tol) {
  final turns = s.totalRot(p);
  for (final a in p.annots.reversed) {
    switch (a.type) {
      case AType.rect:
        final r = a.rect;
        if (r.inflate(tol).contains(pt) && !r.deflate(tol).contains(pt)) return a;
      case AType.highlight:
      case AType.whiteout:
        if (a.rect.inflate(tol).contains(pt)) return a;
      case AType.line:
        if (_segDist(pt, a.a, a.b) <= tol + a.width / 2) return a;
      case AType.pen:
        for (var i = 1; i < a.pts.length; i++) {
          if (_segDist(pt, a.pts[i - 1], a.pts[i]) <= tol + a.width / 2) return a;
        }
      case AType.text:
        final q = _toLocal(pt, a.a, turns), sz = textSize(a, s);
        if ((Offset.zero & sz).inflate(tol).contains(q)) return a;
      case AType.image:
        if (ImgGeo(a, turns).inside(pt, tol)) return a;
    }
  }
  return null;
}

/// Bounding box of an item as it sits on the page (unrotated page points).
Rect annotBounds(EditorState s, PageItem p, Annot a) {
  final turns = s.totalRot(p);
  Rect around(List<Offset> pts) {
    var r = Rect.fromPoints(pts.first, pts.first);
    for (final q in pts.skip(1)) {
      r = r.expandToInclude(Rect.fromPoints(q, q));
    }
    return r;
  }

  switch (a.type) {
    case AType.text:
      final sz = textSize(a, s), t = -turns * math.pi / 2;
      return around([for (final c in [Offset.zero, Offset(sz.width, 0), Offset(0, sz.height), Offset(sz.width, sz.height)]) a.a + _rot(c, t)]);
    case AType.image:
      final g = ImgGeo(a, turns);
      return around([
        for (final c in [Offset(-a.w / 2, -a.h / 2), Offset(a.w / 2, -a.h / 2), Offset(-a.w / 2, a.h / 2), Offset(a.w / 2, a.h / 2)]) a.a + g.uToPage(g.c + _rot(c, a.angle))
      ]);
    case AType.pen:
      return a.pts.isEmpty ? Rect.fromPoints(a.a, a.a) : around(a.pts);
    case AType.line:
      return Rect.fromPoints(a.a, a.b);
    default:
      return a.rect;
  }
}

/// The box filled behind text that has a background colour.
Rect textBgRect(Size text, double size) => Rect.fromLTWH(-size * .15, -size * .05, text.width + size * .3, text.height + size * .1);

Offset _rot(Offset v, double t) => Offset(v.dx * math.cos(t) - v.dy * math.sin(t), v.dx * math.sin(t) + v.dy * math.cos(t));

/// Geometry of an image annotation: page point -> image-local point (centre origin, image axes).
class ImgGeo {
  ImgGeo(this.a, this.turns);
  final Annot a;
  final int turns;
  Offset get c => Offset(a.w / 2, a.h / 2);
  Offset toU(Offset pt) => _toLocal(pt, a.a, turns);
  Offset local(Offset pt) => _rot(toU(pt) - c, -a.angle);
  Offset uToPage(Offset v) => _rot(v, -turns * math.pi / 2);
  bool inside(Offset pt, [double tol = 0]) {
    final l = local(pt);
    return l.dx.abs() <= a.w / 2 + tol && l.dy.abs() <= a.h / 2 + tol;
  }
}

class OverlayPainter extends CustomPainter {
  OverlayPainter(this.s, this.p, this.zoom, this.selId, this.draft,
      {this.textLines = const [], this.hover, this.hoverBox, this.stroke, this.selIds = const {}, this.guides = const [], this.textSel = const []});
  final List<Rect> textSel;
  final Rect? hoverBox;
  final Set<int> selIds;
  final List<(Offset, Offset)> guides;
  final EditorState s;
  final PageItem p;
  final double zoom;
  final int? selId;
  final Annot? draft;
  final List<TLine> textLines;
  final TLine? hover;
  final Stroke? stroke;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(zoom);
    final turns = s.totalRot(p);
    if (textLines.isNotEmpty) {
      final edge = Paint()
        ..color = const Color(0x66D6342C)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 / zoom;
      for (final l in textLines) {
        if (identical(l, hover)) canvas.drawRect(l.bounds.inflate(1), Paint()..color = const Color(0x22D6342C));
        canvas.drawRect(l.bounds.inflate(1), edge);
      }
    }
    if (textSel.isNotEmpty) {
      final tp = Paint()..color = const Color(0x553D8BFD);
      for (final r in textSel) {
        canvas.drawRect(r, tp);
      }
    }
    final hb = hoverBox;
    if (hb != null) {
      canvas.drawRect(hb.inflate(2 / zoom), Paint()..color = const Color(0x1A1E6FD9));
      canvas.drawRect(hb.inflate(2 / zoom), Paint()
        ..color = const Color(0xCC1E6FD9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 / zoom);
    }
    for (final a in [...p.annots, if (draft != null) draft!]) {
      final paint = Paint()
        ..color = a.color
        ..strokeWidth = a.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      Rect? bounds;
      switch (a.type) {
        case AType.rect:
          canvas.drawRect(a.rect, paint..style = PaintingStyle.stroke);
          bounds = a.rect;
        case AType.highlight:
          canvas.drawRect(a.rect, Paint()
            ..color = a.color.withValues(alpha: .4)
            ..blendMode = BlendMode.multiply);
          bounds = a.rect;
        case AType.whiteout:
          final cover = coverOf(p, a, s);
          if (cover == null) break;
          canvas.save();
          canvas.clipRect(cover, doAntiAlias: false);
          final patch = a.imageKey == null ? null : s.images[a.imageKey]?.image;
          if (patch != null) {
            // the page's own background, rebuilt where the original text was
            paintImage(canvas: canvas, rect: a.rect, image: patch, fit: BoxFit.fill, filterQuality: FilterQuality.medium);
          } else {
            canvas.drawRect(a.rect, Paint()..color = a.color);
          }
          canvas.restore();
          bounds = a.rect;
        case AType.line:
          canvas.drawLine(a.a, a.b, paint);
          bounds = Rect.fromPoints(a.a, a.b);
        case AType.pen:
          if (a.pts.length > 1) {
            final path = Path()..moveTo(a.pts.first.dx, a.pts.first.dy);
            for (final q in a.pts.skip(1)) {
              path.lineTo(q.dx, q.dy);
            }
            canvas.drawPath(path, paint..style = PaintingStyle.stroke);
            bounds = path.getBounds();
          }
        case AType.text:
          if (a.id == s.editingText) break; // typed into the inline field instead
          canvas.save();
          canvas.translate(a.a.dx, a.a.dy);
          if (turns != 0) canvas.rotate(-turns * math.pi / 2);
          final tp = TextPainter(text: TextSpan(text: a.text, style: annotTextStyle(a, 1, s)), textDirection: TextDirection.ltr)..layout();
          final line = layoutLine(a, s);
          final box = line == null ? tp.size : Size(line.width, tp.height);
          if (a.bg != null) canvas.drawRect(textBgRect(box, a.size), Paint()..color = a.bg!);
          if (line == null) {
            tp.paint(canvas, Offset.zero);
          } else if (staysInPage(a, p, s)) {
            paintGlyphs(canvas, a, s, line, line.from, line.to); // the rest is still in the page
          } else {
            paintGlyphs(canvas, a, s, line, 0, a.text.length);
          }
          if (selIds.contains(a.id) || a.id == selId) _selBox(canvas, Offset.zero & box, tint: false);
          canvas.restore();
        case AType.image:
          _paintImage(canvas, a, turns);
      }
      if ((selIds.contains(a.id) || a.id == selId) && bounds != null) _selBox(canvas, bounds);
    }
    // alignment guides while dragging
    if (guides.isNotEmpty) {
      final gp = Paint()
        ..color = const Color(0xFFE5197E)
        ..strokeWidth = 1.2 / zoom;
      for (final (a, b) in guides) {
        final len = (b - a).distance;
        if (len <= 0) continue;
        final dir = (b - a) / len;
        for (double t = 0; t < len; t += 8 / zoom) {
          canvas.drawLine(a + dir * t, a + dir * math.min(len, t + 4 / zoom), gp);
        }
      }
    }
  }

  void _paintImage(Canvas canvas, Annot a, int turns) {
    final im = s.images[a.imageKey];
    canvas.save();
    canvas.translate(a.a.dx, a.a.dy);
    if (turns != 0) canvas.rotate(-turns * math.pi / 2);
    canvas.translate(a.w / 2, a.h / 2);
    if (a.angle != 0) canvas.rotate(a.angle);
    final r = Rect.fromLTWH(-a.w / 2, -a.h / 2, a.w, a.h);
    final selected = a.id == selId && selIds.length <= 1;
    final inGroup = !selected && selIds.contains(a.id);
    final pic = selected && s.previewFor == a.id && s.preview != null ? s.preview! : im?.image;
    if (pic != null) {
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, a.opacity.clamp(0.0, 1.0));
      if (selected && s.panel == 'adjust' && !s.adjust.neutral) paint.colorFilter = ColorFilter.matrix(s.adjust.matrix());
      canvas.drawImageRect(pic, Rect.fromLTWH(0, 0, pic.width.toDouble(), pic.height.toDouble()), r, paint);
      final st = stroke;
      if (selected && st != null && im != null && st.pts.isNotEmpty) {
        final k = a.w / im.image.width;
        canvas.save();
        canvas.clipRect(r);
        final sp = Paint()
          ..color = st.erase ? const Color(0xAAFFFFFF) : st.color
          ..strokeWidth = st.size * k
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke;
        final path = Path()..moveTo(r.left + st.pts.first.dx * k, r.top + st.pts.first.dy * k);
        for (final q in st.pts.skip(1)) {
          path.lineTo(r.left + q.dx * k, r.top + q.dy * k);
        }
        if (st.pts.length == 1) path.lineTo(r.left + st.pts.first.dx * k + .01, r.top + st.pts.first.dy * k);
        canvas.drawPath(path, sp);
        canvas.restore();
      }
    }
    if (inGroup) _selBox(canvas, r);
    if (selected) {
      if (s.imgMode != 'crop') {
        // move handle (works in every image mode)
        final m = Offset(r.left - 16 / zoom, r.top - 16 / zoom);
        canvas.drawLine(m, r.topLeft, Paint()
          ..color = const Color(0xFFD6342C)
          ..strokeWidth = 1.5 / zoom);
        canvas.drawCircle(m, 9 / zoom, Paint()..color = const Color(0xFFD6342C));
        final w = Paint()
          ..color = Colors.white
          ..strokeWidth = 1.6 / zoom
          ..strokeCap = StrokeCap.round;
        final k = 5 / zoom;
        canvas.drawLine(m - Offset(k, 0), m + Offset(k, 0), w);
        canvas.drawLine(m - Offset(0, k), m + Offset(0, k), w);
      }
      if (s.imgMode == 'crop') {
        final c = s.crop;
        final cr = Rect.fromLTRB(r.left + c.left * a.w, r.top + c.top * a.h, r.left + c.right * a.w, r.top + c.bottom * a.h);
        canvas.drawPath(Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(r)
          ..addRect(cr), Paint()..color = const Color(0x99000000));
        canvas.drawRect(cr, Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 / zoom);
        for (final q in [cr.topLeft, cr.topRight, cr.bottomRight, cr.bottomLeft]) {
          _knob(canvas, q);
        }
      } else {
        _selBox(canvas, r);
        if (s.imgMode == '') {
          for (final q in [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft]) {
            _knob(canvas, q);
          }
          final top = Offset(0, r.top - 26 / zoom);
          canvas.drawLine(Offset(0, r.top), top, Paint()
            ..color = const Color(0xFFD6342C)
            ..strokeWidth = 1.5 / zoom);
          _knob(canvas, top, round: true);
        }
      }
    }
    canvas.restore();
  }

  void _knob(Canvas c, Offset q, {bool round = false}) {
    final fill = Paint()..color = round ? const Color(0xFFD6342C) : Colors.white;
    final edge = Paint()
      ..color = round ? Colors.white : const Color(0xFFD6342C)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / zoom;
    if (round) {
      c.drawCircle(q, 7 / zoom, fill);
      c.drawCircle(q, 7 / zoom, edge);
    } else {
      final r = Rect.fromCenter(center: q, width: 11 / zoom, height: 11 / zoom);
      c.drawRect(r, fill);
      c.drawRect(r, edge);
    }
  }

  void _selBox(Canvas c, Rect r, {bool tint = true}) {
    final paint = Paint()
      ..color = const Color(0xFFD6342C)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1 / zoom;
    final rr = r.inflate(1 / zoom);
    if (tint) c.drawRect(rr, Paint()..color = const Color(0x141E6FD9)); // selection highlight (not behind text)
    const dash = 3.0;
    for (final (a, b) in [(rr.topLeft, rr.topRight), (rr.topRight, rr.bottomRight), (rr.bottomRight, rr.bottomLeft), (rr.bottomLeft, rr.topLeft)]) {
      final len = (b - a).distance, dir = (b - a) / len;
      for (double t = 0; t < len; t += dash * 2 / zoom) {
        c.drawLine(a + dir * t, a + dir * math.min(len, t + dash / zoom), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant OverlayPainter old) => true;
}

/// One page: rendered image, annotation overlay, inline text editor, form fields and input handling.
class PageWidget extends StatefulWidget {
  const PageWidget(
      {super.key,
      required this.s,
      required this.page,
      required this.onEditExisting,
      required this.onOcrArea,
      required this.onImageArea,
      required this.onEndEdit,
      required this.onBakeStroke,
      required this.onImagePlaced,
      this.onNewText});
  final EditorState s;
  final PageItem page;
  final Future<Annot?> Function(PageItem page, TLine line, Color bg, Color fg, {bool type, Uint8List? patch}) onEditExisting;
  final Future<void> Function(PageItem page, Rect area) onOcrArea;
  final Future<Annot?> Function(PageItem page, Rect area) onImageArea;
  final Future<void> Function() onEndEdit;
  final Future<void> Function(Annot a, Stroke st) onBakeStroke;
  final void Function(Annot a) onImagePlaced;
  /// A new text box was started (to match it to the document's font).
  final Future<void> Function(PageItem page, Annot a)? onNewText;

  @override
  State<PageWidget> createState() => _PageWidgetState();
}

enum _Drag { none, move, resize, rotate, crop, paint }

class _PageWidgetState extends State<PageWidget> {
  ui.Image? _img;
  String _imgKey = '';
  Annot? _draft;
  Offset? _down;
  Annot? _drag;
  Annot? _orig;
  _Drag _mode = _Drag.none;
  int _corner = 0; // resize: corner index; crop: 0-3 corners, 4 move
  Rect _crop0 = Rect.zero;
  double _angle0 = 0;
  Stroke? _stroke;
  bool _moved = false;
  bool _grabbed = false; // item picked up with a tool other than Select
  DateTime _lastTap = DateTime(0);
  Future<ByteData?>? _pixels;
  ui.Image? _pixelsOf;
  TLine? _hover;

  /// Background and text colour of an area of the rendered page.
  /// The page's background where [r] is, rebuilt from the rows just above and
  /// below it, so hiding the original text leaves no visible box on coloured or
  /// shaded backgrounds. Null when a flat [bg] colour already matches.
  Future<Uint8List?> _backgroundPatch(Rect r, Color bg) async {
    final im = _img;
    if (im == null) return null;
    final bd = await _pixels;
    if (bd == null) return null;
    final k = im.width / s.baseSize(p).width;
    final x0 = (r.left * k).floor().clamp(0, im.width - 1), y0 = (r.top * k).floor().clamp(0, im.height - 1);
    final x1 = (r.right * k).ceil().clamp(x0 + 1, im.width), y1 = (r.bottom * k).ceil().clamp(y0 + 1, im.height);
    final w = x1 - x0, h = y1 - y0;
    if (w * h > 4000000) return null;
    final bgr = (bg.r * 255).round(), bgg = (bg.g * 255).round(), bgb = (bg.b * 255).round();
    List<int> px(int x, int y) {
      final v = bd.getUint32((y.clamp(0, im.height - 1) * im.width + x) * 4);
      return [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255];
    }

    int dist(List<int> c) => (c[0] - bgr).abs() + (c[1] - bgg).abs() + (c[2] - bgb).abs();
    // for each column: the nearest background-like pixel above and below
    List<int> sample(int x, int from, int step) {
      for (var i = 0; i < 4; i++) {
        final c = px(x, from + step * i);
        if (dist(c) < 90) return c;
      }
      return [bgr, bgg, bgb];
    }

    var spread = 0;
    final above = <List<int>>[], below = <List<int>>[];
    for (var x = x0; x < x1; x++) {
      final a = sample(x, y0 - 2, -1), b = sample(x, y1 + 1, 1);
      above.add(a);
      below.add(b);
      spread = math.max(spread, math.max(dist(a), dist(b)));
    }
    if (spread < 14) return null; // flat: a plain colour patch is exact
    final out = imgp.Image(width: w, height: h);
    for (var y = 0; y < h; y++) {
      final t = h == 1 ? 0.0 : y / (h - 1);
      for (var x = 0; x < w; x++) {
        final a = above[x], b = below[x];
        out.setPixelRgb(x, y, (a[0] + (b[0] - a[0]) * t).round(), (a[1] + (b[1] - a[1]) * t).round(), (a[2] + (b[2] - a[2]) * t).round());
      }
    }
    return imgp.encodePng(out, level: 4);
  }

  Future<(Color, Color)> _sampleColors(Rect r) async {
    final img = _img;
    if (img == null) return (Colors.white, Colors.black);
    if (!identical(_pixelsOf, img)) {
      _pixelsOf = img;
      _pixels = img.toByteData(format: ui.ImageByteFormat.rawRgba);
    }
    final bd = await _pixels;
    if (bd == null) return (Colors.white, Colors.black);
    final k = img.width / s.baseSize(p).width;
    final x0 = (r.left * k).floor().clamp(0, img.width - 1), y0 = (r.top * k).floor().clamp(0, img.height - 1);
    final x1 = (r.right * k).ceil().clamp(x0 + 1, img.width), y1 = (r.bottom * k).ceil().clamp(y0 + 1, img.height);
    int px(int x, int y) => bd.getUint32((y * img.width + x) * 4); // RGBA
    final counts = <int, int>{};
    void edge(int x, int y) {
      final v = px(x, y) & 0xF8F8F800;
      counts[v] = (counts[v] ?? 0) + 1;
    }
    for (var x = x0; x < x1; x++) {
      edge(x, y0);
      edge(x, y1 - 1);
    }
    for (var y = y0; y < y1; y++) {
      edge(x0, y);
      edge(x1 - 1, y);
    }
    final bgv = counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    int ch(int v, int sh) => (v >> sh) & 0xFF;
    final br = ch(bgv, 24) + 4, bgG = ch(bgv, 16) + 4, bb = ch(bgv, 8) + 4;
    var best = 0, fg = 0xFF000000;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final v = px(x, y);
        final d = (ch(v, 24) - br).abs() + (ch(v, 16) - bgG).abs() + (ch(v, 8) - bb).abs();
        if (d > best) {
          best = d;
          fg = v;
        }
      }
    }
    final bg = (br > 250 && bgG > 250 && bb > 250) ? Colors.white : Color.fromARGB(255, br.clamp(0, 255), bgG.clamp(0, 255), bb.clamp(0, 255));
    final fgc = best < 60 ? Colors.black : Color.fromARGB(255, ch(fg, 24), ch(fg, 16), ch(fg, 8));
    return (bg, fgc);
  }

  TLine? _lineAt(Offset pt) {
    for (final l in s.linesOf(p)) {
      if (l.bounds.inflate(2).contains(pt) && !s.coveredByWhiteout(p, l.bounds)) return l;
    }
    return null;
  }

  /// The smallest picture of the original PDF under [pt] that hasn't been picked up yet.
  Rect? _pdfImageAt(Offset pt) {
    Rect? best;
    for (final r in s.imageRectsOf(p)) {
      if (!r.contains(pt) || s.coveredByWhiteout(p, r)) continue;
      if (best == null || r.width * r.height < best.width * best.height) best = r;
    }
    return best;
  }

  bool _lifting = false;

  // ---- Normal mode: selecting the PDF's text ----
  bool _textSelecting = false;
  Timer? _textTimer;
  DateTime _lastTextTap = DateTime(0);
  Offset _lastTextPt = Offset.zero;
  int _clicks = 0;

  List<TLine> get _textLines => s.linesOf(p);

  /// Text position under [pt]; with [exact] false, the nearest one (for dragging).
  TPos? _posAt(Offset pt, {bool exact = true}) {
    final lines = _textLines;
    int? best;
    double bestD = double.infinity;
    for (var i = 0; i < lines.length; i++) {
      final b = lines[i].bounds;
      if (s.coveredByWhiteout(p, b)) continue;
      if (b.inflate(2).contains(pt)) {
        best = i;
        break;
      }
      if (exact) continue;
      final dy = pt.dy < b.top ? b.top - pt.dy : (pt.dy > b.bottom ? pt.dy - b.bottom : 0.0);
      final dx = pt.dx < b.left ? b.left - pt.dx : (pt.dx > b.right ? pt.dx - b.right : 0.0);
      final d = dy * 4 + dx;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    if (best == null) return null;
    final bx = lines[best].charBoxes;
    var ch = bx.indexWhere((r) => pt.dx < r.center.dx);
    if (ch < 0) ch = bx.length;
    return (line: best, ch: ch);
  }

  void _selectWord(TPos pos) {
    final t = _textLines[pos.line].text;
    if (t.isEmpty) return;
    var a = pos.ch.clamp(0, t.length - 1), b = a;
    bool word(int i) => t[i].trim().isNotEmpty;
    if (!word(a) && a > 0 && word(a - 1)) a = b = a - 1;
    final w = word(a);
    while (a > 0 && word(a - 1) == w) {
      a--;
    }
    while (b < t.length && word(b) == w) {
      b++;
    }
    s.textSel = TextSel(p.id, (line: pos.line, ch: a), (line: pos.line, ch: b));
  }

  void _textDown(Offset pt, ui.PointerDeviceKind kind) {
    final pos = _posAt(pt);
    final now = DateTime.now();
    final quick = now.difference(_lastTextTap).inMilliseconds < 450 && (pt - _lastTextPt).distance * s.zoom < 8;
    _clicks = quick ? _clicks + 1 : 1;
    _lastTextTap = now;
    _lastTextPt = pt;
    if (s.sel != null) {
      s.sel = null;
      s.multi.clear();
      s.clearImageModes();
    }
    if (pos == null) {
      if (s.textSel != null) s.textSel = null;
      s.touch();
      return;
    }
    if (kind == ui.PointerDeviceKind.touch) {
      // touch: hold to select a word (a quick swipe still scrolls)
      if (s.textSel != null) s.textSel = null;
      s.touch();
      final downAt = _down;
      _textTimer = Timer(const Duration(milliseconds: 450), () {
        _textTimer = null;
        if (!mounted || _down == null || !identical(_down, downAt)) return;
        _lock(true);
        HapticFeedback.selectionClick();
        _selectWord(pos);
        _textSelecting = true;
        setState(() {});
      });
      return;
    }
    _lock(true);
    final kb = HardwareKeyboard.instance;
    final ts = s.textSel;
    if (_clicks == 2) {
      _selectWord(pos);
    } else if (_clicks >= 3) {
      final n = _textLines[pos.line].text.length;
      s.textSel = TextSel(p.id, (line: pos.line, ch: 0), (line: pos.line, ch: n));
    } else if (kb.isShiftPressed && ts != null && ts.page == p.id) {
      ts.focus = pos;
    } else {
      s.textSel = TextSel(p.id, pos, pos);
    }
    _textSelecting = true;
    s.touch();
  }

  // ---- moving one item or a group, with alignment guides ----
  Map<int, Annot> _group = {};
  List<Annot> _groupObjs = [];
  Rect _r0 = Rect.zero;
  List<Rect> _targets = [];
  List<(Offset, Offset)> _guides = const [];

  void _beginMove(Annot hit) {
    final ids = s.sel?.page == p.id && s.selIds.contains(hit.id) ? s.selIds : {hit.id};
    _groupObjs = [for (final a in p.annots) if (ids.contains(a.id)) a];
    if (_groupObjs.isEmpty) _groupObjs = [hit];
    _group = {for (final a in _groupObjs) a.id: a.copy()};
    _r0 = _groupObjs.map((a) => annotBounds(s, p, a)).reduce((x, y) => x.expandToInclude(y));
    _drag = hit;
    _orig = hit.copy();
    _mode = _Drag.move;
    final moving = {for (final a in _groupObjs) a.id, for (final a in _groupObjs) if (a.link != null) a.link!};
    _targets = [
      Offset.zero & s.baseSize(p),
      for (final a in p.annots)
        if (!moving.contains(a.id)) annotBounds(s, p, a),
      for (final l in s.linesOf(p))
        if (!s.coveredByWhiteout(p, l.bounds)) l.bounds,
      for (final r in s.imageRectsOf(p))
        if (!s.coveredByWhiteout(p, r)) r,
    ];
  }

  void _moveGroup(Offset pt) {
    var d = pt - _down!;
    final guides = <(Offset, Offset)>[];
    if (!HardwareKeyboard.instance.isAltPressed) {
      final r = _r0.shift(d), thr = 6 / s.zoom;
      double bestX = thr, bestY = thr;
      double? dx, dy, lx, ly;
      Rect? tx, ty;
      for (final t in _targets) {
        for (final tv in [t.left, t.center.dx, t.right]) {
          for (final mv in [r.left, r.center.dx, r.right]) {
            if ((tv - mv).abs() < bestX) {
              bestX = (tv - mv).abs();
              dx = tv - mv;
              lx = tv;
              tx = t;
            }
          }
        }
        for (final tv in [t.top, t.center.dy, t.bottom]) {
          for (final mv in [r.top, r.center.dy, r.bottom]) {
            if ((tv - mv).abs() < bestY) {
              bestY = (tv - mv).abs();
              dy = tv - mv;
              ly = tv;
              ty = t;
            }
          }
        }
      }
      d += Offset(dx ?? 0, dy ?? 0);
      final r2 = _r0.shift(d), e = 6 / s.zoom;
      if (lx != null && tx != null) guides.add((Offset(lx, math.min(r2.top, tx.top) - e), Offset(lx, math.max(r2.bottom, tx.bottom) + e)));
      if (ly != null && ty != null) guides.add((Offset(math.min(r2.left, ty.left) - e, ly), Offset(math.max(r2.right, ty.right) + e, ly)));
    }
    _guides = guides;
    for (final a in _groupObjs) {
      final o = _group[a.id];
      if (o == null) continue;
      a
        ..a = o.a
        ..b = o.b
        ..pts = List.of(o.pts)
        ..shift(d);
    }
  }

  /// Turn the PDF's own line or picture into a selected item; if the button is
  /// still held when it's ready, keep dragging it.
  Future<void> _lift(TLine? l, Rect? ir, {bool additive = false}) async {
    if (_lifting) return;
    _lifting = true;
    final downAt = _down;
    final keep = additive && s.sel?.page == p.id ? s.selIds : <int>{};
    Annot? a;
    try {
      if (l != null) {
        final (bg, fg) = await _sampleColors(l.bounds);
        a = await widget.onEditExisting(p, l, bg, fg, type: false, patch: await _backgroundPatch(l.bounds.inflate(1), bg));
      } else if (ir != null) {
        a = await widget.onImageArea(p, ir);
      }
    } finally {
      _lifting = false;
    }
    if (!mounted) return;
    if (a != null) {
      s.multi.clear();
      if (keep.isNotEmpty) s.multi.addAll({...keep, a.id});
      s.sel = (page: p.id, annot: a.id);
    }
    if (a != null && _down != null && identical(_down, downAt)) {
      _beginMove(a);
    } else if (_down == null) {
      _lock(false);
    }
    setState(() {});
  }

  /// What the pointer is over in the Select tool, for a hover highlight.
  Rect? _hoverBoxAt(Offset pt) {
    final hit = hitTest(s, p, pt, 6 / s.zoom);
    if (hit != null) {
      if (hit.type == AType.text) return hit.a & textSize(hit, s);
      if (hit.type == AType.image) return null; // has its own frame
      return hit.type == AType.pen || hit.type == AType.line ? null : hit.rect;
    }
    if (!s.editorMode) return null; // Normal mode doesn't pick up the PDF's own content
    if (s.intrinsicRot(p) == 0) {
      final l = _lineAt(pt);
      if (l != null) return l.bounds.inflate(1);
    }
    if (s.totalRot(p) == 0) return _pdfImageAt(pt);
    return null;
  }

  Rect? _hoverBox;
  bool _hoverText = false;

  EditorState get s => widget.s;
  PageItem get p => widget.page;

  void _ensureImage(double zoom) {
    if (p.src < 0) return;
    if (s.pinching && _img != null) return; // scale the current image until the pinch ends
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final want = (s.baseSize(p).width * zoom * dpr).clamp(64, 4000);
    final bucket = (want / 128).ceil() * 128; // re-render in steps
    final key = '${p.src}:${p.index}:$bucket';
    if (key == _imgKey) return;
    _imgKey = key;
    PageRenderer.render(s, p, bucket, wanted: () => mounted && _imgKey == key).then((im) {
      if (im == null) return;
      if (!mounted || _imgKey != key) return im.dispose();
      setState(() {
        _img?.dispose();
        _img = im;
      });
    });
  }

  @override
  void dispose() {
    _img?.dispose();
    super.dispose();
  }

  Offset _pt(Offset local) => local / s.zoom;

  /// Handles of the selected image on this page, or null.
  (Annot, ImgGeo)? get _selImage {
    final a = s.selected;
    if (a == null || a.type != AType.image || s.sel!.page != p.id) return null;
    return (a, ImgGeo(a, s.totalRot(p)));
  }

  bool _startImageDrag(Offset pt) {
    final si = _selImage;
    if (si == null) return false;
    final (a, g) = si;
    final l = g.local(pt), hw = a.w / 2, hh = a.h / 2, tol = 10 / s.zoom;
    _orig = a.copy();
    _drag = a;
    if (s.imgMode == 'crop') {
      final c = s.crop;
      final corners = [Offset(-hw + c.left * a.w, -hh + c.top * a.h), Offset(-hw + c.right * a.w, -hh + c.top * a.h), Offset(-hw + c.right * a.w, -hh + c.bottom * a.h), Offset(-hw + c.left * a.w, -hh + c.bottom * a.h)];
      _crop0 = c;
      for (var i = 0; i < 4; i++) {
        if ((l - corners[i]).distance < tol * 1.4) {
          _mode = _Drag.crop;
          _corner = i;
          return true;
        }
      }
      if (Rect.fromPoints(corners[0], corners[2]).contains(l)) {
        _mode = _Drag.crop;
        _corner = 4;
        return true;
      }
      _drag = null;
      return true; // swallow taps outside the crop box while cropping
    }
    // the move handle above the top-left corner
    final mk = Offset(-hw - 16 / s.zoom, -hh - 16 / s.zoom);
    if ((l - mk).distance < tol * 1.4) {
      _mode = _Drag.move;
      return true;
    }
    if (s.imgMode == 'paint' || s.imgMode == 'erase') {
      if (!g.inside(pt)) {
        _drag = null;
        return false;
      }
      final im = s.images[a.imageKey];
      if (im == null) return false;
      final k = im.image.width / a.w;
      _stroke = Stroke(s.brushColor, s.brushSize * k, s.imgMode == 'erase')..pts.add((l + Offset(hw, hh)) * k);
      _mode = _Drag.paint;
      return true;
    }
    if ((l - Offset(0, -hh - 26 / s.zoom)).distance < tol * 1.3) {
      _mode = _Drag.rotate;
      _angle0 = math.atan2((g.toU(pt) - g.c).dy, (g.toU(pt) - g.c).dx);
      return true;
    }
    final corners = [Offset(-hw, -hh), Offset(hw, -hh), Offset(hw, hh), Offset(-hw, hh)];
    for (var i = 0; i < 4; i++) {
      if ((l - corners[i]).distance < tol * 1.4) {
        _mode = _Drag.resize;
        _corner = i;
        return true;
      }
    }
    if (g.inside(pt, 2 / s.zoom)) {
      _mode = _Drag.move;
      return true;
    }
    _drag = null;
    return false;
  }

  void _dragImage(Offset pt) {
    final a = _drag!, o = _orig!, turns = s.totalRot(p);
    final g0 = ImgGeo(o, turns);
    switch (_mode) {
      case _Drag.move:
        if (_moved) a.a = o.a + (pt - _down!);
      case _Drag.rotate:
        final v = g0.toU(pt) - g0.c;
        var ang = o.angle + math.atan2(v.dy, v.dx) - _angle0;
        final deg = ang * 180 / math.pi;
        final snap = (deg / 15).round() * 15;
        if ((deg - snap).abs() < 3) ang = snap * math.pi / 180;
        a.angle = ang;
      case _Drag.resize:
        final sx = (_corner == 1 || _corner == 2) ? 1.0 : -1.0, sy = _corner >= 2 ? 1.0 : -1.0;
        final opp = g0.c + _rot(Offset(-sx * o.w / 2, -sy * o.h / 2), o.angle); // fixed corner, U frame
        final d = _rot(g0.toU(pt) - opp, -o.angle);
        final nw = math.max(12.0, sx * d.dx), nh = nw * o.h / o.w;
        final nc = opp + _rot(Offset(sx * nw / 2, sy * nh / 2), o.angle);
        a
          ..w = nw
          ..h = nh
          ..a = o.a + g0.uToPage(nc - Offset(nw / 2, nh / 2));
      case _Drag.crop:
        final l = g0.local(pt), l0 = g0.local(_down!);
        final dx = (l.dx - l0.dx) / o.w, dy = (l.dy - l0.dy) / o.h, c = _crop0;
        const m = .03;
        s.crop = switch (_corner) {
          0 => Rect.fromLTRB((c.left + dx).clamp(0, c.right - m), (c.top + dy).clamp(0, c.bottom - m), c.right, c.bottom),
          1 => Rect.fromLTRB(c.left, (c.top + dy).clamp(0, c.bottom - m), (c.right + dx).clamp(c.left + m, 1), c.bottom),
          2 => Rect.fromLTRB(c.left, c.top, (c.right + dx).clamp(c.left + m, 1), (c.bottom + dy).clamp(c.top + m, 1)),
          3 => Rect.fromLTRB((c.left + dx).clamp(0, c.right - m), c.top, c.right, (c.bottom + dy).clamp(c.top + m, 1)),
          _ => c.shift(Offset(dx.clamp(-c.left, 1 - c.right), dy.clamp(-c.top, 1 - c.bottom))),
        };
      case _Drag.paint:
        final im = s.images[a.imageKey];
        if (im == null) return;
        final k = im.image.width / o.w;
        final q = (g0.local(pt) + Offset(o.w / 2, o.h / 2)) * k;
        if ((q - _stroke!.pts.last).distance > 1) _stroke!.pts.add(q);
      case _Drag.none:
        break;
    }
  }

  /// Abandon the gesture in progress (a second finger started a pinch-zoom).
  void _cancelGesture() {
    if (_mode == _Drag.move) {
      for (final a in _groupObjs) {
        final o = _group[a.id];
        if (o != null) a..a = o.a..b = o.b..pts = List.of(o.pts);
      }
      _guides = const [];
    } else if (_drag != null && _orig != null && _mode != _Drag.paint && _mode != _Drag.crop) {
      _drag!
        ..a = _orig!.a
        ..b = _orig!.b
        ..pts = List.of(_orig!.pts)
        ..w = _orig!.w
        ..h = _orig!.h
        ..angle = _orig!.angle;
    }
    _down = null;
    _draft = null;
    _drag = null;
    _orig = null;
    _stroke = null;
    _mode = _Drag.none;
    if (mounted) setState(() {});
  }

  void _onDown(PointerDownEvent e) {
    if (e.buttons > 1 && e.kind == ui.PointerDeviceKind.mouse) return;
    if (s.pinching) return;
    if (_down != null) {
      _cancelGesture(); // second finger on this page: it's a pinch
      return;
    }
    final pt = _pt(e.localPosition), tol = 8 / s.zoom;
    if (s.editingText != null) {
      widget.onEndEdit();
      if (s.tool == Tool.text) {
        _down = null;
        return;
      }
    }
    _down = pt;
    _moved = false;
    _mode = _Drag.none;
    _grabbed = false;
    // With the text tools, pressing on an item you added (edited text, a text box,
    // an image, a shape) selects it and lets you drag it, as in the Select tool.
    if (s.tool == Tool.edittext || s.tool == Tool.text) {
      if (_startImageDrag(pt)) {
        if (_mode == _Drag.move) _beginMove(_drag!);
        _grabbed = true;
        _lock(true);
        setState(() {});
        return;
      }
      final hit = hitTest(s, p, pt, tol);
      if (hit != null && hit.type != AType.whiteout && hit.type != AType.highlight) {
        if (s.sel?.annot != hit.id) s.clearImageModes();
        if (!(s.sel?.page == p.id && s.selIds.contains(hit.id))) s.selectOnly(p, hit);
        _beginMove(hit);
        _grabbed = true;
        _lock(true);
        s.touch();
        setState(() {});
        return;
      }
    }
    switch (s.tool) {
      case Tool.select:
        final kb = HardwareKeyboard.instance;
        final additive = s.multiMode || kb.isShiftPressed || kb.isControlPressed || kb.isMetaPressed;
        if (!additive && s.selIds.length <= 1 && _startImageDrag(pt)) {
          if (_mode == _Drag.move) _beginMove(_drag!);
          _lock(true);
          break;
        }
        final hit = hitTest(s, p, pt, tol);
        if (hit != null && s.textSel != null) s.textSel = null;
        if (hit != null) {
          if (additive) {
            s.toggleInSelection(p, hit);
            s.clearImageModes();
            if (!s.selIds.contains(hit.id)) {
              s.touch();
              break; // removed from the selection
            }
          } else if (s.sel?.page == p.id && s.selIds.contains(hit.id)) {
            s.sel = (page: p.id, annot: hit.id); // keep the group, drag it
          } else {
            if (s.sel?.annot != hit.id) s.clearImageModes();
            s.selectOnly(p, hit);
          }
          _beginMove(hit);
          _lock(true);
          s.touch();
        } else if (!s.editorMode) {
          // Normal mode: select the PDF's text, as in a reader.
          _textDown(pt, e.kind);
        } else {
          // Editor mode, nothing added here: pick up the PDF's own text line or picture.
          final l = s.intrinsicRot(p) == 0 ? _lineAt(pt) : null;
          final ir = l == null && s.totalRot(p) == 0 ? _pdfImageAt(pt) : null;
          if (l != null || ir != null) {
            _lock(true);
            _lift(l, ir, additive: additive);
          } else if (s.sel != null && !additive) {
            s.sel = null;
            s.multi.clear();
            s.clearImageModes();
            s.touch();
          }
        }
      case Tool.highlight:
      case Tool.rect:
      case Tool.line:
      case Tool.whiteout:
        final type = {Tool.highlight: AType.highlight, Tool.rect: AType.rect, Tool.line: AType.line, Tool.whiteout: AType.whiteout}[s.tool]!;
        _draft = Annot(id: s.nextId(), type: type, a: pt, b: pt,
            color: type == AType.highlight ? s.hlColor : type == AType.whiteout ? Colors.white : s.color, width: s.strokeWidth);
        _lock(true);
      case Tool.pen:
        _draft = Annot(id: s.nextId(), type: AType.pen, pts: [pt], color: s.color, width: s.strokeWidth);
        _lock(true);
      case Tool.ocr:
      case Tool.imgarea:
        _draft = Annot(id: s.nextId(), type: AType.rect, a: pt, b: pt, color: const Color(0xFFD6342C), width: 1.2 / s.zoom);
        _lock(true);
      default:
        _lock(true);
    }
    setState(() {});
  }

  void _onMove(PointerMoveEvent e) {
    if (_down == null) return;
    if (s.pinching) {
      _cancelGesture();
      return;
    }
    final pt = _pt(e.localPosition);
    if ((pt - _down!).distance * s.zoom > 3) _moved = true;
    if (_textTimer != null && (pt - _down!).distance * s.zoom > 8) {
      // touch moved before the long-press: it's a scroll, not a selection
      _textTimer!.cancel();
      _textTimer = null;
    }
    if (_textSelecting) {
      final q = _posAt(pt, exact: false);
      final ts = s.textSel;
      if (q != null && ts != null && ts.page == p.id) setState(() => ts.focus = q);
      return;
    }
    if (_drag != null && _orig != null) {
      if (_mode == _Drag.move) {
        if (_moved) _moveGroup(pt);
      } else if (_drag!.type == AType.image && _mode != _Drag.none) {
        _dragImage(pt);
      }
      setState(() {});
      return;
    }
    final d = _draft;
    if (d == null) return;
    if (d.type == AType.pen) {
      if ((pt - d.pts.last).distance * s.zoom > 1.5) d.pts.add(pt);
    } else {
      d.b = pt;
    }
    setState(() {});
  }

  Future<void> _onUp(PointerUpEvent e) async {
    final pt = _pt(e.localPosition);
    final wasMoved = _moved;
    if (_down == null) return;
    _down = null;
    _lock(false);
    _guides = const [];
    _textTimer?.cancel();
    _textTimer = null;
    if (_textSelecting) {
      _textSelecting = false;
      if (s.textSel?.isEmpty ?? false) s.textSel = null;
      s.touch();
      return;
    }
    if (_drag != null) {
      final a = _drag!, mode = _mode;
      _drag = null;
      _orig = null;
      _mode = _Drag.none;
      if (mode == _Drag.paint) {
        final st = _stroke;
        _stroke = null;
        if (st != null) await widget.onBakeStroke(a, st);
      } else if (mode == _Drag.crop) {
        s.touch();
      } else if (wasMoved || mode == _Drag.resize || mode == _Drag.rotate) {
        s.commit();
      } else if (_grabbed && a.type == AType.text) {
        // a click (no drag) on a text item with a text tool types into it
        s.editingText = a.id;
        s.selAll = false;
        s.touch();
      } else {
        final now = DateTime.now();
        if (a.type == AType.text && now.difference(_lastTap).inMilliseconds < 450) {
          s.editingText = a.id;
          s.selAll = false;
          s.touch();
        }
        _lastTap = now;
      }
      setState(() {});
      return;
    }
    final d = _draft;
    _draft = null;
    if (d != null && (s.tool == Tool.ocr || s.tool == Tool.imgarea)) {
      setState(() {});
      final r = d.rect;
      if (r.width * s.zoom < 8 || r.height * s.zoom < 8) return;
      if (s.tool == Tool.ocr) {
        await widget.onOcrArea(p, r);
      } else {
        await widget.onImageArea(p, r);
      }
      return;
    }
    if (d != null) {
      final big = d.type == AType.pen ? d.pts.length > 1 : (d.b - d.a).distance * s.zoom > 4;
      if (big) {
        p.annots.add(d);
        s.commit();
      }
      setState(() {});
      return;
    }
    if (wasMoved) return;
    switch (s.tool) {
      case Tool.edittext:
        final l = _lineAt(pt);
        if (l == null) return;
        if (s.intrinsicRot(p) != 0 && !l.ocr) return;
        final (bg, fg) = await _sampleColors(l.bounds);
        await widget.onEditExisting(p, l, bg, fg, patch: await _backgroundPatch(l.bounds.inflate(1), bg));
      case Tool.text:
        final hit = hitTest(s, p, pt, 6 / s.zoom);
        if (hit != null && hit.type == AType.text) {
          s.sel = (page: p.id, annot: hit.id);
          s.editingText = hit.id;
          s.selAll = false;
        } else {
          final turns = s.totalRot(p);
          final a = Annot(id: s.nextId(), type: AType.text, a: pt - _rot(Offset(0, s.fontSize * .6), -turns * math.pi / 2), text: '', size: s.fontSize,
              font: s.font, fam: s.font, bold: s.bold, italic: s.italic, color: s.color, bg: s.textBg);
          p.annots.add(a);
          s.sel = (page: p.id, annot: a.id);
          s.editingText = a.id;
          widget.onNewText?.call(p, a);
          s.selAll = false;
        }
        s.touch();
      case Tool.signature:
      case Tool.image:
        final key = s.pendingImage;
        final im = key == null ? null : s.images[key];
        if (im == null) return;
        final view = s.viewSize(p);
        final w = math.min(s.pendingWidth, view.width * .8), h = w * im.image.height / im.image.width;
        final turns = s.totalRot(p);
        final a = Annot(id: s.nextId(), type: AType.image, a: pt - _rot(Offset(w / 2, h / 2), -turns * math.pi / 2), imageKey: key, origKey: key, w: w, h: h);
        p.annots.add(a);
        s.sel = (page: p.id, annot: a.id);
        s.tool = Tool.select;
        s.commit();
        widget.onImagePlaced(a);
      default:
        break;
    }
  }

  void _lock(bool on) {
    if (s.scrollLocked != on) {
      s.scrollLocked = on;
      s.touch();
    }
  }

  /// The text field shown in place of a text annotation while it is being typed into.
  List<Widget> _inlineEditor(double zoom) {
    final id = s.editingText;
    if (id == null) return const [];
    Annot? a;
    for (final x in p.annots) {
      if (x.id == id) a = x;
    }
    if (a == null) return const [];
    final ed = a;
    final turns = s.totalRot(p);
    return [
      // round grip just outside the top-left corner: drag to move (handy on touch)
      Positioned(
        left: a.a.dx * zoom - 20,
        top: a.a.dy * zoom - 20,
        child: MouseRegion(
          cursor: SystemMouseCursors.move,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) => setState(() => ed.a += d.delta / zoom),
            onPanEnd: (_) => s.touch(),
            child: const Tooltip(
              message: 'Drag to move',
              child: CircleAvatar(radius: 8, backgroundColor: Color(0xFFD6342C), child: Icon(Icons.open_with, size: 11, color: Colors.white)),
            ),
          ),
        ),
      ),
      Positioned(
      left: a.a.dx * zoom,
      top: a.a.dy * zoom,
      child: Transform.rotate(
        angle: -turns * math.pi / 2,
        alignment: Alignment.topLeft,
        child: Transform.translate(
          offset: Offset(-InlineText.margin - .8, -InlineText.topMargin - .8 + baselineShift(a, s) * zoom), // .8: the frame
          child: InlineText(
            key: ValueKey('inline$id'),
            annot: a,
            style: annotTextStyle(a, zoom, s),
            span: (text, st) => typingSpan(ed, s, text, zoom, st),
            selectAll: s.selAll,
            onDone: widget.onEndEdit,
            onMove: (d) => setState(() => ed.a += _rot(d, -turns * math.pi / 2) / zoom),
            onMoveEnd: s.touch,
          ),
        ),
      ),
    ),
    ];
  }

  List<Widget> _formFields(double zoom) {
    if (p.src < 0 || s.totalRot(p) != 0 || s.tool != Tool.select) return const [];
    final out = <Widget>[];
    for (final f in s.sources[p.src].fields) {
      if (f.page != p.index) continue;
      final key = '${p.src}|${f.name}';
      final value = s.forms.containsKey(key) ? s.forms[key] : f.value;
      void set(dynamic v) {
        s.forms[key] = v;
        s.dirty.add(key);
      }

      for (var i = 0; i < f.rects.length; i++) {
        final r = f.rects[i];
        final rect = Rect.fromLTWH(r.left * zoom, r.top * zoom, r.width * zoom, r.height * zoom);
        Widget child;
        switch (f.kind) {
          case FieldKind.text:
            child = _FormText(
                key: ValueKey('f$key${s.forms[key] == null ? '' : 'v'}'),
                initial: (value ?? '').toString(),
                multiline: f.multiline,
                fontSize: math.max(8, math.min(rect.height * (f.multiline ? .5 : .62), 14 * zoom)),
                enabled: !f.readOnly,
                onChanged: set,
                onDone: s.commit);
          case FieldKind.check:
            child = Checkbox(
                value: value == true,
                onChanged: f.readOnly ? null : (v) {
                  set(v == true);
                  s.commit();
                });
          case FieldKind.radio:
            child = Radio<int>(
                value: i,
                groupValue: value is int ? value : -1,
                onChanged: f.readOnly ? null : (v) {
                  set(v);
                  s.commit();
                });
          case FieldKind.combo:
            child = DropdownButton<int>(
                isExpanded: true,
                isDense: true,
                value: value is int && value >= 0 && value < f.options.length ? value : null,
                items: [for (var j = 0; j < f.options.length; j++) DropdownMenuItem(value: j, child: Text(f.options[j], overflow: TextOverflow.ellipsis))],
                onChanged: f.readOnly ? null : (v) {
                  set(v);
                  s.commit();
                });
        }
        out.add(Positioned.fromRect(
            rect: rect,
            child: Container(
                color: const Color(0x14D6342C),
                child: FittedBox(fit: f.kind == FieldKind.text || f.kind == FieldKind.combo ? BoxFit.fill : BoxFit.contain, child: SizedBox(width: rect.width, height: rect.height, child: child)))));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final zoom = s.zoom, base = s.baseSize(p), view = s.viewSize(p);
    _ensureImage(zoom);
    final sel = s.sel?.page == p.id ? s.sel!.annot : null;
    final editing = s.tool == Tool.edittext;
    final selecting = s.tool == Tool.select;
    if (editing || selecting) s.ensureLines(p);
    if (selecting && s.editorMode && s.totalRot(p) == 0) s.imageRectsOf(p);
    final inline = _inlineEditor(zoom);
    final imgSel = _selImage != null;
    return SizedBox(
      width: view.width * zoom,
      height: view.height * zoom,
      child: DecoratedBox(
        decoration: const BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 10, offset: Offset(0, 3))]),
        child: RotatedBox(
          quarterTurns: s.totalRot(p),
          child: SizedBox(
            width: base.width * zoom,
            height: base.height * zoom,
            child: Stack(clipBehavior: Clip.none, children: [
              if (_img != null) Positioned.fill(child: RawImage(image: _img, fit: BoxFit.fill)),
              Positioned.fill(
                child: MouseRegion(
                  onHover: editing
                      ? (e) {
                          final l = _lineAt(_pt(e.localPosition));
                          if (!identical(l, _hover)) setState(() => _hover = l);
                        }
                      : selecting
                          ? (e) {
                              final q = _pt(e.localPosition);
                              final b = _down == null ? _hoverBoxAt(q) : null;
                              final ht = b == null && !s.editorMode && _posAt(q) != null;
                              if (b != _hoverBox || ht != _hoverText) {
                                setState(() {
                                  _hoverBox = b;
                                  _hoverText = ht;
                                });
                              }
                            }
                          : null,
                  onExit: (_) {
                    if (_hover != null || _hoverBox != null) {
                      setState(() {
                        _hover = null;
                        _hoverBox = null;
                      });
                    }
                  },
                  cursor: editing && _hover != null
                      ? SystemMouseCursors.text
                      : selecting && _hoverBox != null
                          ? SystemMouseCursors.move
                          : selecting && _hoverText
                              ? SystemMouseCursors.text
                      : s.tool == Tool.text
                          ? SystemMouseCursors.text
                          : imgSel && (s.imgMode == 'paint' || s.imgMode == 'erase')
                              ? SystemMouseCursors.precise
                              : MouseCursor.defer,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onDown,
                    onPointerMove: _onMove,
                    onPointerUp: _onUp,
                    onPointerCancel: (_) {
                      _down = null;
                      _draft = null;
                      _drag = null;
                      _stroke = null;
                      _lock(false);
                    },
                    child: CustomPaint(
                        painter: OverlayPainter(s, p, zoom, sel, _draft,
                            selIds: sel == null ? const {} : s.selIds,
                            textSel: s.textSel != null && s.textSel!.page == p.id ? s.textSel!.rects(s.linesOf(p)) : const [],
                            guides: _guides,
                            textLines: editing ? s.linesOf(p).where((l) => !s.coveredByWhiteout(p, l.bounds)).toList() : const [],
                            hover: _hover,
                            hoverBox: selecting && _down == null ? _hoverBox : null,
                            stroke: _stroke)),
                  ),
                ),
              ),
              ..._formFields(zoom),
              ...inline,
            ]),
          ),
        ),
      ),
    );
  }
}

/// A borderless, auto-sizing text field drawn exactly where the text sits on the page.
class InlineText extends StatefulWidget {
  const InlineText({super.key, required this.annot, required this.style, required this.span, required this.selectAll, required this.onDone, this.onMove, this.onMoveEnd});
  /// Space around the text field that can be grabbed to move the text.
  static const margin = 3.0, topMargin = 3.0;
  final void Function(Offset delta)? onMove;
  final VoidCallback? onMoveEnd;
  final Annot annot;
  final TextStyle style;
  final TextSpan Function(String text, TextStyle style) span;
  final bool selectAll;
  final Future<void> Function() onDone;
  @override
  State<InlineText> createState() => _InlineTextState();
}

/// Shows the text being typed with the original line's spacing.
class _LineController extends TextEditingController {
  _LineController(String text, this.span) : super(text: text);
  final TextSpan Function(String text, TextStyle style) span;
  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) => span(text, style ?? const TextStyle()); // falls back to plain until the item has the new text
}

class _InlineTextState extends State<InlineText> {
  late final TextEditingController c = _LineController(widget.annot.text, (t, st) => widget.span(t, st));
  final FocusNode f = FocusNode();

  @override
  void initState() {
    super.initState();
    c.selection = widget.selectAll ? TextSelection(baseOffset: 0, extentOffset: c.text.length) : TextSelection.collapsed(offset: c.text.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) f.requestFocus();
    });
  }

  @override
  void dispose() {
    c.dispose();
    f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tp = TextPainter(text: c.text.isEmpty ? TextSpan(text: 'W', style: widget.style) : TextSpan(children: [widget.span(c.text, widget.style), TextSpan(text: ' ', style: widget.style)]), textDirection: TextDirection.ltr)..layout();
    return Focus(
      onKeyEvent: (node, e) {
        if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
          widget.onDone();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: TextFieldTapRegion(
        child: Stack(clipBehavior: Clip.none, children: [
          // the frame around the field: drag it to move the text while editing
          Positioned.fill(
            child: MouseRegion(
              cursor: SystemMouseCursors.move,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: widget.onMove == null ? null : (d) => widget.onMove!(d.delta),
                onPanEnd: (_) {
                  widget.onMoveEnd?.call();
                  f.requestFocus();
                },
                onTap: () => f.requestFocus(),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(InlineText.margin, InlineText.topMargin, InlineText.margin, InlineText.margin),
            child: Container(
              decoration: BoxDecoration(color: widget.annot.bg ?? Colors.transparent, border: Border.all(color: const Color(0xFFD6342C), width: .8)), // transparent unless a background is chosen
              child: SizedBox(
                width: tp.width + 6,
                child: TextField(
                  controller: c,
                  focusNode: f,
                  style: widget.style,
                  maxLines: null,
                  cursorColor: const Color(0xFFD6342C),
                  cursorWidth: 1.5,
                  decoration: const InputDecoration.collapsed(hintText: ''),
                  onChanged: (v) => setState(() => widget.annot.text = v),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _FormText extends StatefulWidget {
  const _FormText({super.key, required this.initial, required this.multiline, required this.fontSize, required this.enabled, required this.onChanged, required this.onDone});
  final String initial;
  final bool multiline, enabled;
  final double fontSize;
  final void Function(String) onChanged;
  final VoidCallback onDone;
  @override
  State<_FormText> createState() => _FormTextState();
}

class _FormTextState extends State<_FormText> {
  late final TextEditingController c = TextEditingController(text: widget.initial);
  final FocusNode f = FocusNode();
  @override
  void initState() {
    super.initState();
    f.addListener(() {
      if (!f.hasFocus) widget.onDone();
    });
  }

  @override
  void dispose() {
    c.dispose();
    f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: c,
        focusNode: f,
        enabled: widget.enabled,
        maxLines: widget.multiline ? null : 1,
        expands: widget.multiline,
        style: TextStyle(fontSize: widget.fontSize, color: Colors.black),
        decoration: const InputDecoration(isCollapsed: true, border: InputBorder.none, contentPadding: EdgeInsets.symmetric(horizontal: 3, vertical: 2)),
        onChanged: widget.onChanged,
      );
}
