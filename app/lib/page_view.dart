import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart' as px;

import 'state.dart';

/// Renders a source page (unrotated) to a ui.Image at a given pixel width.
class PageRenderer {
  static final Map<String, ui.Image> _cache = {};
  static final Map<String, Future<ui.Image?>> _pending = {};
  static final List<String> _order = [];

  static Future<ui.Image?> render(EditorState s, PageItem p, int pxWidth) {
    final key = '${p.src}:${p.index}:$pxWidth';
    final hit = _cache[key];
    if (hit != null) return Future.value(hit);
    return _pending[key] ??= _doRender(s, p, pxWidth, key);
  }

  static Future<ui.Image?> _doRender(EditorState s, PageItem p, int pxWidth, String key) async {
    try {
      final page = s.sources[p.src].doc.pages[p.index];
      final base = s.baseSize(p);
      final w = pxWidth, h = (pxWidth * base.height / base.width).round();
      final im = await page.render(width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(),
          backgroundColor: 0xFFFFFFFF, rotationOverride: px.PdfPageRotation.none);
      if (im == null) return null;
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(im.pixels, im.width, im.height, ui.PixelFormat.bgra8888, c.complete);
      final out = await c.future;
      im.dispose();
      _cache[key] = out;
      _order.add(key);
      while (_order.length > 60) {
        _cache.remove(_order.removeAt(0))?.dispose();
      }
      return out;
    } catch (e) {
      debugPrint('render failed: $e');
      return null;
    } finally {
      _pending.remove(key);
    }
  }

  static void clear() {
    for (final i in _cache.values) {
      i.dispose();
    }
    _cache.clear();
    _order.clear();
  }
}

const _stdFallback = {
  'serif': ['Times', 'Liberation Serif', 'Noto Serif', 'serif'],
  'mono': ['Courier', 'Liberation Mono', 'monospace'],
  'sans': ['Helvetica', 'Liberation Sans', 'Roboto', 'sans-serif'],
};

TextStyle annotTextStyle(Annot a, double zoom, EditorState s) {
  final fam = a.font == 'doc' ? a.fam : a.font;
  final df = a.font == 'doc' && !a.fallback ? s.docFontByKey(a.docFont) : null;
  if (df != null && df.family != null) {
    return TextStyle(
        fontSize: a.size * zoom,
        color: a.color,
        fontFamily: df.family,
        fontFamilyFallback: _stdFallback[fam],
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

Size textSize(Annot a, EditorState s) {
  final tp = TextPainter(text: TextSpan(text: a.text.isEmpty ? ' ' : a.text, style: annotTextStyle(a, 1, s)), textDirection: TextDirection.ltr)..layout();
  return tp.size;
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
        final q = _toLocal(pt, a.a, turns);
        if (Rect.fromLTWH(0, 0, a.w, a.h).inflate(tol).contains(q)) return a;
    }
  }
  return null;
}

class OverlayPainter extends CustomPainter {
  OverlayPainter(this.s, this.p, this.zoom, this.selId, this.draft, {this.textLines = const [], this.hover});
  final EditorState s;
  final PageItem p;
  final double zoom;
  final int? selId;
  final Annot? draft;
  final List<TLine> textLines;
  final TLine? hover;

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
          canvas.drawRect(a.rect, Paint()..color = a.color);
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
        case AType.image:
          canvas.save();
          canvas.translate(a.a.dx, a.a.dy);
          if (turns != 0) canvas.rotate(-turns * math.pi / 2);
          Size sz;
          if (a.type == AType.text) {
            final tp = TextPainter(text: TextSpan(text: a.text, style: annotTextStyle(a, 1, s)), textDirection: TextDirection.ltr)..layout();
            tp.paint(canvas, Offset.zero);
            sz = tp.size;
          } else {
            final im = s.images[a.imageKey];
            sz = Size(a.w, a.h);
            if (im != null) {
              paintImage(canvas: canvas, rect: Offset.zero & sz, image: im.image, filterQuality: FilterQuality.medium, opacity: a.opacity.clamp(0.0, 1.0));
            }
          }
          if (a.id == selId) _selBox(canvas, Offset.zero & sz, resize: a.type == AType.image);
          canvas.restore();
      }
      if (a.id == selId && bounds != null) _selBox(canvas, bounds);
    }
  }

  void _selBox(Canvas c, Rect r, {bool resize = false}) {
    final paint = Paint()
      ..color = const Color(0xFFD6342C)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / zoom;
    final rr = r.inflate(4 / zoom);
    const dash = 5.0;
    for (final (a, b) in [(rr.topLeft, rr.topRight), (rr.topRight, rr.bottomRight), (rr.bottomRight, rr.bottomLeft), (rr.bottomLeft, rr.topLeft)]) {
      final len = (b - a).distance, dir = (b - a) / len;
      for (double t = 0; t < len; t += dash * 2 / zoom) {
        c.drawLine(a + dir * t, a + dir * math.min(len, t + dash / zoom), paint);
      }
    }
    if (resize) {
      c.drawCircle(r.bottomRight, 7 / zoom, Paint()..color = const Color(0xFFD6342C));
      c.drawCircle(r.bottomRight, 7 / zoom, Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / zoom);
    }
  }

  @override
  bool shouldRepaint(covariant OverlayPainter old) => true;
}

/// One page: rendered image, annotation overlay, form fields and input handling.
class PageWidget extends StatefulWidget {
  const PageWidget(
      {super.key, required this.s, required this.page, required this.onTextTap, required this.onEditText, required this.onEditExisting, required this.onOcrArea, required this.onImageArea});
  final EditorState s;
  final PageItem page;
  final Future<void> Function(PageItem page, Offset at) onTextTap;
  final Future<void> Function(PageItem page, Annot a) onEditText;
  final Future<void> Function(PageItem page, TLine line, Color bg, Color fg) onEditExisting;
  final Future<void> Function(PageItem page, Rect area) onOcrArea;
  final Future<void> Function(PageItem page, Rect area) onImageArea;

  @override
  State<PageWidget> createState() => _PageWidgetState();
}

class _PageWidgetState extends State<PageWidget> {
  ui.Image? _img;
  String _imgKey = '';
  Annot? _draft;
  Offset? _down;
  Annot? _drag;
  Annot? _orig;
  bool _resize = false;
  bool _moved = false;
  DateTime _lastTap = DateTime(0);
  Future<ByteData?>? _pixels;
  ui.Image? _pixelsOf;
  TLine? _hover;

  /// Background and text colour of an area of the rendered page.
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
      if (l.bounds.inflate(2).contains(pt)) return l;
    }
    return null;
  }

  EditorState get s => widget.s;
  PageItem get p => widget.page;

  void _ensureImage(double zoom) {
    if (p.src < 0) return;
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final want = (s.baseSize(p).width * zoom * dpr).clamp(64, 4000);
    final bucket = (want / 128).ceil() * 128; // re-render in steps
    final key = '${p.src}:${p.index}:$bucket';
    if (key == _imgKey) return;
    _imgKey = key;
    PageRenderer.render(s, p, bucket).then((im) {
      if (mounted && _imgKey == key) setState(() => _img = im);
    });
  }

  Offset _pt(Offset local) => local / s.zoom;

  void _onDown(PointerDownEvent e) {
    if (e.buttons > 1 && e.kind == ui.PointerDeviceKind.mouse) return;
    final pt = _pt(e.localPosition), tol = 8 / s.zoom;
    _down = pt;
    _moved = false;
    switch (s.tool) {
      case Tool.select:
        final sel = s.selected;
        final turns = s.totalRot(p);
        if (sel != null && sel.type == AType.image && s.sel!.page == p.id) {
          final q = _toLocal(pt, sel.a, turns);
          if ((q - Offset(sel.w, sel.h)).distance < 14 / s.zoom) {
            _drag = sel;
            _orig = sel.copy();
            _resize = true;
            _lock(true);
            return;
          }
        }
        final hit = hitTest(s, p, pt, tol);
        if (hit != null) {
          s.sel = (page: p.id, annot: hit.id);
          _drag = hit;
          _orig = hit.copy();
          _resize = false;
          _lock(true);
          s.touch();
        } else if (s.sel != null) {
          s.sel = null;
          s.touch();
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
    final pt = _pt(e.localPosition);
    if ((pt - _down!).distance * s.zoom > 3) _moved = true;
    if (_drag != null && _orig != null) {
      if (_resize) {
        final q = _toLocal(pt, _orig!.a, s.totalRot(p));
        final nw = math.max(8.0, q.dx);
        _drag!.w = nw;
        _drag!.h = nw * _orig!.h / _orig!.w;
      } else if (_moved) {
        _drag!
          ..a = _orig!.a
          ..b = _orig!.b
          ..pts = List.of(_orig!.pts)
          ..shift(pt - _down!);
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
    _down = null;
    _lock(false);
    if (_drag != null) {
      final changed = wasMoved || _resize;
      final a = _drag!;
      _drag = null;
      _orig = null;
      _resize = false;
      if (changed) {
        s.commit();
      } else {
        final now = DateTime.now();
        if (a.type == AType.text && now.difference(_lastTap).inMilliseconds < 400) await widget.onEditText(p, a);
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
        await widget.onEditExisting(p, l, bg, fg);
      case Tool.text:
        final hit = hitTest(s, p, pt, 6 / s.zoom);
        if (hit != null && hit.type == AType.text) {
          await widget.onEditText(p, hit);
        } else {
          await widget.onTextTap(p, pt);
        }
      case Tool.signature:
      case Tool.image:
        final key = s.pendingImage;
        final im = key == null ? null : s.images[key];
        if (im == null) return;
        final view = s.viewSize(p);
        final w = math.min(s.pendingWidth, view.width * .8), h = w * im.image.height / im.image.width;
        // centre the image on the tap in the reader's orientation
        final turns = s.totalRot(p), t = -turns * math.pi / 2;
        final half = Offset(w / 2, h / 2);
        final rotHalf = Offset(half.dx * math.cos(t) - half.dy * math.sin(t), half.dx * math.sin(t) + half.dy * math.cos(t));
        final a = Annot(id: s.nextId(), type: AType.image, a: pt - rotHalf, imageKey: key, w: w, h: h);
        p.annots.add(a);
        s.sel = (page: p.id, annot: a.id);
        s.tool = Tool.select;
        s.commit();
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
    if (editing) s.ensureLines(p);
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
            child: Stack(children: [
              if (_img != null) Positioned.fill(child: RawImage(image: _img, fit: BoxFit.fill)),
              Positioned.fill(
                child: MouseRegion(
                  onHover: editing
                      ? (e) {
                          final l = _lineAt(_pt(e.localPosition));
                          if (!identical(l, _hover)) setState(() => _hover = l);
                        }
                      : null,
                  cursor: editing && _hover != null ? SystemMouseCursors.text : MouseCursor.defer,
                  child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onDown,
                  onPointerMove: _onMove,
                  onPointerUp: _onUp,
                  onPointerCancel: (_) {
                    _down = null;
                    _draft = null;
                    _drag = null;
                    _lock(false);
                  },
                  child: CustomPaint(painter: OverlayPainter(s, p, zoom, sel, _draft, textLines: editing ? s.linesOf(p) : const [], hover: _hover)),
                ),
                ),
              ),
              ..._formFields(zoom),
            ]),
          ),
        ),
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
