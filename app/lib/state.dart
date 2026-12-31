import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;


import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'docs.dart';
import 'book.dart';
import 'book_pdf.dart';
import 'cloud_accounts.dart';
import 'doc_worker.dart';
import 'edit_text.dart';
import 'files.dart';
import 'fonts.dart';
import 'image_edit.dart';
import 'ocr.dart';
import 'pdfium_text.dart';

/// Annotation kinds the editor can add.
enum AType { text, highlight, pen, rect, line, whiteout, image }

enum Tool { select, edittext, text, highlight, pen, rect, line, whiteout, signature, image, imgarea, ocr }

/// One annotation. All geometry is in UNROTATED page points (top-left origin),
/// i.e. the page as stored in the file, before any /Rotate. Text and images are
/// anchored at [a] (their top-left corner as the reader sees it) and drawn
/// upright for the page's current total rotation.
class Annot {
  Annot({required this.id, required this.type, this.a = Offset.zero, this.b = Offset.zero, List<Offset>? pts,
      this.color = const Color(0xFFD6342C), this.width = 2, this.text = '', this.size = 14, this.bold = false,
      this.italic = false, this.font = 'sans', this.imageKey, this.w = 0, this.h = 0,
      this.fam = 'sans', this.docFont, this.lsDoc = 0, this.wsDoc = 0, this.lsStd = 0, this.fallback = false, this.link,
      this.origKey, this.ip, this.opacity = 1, this.angle = 0, this.bg, this.orig})
      : pts = pts ?? <Offset>[];
  final int id;
  final AType type;
  Offset a, b;
  List<Offset> pts;
  Color color;
  double width;
  String text;
  double size;
  bool bold, italic;
  String font;
  String? imageKey;
  double w, h;
  // Edited text: [font] is 'doc' when the PDF's embedded font [docFont] is used;
  // [fam] is the matching standard family used as fallback. Spacing values are
  // in points and make the text as wide as the original line.
  String fam;
  String? docFont;
  double lsDoc, wsDoc, lsStd;
  bool fallback;
  int? link; // id of the whiteout that belongs to this edited text
  // Images: [origKey] is the unedited picture, [ip] the adjustments applied to get [imageKey].
  String? origKey;
  ImgParams? ip;
  double opacity;
  double angle; // free rotation of images, radians, around the centre
  /// Text: background behind the text box (null = none, transparent).
  Color? bg;
  /// Edited text: how the line was set in the PDF.
  LineOrigin? orig;

  Annot copy() => Annot(id: id, type: type, a: a, b: b, pts: List.of(pts), color: color, width: width, text: text,
      size: size, bold: bold, italic: italic, font: font, imageKey: imageKey, w: w, h: h,
      fam: fam, docFont: docFont, lsDoc: lsDoc, wsDoc: wsDoc, lsStd: lsStd, fallback: fallback, link: link,
      origKey: origKey, ip: ip?.copy(), opacity: opacity, angle: angle, bg: bg, orig: orig);

  Rect get rect => Rect.fromPoints(a, b);

  void shift(Offset d) {
    a += d;
    b += d;
    pts = pts.map((p) => p + d).toList();
  }
}

/// A page in the document being edited: which source page it shows, an extra
/// rotation the user applied (quarter turns, clockwise) and its annotations.
class PageItem {
  PageItem({required this.id, required this.src, required this.index, this.rot = 0, List<Annot>? annots, this.blank})
      : annots = annots ?? <Annot>[];
  final int id;
  final int src; // -1 for a blank page
  final int index;
  int rot;
  List<Annot> annots;
  final Size? blank; // size in points for blank pages

  PageItem copy({int? newId, int Function()? nextAnnotId}) {
    final p = _copy(newId, nextAnnotId);
    // an edited line and its cover stay together
    for (final (i, a) in annots.indexed) {
      final at = a.link == null ? -1 : annots.indexWhere((x) => x.id == a.link);
      p.annots[i].link = at < 0 ? a.link : p.annots[at].id;
    }
    return p;
  }

  PageItem _copy(int? newId, int Function()? nextAnnotId) => PageItem(
      id: newId ?? id,
      src: src,
      index: index,
      rot: rot,
      blank: blank,
      annots: annots.map((a) => nextAnnotId == null ? a.copy() : (Annot(id: nextAnnotId(), type: a.type)..copyFrom(a))).toList());
}

extension on Annot {
  void copyFrom(Annot o) {
    a = o.a;
    b = o.b;
    pts = List.of(o.pts);
    color = o.color;
    width = o.width;
    text = o.text;
    size = o.size;
    bold = o.bold;
    italic = o.italic;
    font = o.font;
    imageKey = o.imageKey;
    w = o.w;
    h = o.h;
    fam = o.fam;
    docFont = o.docFont;
    lsDoc = o.lsDoc;
    wsDoc = o.wsDoc;
    lsStd = o.lsStd;
    fallback = o.fallback;
    bg = o.bg;
    orig = o.orig;
    origKey = o.origKey;
    ip = o.ip?.copy();
    opacity = o.opacity;
    angle = o.angle;
  }
}

/// A line of existing text on a page (from the PDF's text, or from OCR).
class TLine {
  TLine({required this.text, required this.bounds, required this.size, required this.font, this.bold = false, this.italic = false, this.ocr = false, this.boxes, this.row = -1});
  final String text;
  /// Box of each character of [text] (page points), when known.
  final List<Rect>? boxes;
  /// Which extracted line this run came from (runs of one line share a row).
  final int row;

  /// Character boxes, spread evenly over the line when the exact ones aren't known.
  List<Rect> get charBoxes {
    final b = boxes;
    if (b != null && b.length == text.length) return b;
    final n = text.length, w = n == 0 ? 0.0 : bounds.width / n;
    return [for (var i = 0; i < n; i++) Rect.fromLTWH(bounds.left + i * w, bounds.top, w, bounds.height)];
  }

  final Rect bounds; // unrotated page points
  final double size;
  final String font;
  final bool bold, italic, ocr;
}

bool _isBold(String f, List<sf.PdfFontStyle> st) => st.contains(sf.PdfFontStyle.bold) || RegExp(r'bold|black|heavy|semibold', caseSensitive: false).hasMatch(f);
bool _isItalic(String f, List<sf.PdfFontStyle> st) => st.contains(sf.PdfFontStyle.italic) || RegExp(r'italic|oblique', caseSensitive: false).hasMatch(f);

/// A word's text with the spaces put back that the PDF only expresses as gaps
/// between glyphs (no space character), as many PDF producers do.
String wordText(sf.TextWord w, double size) {
  final raw = w.text.trim();
  final gs = w.glyphs;
  if (gs.length < 2) return raw;
  final b = StringBuffer();
  sf.TextGlyph? prev;
  for (final g in gs) {
    if (prev != null && g.text.trim().isNotEmpty && prev.text.trim().isNotEmpty && g.bounds.left - prev.bounds.right > size * .2) b.write(' ');
    b.write(g.text);
    prev = g;
  }
  final t = b.toString().trim().replaceAll(RegExp(r'\s{2,}'), ' ');
  String bare(String x) => x.replaceAll(RegExp(r'\s'), '');
  return bare(t) == bare(raw) ? t : raw;
}

/// A box for each character of [t] (the text [wordText] gave for [w]).
List<Rect> _charBoxes(sf.TextWord w, String t) {
  final chars = <Rect>[];
  for (final g in w.glyphs) {
    final gt = g.text.replaceAll(RegExp(r'\s'), '');
    final n = gt.length;
    for (var k = 0; k < n; k++) {
      chars.add(Rect.fromLTWH(g.bounds.left + g.bounds.width * k / n, w.bounds.top, g.bounds.width / n, w.bounds.height));
    }
  }
  final nonSpace = t.replaceAll(RegExp(r'\s'), '').length;
  if (chars.length != nonSpace) {
    final n = t.length, cw = n == 0 ? 0.0 : w.bounds.width / n;
    return [for (var i = 0; i < n; i++) Rect.fromLTWH(w.bounds.left + i * cw, w.bounds.top, cw, w.bounds.height)];
  }
  final out = <Rect>[];
  var j = 0;
  for (var i = 0; i < t.length; i++) {
    if (t[i].trim().isEmpty) {
      final l = j > 0 ? chars[j - 1].right : w.bounds.left, r = j < chars.length ? chars[j].left : l;
      out.add(Rect.fromLTRB(l, w.bounds.top, math.max(l, r), w.bounds.bottom));
    } else {
      out.add(chars[j++]);
    }
  }
  return out;
}

/// Pieces of one line that the file draws at different times (a line that was
/// edited and saved: the untouched words first, the changed ones later).
List<TLine> joinPieces(List<TLine> ls) {
  final out = [...ls];
  for (var i = 0; i < out.length; i++) {
    for (var again = true; again;) {
      again = false;
      for (var j = 0; j < out.length; j++) {
        if (j == i) continue;
        final p = out[i], l = out[j];
        final gap = l.bounds.left - p.bounds.right;
        if (p.font != l.font || p.bold != l.bold || p.italic != l.italic || p.ocr != l.ocr) continue;
        if ((p.size - l.size).abs() > .05 || (p.bounds.bottom - l.bounds.bottom).abs() > .1 || (p.bounds.top - l.bounds.top).abs() > .1) continue;
        if (gap < -p.size * .1 || gap > p.size) continue;
        final space = gap > p.size * .2;
        out[i] = TLine(
            text: '${p.text}${space ? ' ' : ''}${l.text}',
            bounds: p.bounds.expandToInclude(l.bounds),
            size: p.size,
            font: p.font,
            bold: p.bold,
            italic: p.italic,
            ocr: p.ocr,
            boxes: [...p.charBoxes, if (space) Rect.fromLTRB(p.bounds.right, p.bounds.top, l.bounds.left, p.bounds.bottom), ...l.charBoxes],
            row: p.row);
        out.removeAt(j);
        if (j < i) i--;
        again = true;
        break;
      }
    }
  }
  return out;
}

/// The extractor sometimes breaks one line into pieces (e.g. a single letter
/// placed separately); join neighbours that clearly belong together.
List<TLine> _mergeRuns(List<TLine> ls) {
  final out = <TLine>[];
  for (final l in ls) {
    if (out.isNotEmpty) {
      final p = out.last;
      final ov = math.min(p.bounds.bottom, l.bounds.bottom) - math.max(p.bounds.top, l.bounds.top);
      final gap = l.bounds.left - p.bounds.right;
      if (p.font == l.font &&
          (p.size - l.size).abs() < .3 &&
          p.bold == l.bold &&
          p.italic == l.italic &&
          ov > math.min(p.bounds.height, l.bounds.height) * .6 &&
          gap > -p.size * .3 &&
          gap < p.size * .6) {
        final space = gap > p.size * .2;
        out[out.length - 1] = TLine(
            text: '${p.text}${space ? ' ' : ''}${l.text}',
            bounds: p.bounds.expandToInclude(l.bounds),
            size: p.size,
            font: p.font,
            bold: p.bold,
            italic: p.italic,
            ocr: p.ocr,
            boxes: [...p.charBoxes, if (space) Rect.fromLTRB(p.bounds.right, p.bounds.top, l.bounds.left, p.bounds.bottom), ...l.charBoxes],
            row: p.row);
        continue;
      }
    }
    out.add(l);
  }
  return out;
}

/// Editable lines: each extracted line split into runs of words that share a font, size and style.
List<TLine> buildLines(List<sf.TextLine> ex) {
  final out = <TLine>[];
  for (var row = 0; row < ex.length; row++) {
    final l = ex[row];
    // The extractor also splits words at kerning adjustments and reports real
    // spaces as separate words, so a space goes in only where the PDF had one
    // or where the gap between two words is space-sized.
    final all = l.wordCollection;
    final spaceBefore = <sf.TextWord>{};
    final words = <sf.TextWord>[];
    var pendingSpace = false;
    for (final w in all) {
      if (w.text.trim().isEmpty) {
        pendingSpace = true;
        continue;
      }
      if (pendingSpace && words.isNotEmpty) spaceBefore.add(w);
      pendingSpace = false;
      words.add(w);
    }
    if (words.isEmpty) continue;
    double sizeOf(sf.TextWord w) => plausibleSize(w.fontSize, w.bounds.height);
    var run = <sf.TextWord>[words.first];
    void flush() {
      final f = run.first;
      final b = run.map((w) => w.bounds).reduce((a, c) => a.expandToInclude(c));
      final size = plausibleSize(f.fontSize, b.height);
      final t0 = wordText(run.first, size);
      final sb = StringBuffer(t0);
      final boxes = _charBoxes(run.first, t0);
      for (var i = 1; i < run.length; i++) {
        if (spaceBefore.contains(run[i]) || run[i].bounds.left - run[i - 1].bounds.right > size * .2) {
          sb.write(' ');
          final l = run[i - 1].bounds.right;
          boxes.add(Rect.fromLTRB(l, b.top, math.max(l, run[i].bounds.left), b.bottom));
        }
        final ti = wordText(run[i], size);
        sb.write(ti);
        boxes.addAll(_charBoxes(run[i], ti));
      }
      final text = sb.toString();
      out.add(TLine(
          text: text, bounds: b, size: size, font: f.fontName, bold: _isBold(f.fontName, f.fontStyle), italic: _isItalic(f.fontName, f.fontStyle), boxes: boxes, row: row));
    }

    for (final w in words.skip(1)) {
      final f = run.last;
      final same = w.fontName == f.fontName && (w.fontSize - f.fontSize).abs() < .3 && _isBold(w.fontName, w.fontStyle) == _isBold(f.fontName, f.fontStyle) &&
          _isItalic(w.fontName, w.fontStyle) == _isItalic(f.fontName, f.fontStyle) && (w.bounds.left - f.bounds.right) < sizeOf(f) * 1.5;
      if (same) {
        run.add(w);
      } else {
        flush();
        run = [w];
      }
    }
    flush();
  }
  return joinPieces(_mergeRuns(out));
}

/// Text that sits in different boxes (table cells, framed boxes) is kept apart:
/// a run is cut wherever a drawn vertical border passes between two characters.
List<TLine> splitAtBorders(List<TLine> lines, List<List<double>> edges) {
  if (edges.isEmpty) return lines;
  final out = <TLine>[];
  for (final l in lines) {
    final bx = l.charBoxes, cy = l.bounds.center.dy;
    final cuts = <int>[];
    for (var i = 0; i + 1 < bx.length; i++) {
      final x0 = bx[i].center.dx, x1 = bx[i + 1].center.dx;
      if (edges.any((e) => e[0] > x0 && e[0] < x1 && e[1] <= cy && e[3] >= cy)) cuts.add(i + 1);
    }
    if (cuts.isEmpty) {
      out.add(l);
      continue;
    }
    var from = 0;
    for (final to in [...cuts, bx.length]) {
      var a = from, b = to;
      while (a < b && l.text[a].trim().isEmpty) {
        a++;
      }
      while (b > a && l.text[b - 1].trim().isEmpty) {
        b--;
      }
      if (b > a) {
        final pb = bx.sublist(a, b);
        out.add(TLine(
            text: l.text.substring(a, b),
            bounds: Rect.fromLTRB(pb.first.left, l.bounds.top, pb.last.right, l.bounds.bottom),
            size: l.size,
            font: l.font,
            bold: l.bold,
            italic: l.italic,
            ocr: l.ocr,
            boxes: pb,
            row: l.row));
      }
      from = to;
    }
  }
  return out;
}

/// The reported font size can be wrong when a PDF scales text with its text matrix
/// (e.g. browser "print to PDF": size 1 font scaled up). The line's height on the page
/// is reliable, so use it whenever the reported size disagrees with it.
double plausibleSize(double reported, double lineHeight) {
  if (lineHeight <= 0) return reported;
  // The extractor's line height is the size the text really has on the page
  // (after any scaling the PDF applies); the reported size can be the unscaled
  // one, e.g. browser PDFs report 26 for text drawn at 19.5 pt.
  if (reported > lineHeight * .9 && reported < lineHeight * 1.1) return reported;
  return lineHeight;
}

/// A position in a page's text: run (index into the page's lines) and character offset.
typedef TPos = ({int line, int ch});

int comparePos(TPos a, TPos b) => a.line != b.line ? a.line.compareTo(b.line) : a.ch.compareTo(b.ch);

class TextSel {
  TextSel(this.page, this.anchor, this.focus);
  final int page; // PageItem id
  TPos anchor, focus;
  TPos get start => comparePos(anchor, focus) <= 0 ? anchor : focus;
  TPos get end => comparePos(anchor, focus) <= 0 ? focus : anchor;
  bool get isEmpty => comparePos(anchor, focus) == 0;

  /// (line index, from, to) pieces of the selection.
  List<(int, int, int)> pieces(List<TLine> lines) {
    final s = start, e = end, out = <(int, int, int)>[];
    for (var i = s.line; i <= e.line && i < lines.length; i++) {
      final n = lines[i].text.length;
      final a = i == s.line ? s.ch.clamp(0, n) : 0, b = i == e.line ? e.ch.clamp(0, n) : n;
      if (b > a) out.add((i, a, b));
    }
    return out;
  }

  String text(List<TLine> lines) {
    final b = StringBuffer();
    int? prevRow;
    for (final (i, a, z) in pieces(lines)) {
      final l = lines[i];
      if (prevRow != null) b.write(l.row >= 0 && l.row == prevRow ? ' ' : '\n');
      b.write(l.text.substring(a, z));
      prevRow = l.row;
    }
    return b.toString();
  }

  /// Highlight boxes, one per piece.
  List<Rect> rects(List<TLine> lines) => [
        for (final (i, a, z) in pieces(lines))
          () {
            final bx = lines[i].charBoxes;
            return Rect.fromLTRB(bx[a].left, lines[i].bounds.top, bx[z - 1].right, lines[i].bounds.bottom);
          }()
      ];
}

enum FieldKind { text, check, combo, radio }

/// A fillable form field of a source document (read with Syncfusion).
class FieldInfo {
  FieldInfo({required this.name, required this.kind, required this.page, required this.rects, required this.value,
      this.options = const [], this.multiline = false, this.readOnly = false});
  final String name;
  final FieldKind kind;
  final int page;
  final List<Rect> rects; // one per widget (radio: one per option)
  final dynamic value; // String / bool / int (selected index)
  final List<String> options;
  final bool multiline, readOnly;
}

class SourceDoc {
  SourceDoc(
      {required this.name, required this.bytes, required this.doc, this.path, this.uri, this.fields = const [], Uint8List? original, this.protection = Protection.none, this.book})
      : original = original ?? bytes,
        cloudRev = CloudAccounts.instance.revOf(uri);
  final String name;
  /// The file as it was on disk (still encrypted if it was protected); [bytes] is the unlocked copy.
  final Uint8List original;
  final Protection protection;
  final String? path; // desktop file path
  /// An e-book, laid out as pages: [original] is the book, and saving makes a new PDF.
  final BookKind? book;
  final String? uri; // Android content URI, or a document in a connected cloud account

  /// The cloud document's content when it was opened or last saved from here.
  String cloudRev;
  final Uint8List bytes;
  final px.PdfDocument doc;
  List<FieldInfo> fields;

  /// Large files are read in the background (null for small ones, which are read directly).
  DocWorker? worker;

  /// Completes when every page is measured and the form fields are known.
  Future<void> ready = Future.value();
  bool isReady = true;
}

class ImgData {
  ImgData(this.bytes, this.image);
  final Uint8List bytes; // PNG or JPEG
  final ui.Image image;
}

class Snapshot {
  Snapshot(this.pages, this.forms, this.dirty);
  final List<PageItem> pages;
  final Map<String, dynamic> forms;
  final Set<String> dirty;
}

class EditorState extends ChangeNotifier {
  final List<SourceDoc> sources = [];
  List<PageItem> pages = [];
  Map<String, dynamic> forms = {}; // "src|field" -> value
  Set<String> dirty = {};
  final Map<String, ImgData> images = {};
  final Map<String, List<TLine>> lines = {}; // "src:index" -> text lines
  final Map<String, OcrPage> ocr = {}; // "src:index" -> OCR result
  final Map<int, Map<String, DocFont>> docFonts = {}; // per source
  final Map<int, sf.PdfDocument> _sfDocs = {};
  final Map<String, Future<void>> _loadingLines = {};

  /// PDFs from this size on are read by a [DocWorker].
  static int workerFrom = 1 << 20;

  /// Wait until every open file is completely loaded (before saving).
  Future<void> ready() => Future.wait([for (final d in sources) d.ready]);
  bool get isReady => sources.every((d) => d.isReady);
  AiSettings ai = AiSettings();

  // In-place editing
  int? editingText; // text annotation being typed into on the page
  bool selAll = false; // select all text when inline editing starts
  String imgMode = ''; // '', 'crop', 'paint', 'erase' for the selected image
  Rect crop = const Rect.fromLTRB(0, 0, 1, 1); // normalised crop of the selected image
  Color brushColor = const Color(0xFFD6342C);
  double brushSize = 8; // points
  String? panel; // 'adjust' | 'effects' side panel for the selected image
  final Adjust adjust = Adjust();
  String? effect;
  double effectAmount = .5;
  ui.Image? preview; // effect preview of the selected image
  int? previewFor;

  void clearImageModes() {
    imgMode = '';
    crop = const Rect.fromLTRB(0, 0, 1, 1);
    panel = null;
    adjust.reset();
    effect = null;
    preview = null;
    previewFor = null;
  }
  final Set<int> pageSel = {};
  Tool tool = Tool.select;
  ({int page, int annot})? sel;
  double zoom = 1;
  bool changed = false;
  bool scrollLocked = false;
  bool pinching = false; // two-finger zoom in progress
  String title = 'PDF Editor';
  int currentPage = 0;

  // tool defaults
  Color color = const Color(0xFFD6342C);
  Color hlColor = const Color(0xFFFFD400);
  double strokeWidth = 2;
  double fontSize = 14;
  String font = 'sans';
  bool bold = false, italic = false;
  String? pendingImage; // key into images, placed on next tap (signature / image tool)
  double pendingWidth = 160;

  static int _id = 1; // shared by all tabs so ids never clash in shared caches
  int nextId() => _id++;

  /// Asked for a password when an opened PDF needs one ([retry]: the last one was wrong).
  Future<String?> Function(String name, bool retry)? askPassword;

  /// A file waiting to be opened when this tab's view starts.
  ({String? path, Uint8List? bytes, String? name, String? uri})? pending;
  double scrollOffset = 0;

  final List<Snapshot> _hist = [];
  int _hi = -1;

  bool get hasDoc => pages.isNotEmpty;

  static String key(PageItem p) => '${p.src}:${p.index}';

  /// Text lines of a page: the PDF's own text, or the OCR result if it has none.
  final Map<int, Map<int, List<List<double>>>> _edges = {};
  final Map<int, Map<int, List<Rect>>> _imageRects = {};
  final Set<int> _loadingImageRects = {};

  /// Pictures drawn on a page of the original PDF (empty until scanned).
  List<Rect> imageRectsOf(PageItem p) {
    if (p.src < 0) return const [];
    final w = sources[p.src].worker;
    var m = _imageRects[p.src];
    if (w != null) {
      // large file: only the pages that are looked at
      m ??= _imageRects[p.src] = {};
      if (!m.containsKey(p.index)) {
        final into = m;
        into[p.index] = const [];
        w.ask('images', p.index).then((r) {
          if (r is! List<List<double>> || r.isEmpty) return;
          into[p.index] = [for (final v in r) Rect.fromLTRB(v[0], v[1], v[2], v[3])];
          if (identical(_imageRects[p.src], into)) notifyListeners();
        });
      }
    }
    if (m == null) {
      if (_loadingImageRects.add(p.src)) {
        final src = p.src;
        compute(PdfImageFinder.findAll, sources[src].bytes).then((r) {
          _imageRects[src] = {for (final e in r.entries) e.key: [for (final v in e.value) Rect.fromLTRB(v[0], v[1], v[2], v[3])]};
          notifyListeners();
        }, onError: (_) => _imageRects[src] = {});
      }
      return const [];
    }
    final base = baseSize(p), page = base.width * base.height;
    return [
      for (final r in m[p.index] ?? const <Rect>[])
        if (r.width >= 6 && r.height >= 6 && r.width * r.height < page * .85) r
    ];
  }

  /// True where something added on top (white-out of edited/moved content) hides the original.
  bool coveredByWhiteout(PageItem p, Rect r) {
    for (final a in p.annots) {
      if (a.type == AType.whiteout && a.rect.inflate(1).contains(r.center)) return true;
    }
    return false;
  }

  List<TLine> linesOf(PageItem p) {
    if (p.src < 0) return const [];
    final own = lines[key(p)];
    if (own != null && own.isNotEmpty) return own;
    final o = ocr[key(p)];
    if (o == null) return own ?? const [];
    return [
      for (final l in o.lines)
        if (l.text.trim().isNotEmpty) TLine(text: l.text, bounds: l.box, size: (l.box.height * .78).clamp(4, 200), font: '', ocr: true)
    ];
  }

  /// Load (once) the text lines of a page with Syncfusion's text extractor.
  Future<void> ensureLines(PageItem p) {
    final k = key(p);
    if (p.src < 0) return Future.value();
    final busy = _loadingLines[k];
    if (busy != null) return busy;
    if (lines.containsKey(k)) return Future.value();
    return _loadingLines[k] = _loadLines(p.src, p.index, k);
  }

  Future<void> _loadLines(int src, int index, String k) async {
    final from = sources[src];
    List<TLine> found = const [];
    if (from.worker != null) {
      final r = await from.worker!.ask('lines', index);
      if (r is List<TLine>) found = r;
    } else {
      await Future(() {
        if (src >= sources.length || !identical(sources[src], from)) return;
        try {
          final d = _sfDocs[src] ??= sf.PdfDocument(inputBytes: from.bytes);
          final ex = sf.PdfTextExtractor(d).extractTextLines(startPageIndex: index, endPageIndex: index);
          final edges = _edges[src] ??= PdfImageFinder.findEdges(from.bytes);
          found = splitAtBorders(buildLines(ex), edges[index] ?? const []);
        } catch (e) {
          debugPrint('text extraction failed: $e');
        }
      });
    }
    bool closed() => src >= sources.length || !identical(sources[src], from);
    if (closed()) return;
    // shown at once, unless it is plainly wrong; then checked against what PDFium reads
    if (!looksGarbled(found)) {
      lines[k] = found;
      notifyListeners();
    }
    final right = await verifiedLines(from.doc, index, found, () async {
      final r = from.worker == null ? (_edges[src] ??= PdfImageFinder.findEdges(from.bytes))[index] : await from.worker!.ask('edges', index);
      return r is List<List<double>> ? r : const [];
    });
    if (closed()) return;
    _loadingLines.remove(k);
    if (!identical(lines[k], right)) {
      lines[k] = right;
      notifyListeners();
    }
  }

  Future<Map<String, DocFont>> _readFonts(SourceDoc d) async {
    if (d.worker == null) return PdfFontExtractor.extract(d.bytes);
    final r = await d.worker!.ask('fonts');
    return r is List<(String, String, Uint8List, Set<int>)> ? PdfFontExtractor.load(r) : {};
  }

  /// The embedded font of a source that matches [fontName] (and its style), if it can be reused.
  Future<DocFont?> docFontFor(int src, String fontName, {bool bold = false, bool italic = false}) async {
    final fonts = docFonts[src] ??= await _readFonts(sources[src]);
    final n = normFontName(fontName);
    if (n.isEmpty) return null;
    bool styled(String k, String re) => RegExp(re).hasMatch(k);
    const boldRe = r'bold|black|heavy|semibold|demi', italRe = r'italic|oblique';
    // Exact name, unless the text is bold/italic and a styled variant exists
    // (some extractors report the family name for every style).
    if (fonts[n] != null && styled(n, boldRe) == bold && styled(n, italRe) == italic) return fonts[n];
    String? best;
    var bestScore = -1 << 30;
    for (final k in fonts.keys) {
      if (!(k.startsWith(n) || n.startsWith(k))) continue;
      final kb = styled(k, boldRe), ki = styled(k, italRe);
      final score = (kb == bold ? 10 : 0) + (ki == italic ? 10 : 0) - (k.length - n.length).abs();
      if (score > bestScore) {
        bestScore = score;
        best = k;
      }
    }
    return best == null ? null : fonts[best];
  }

  /// Match new text to the document's font automatically.
  bool matchFont = true;

  /// The font to use for text written in a PDF font: the same font installed on
  /// this device when there is one (it has every character), otherwise the font
  /// embedded in the PDF (which may lack characters that weren't used).
  /// With [text]: the PDF's own copy comes first when it has all of its characters.
  Future<DocFont?> bestFontFor(int src, String fontName, {bool bold = false, bool italic = false, String? text}) async {
    DocFont? emb;
    try {
      emb = await docFontFor(src, fontName, bold: bold, italic: italic);
    } catch (_) {}
    if (emb != null && text != null && emb.isBold == bold && emb.usable && emb.family != null && emb.covers(text) && emb.pdfFont(10) != null) return emb;
    final base = fontName.replaceFirst(RegExp(r'^[A-Z]{6}\+'), '');
    final hasB = RegExp(r'bold|black|heavy|semibold|demi', caseSensitive: false).hasMatch(base);
    final hasI = RegExp(r'italic|oblique', caseSensitive: false).hasMatch(base);
    final stem = base.split(RegExp(r'[-,]')).first;
    final style = '${bold ? 'Bold' : ''}${italic ? 'Italic' : ''}';
    final names = <String>[
      if ((bold && !hasB) || (italic && !hasI)) ...[
        '$stem-$style',
        if (italic) '$stem-${bold ? 'Bold' : ''}Oblique',
        if (italic && !bold) '$stem-It',
      ],
      if (emb != null && !((bold && !hasB) || (italic && !hasI))) emb.name,
      base,
    ];
    for (final n in names) {
      try {
        final f = await SystemFonts.find(n).timeout(const Duration(seconds: 8), onTimeout: () => null);
        if (f != null && f.family != null && f.pdfFont(10) != null) {
          (docFonts[src] ??= {})['sys:${normFontName(f.name)}'] = f;
          return f;
        }
      } catch (_) {}
    }
    if (emb != null && emb.usable && emb.family != null && emb.pdfFont(10) != null) return emb;
    return null;
  }

  /// An installed font matching the PDF's font name, registered with the source's
  /// fonts so edited text can use it when the embedded font can't be reused.
  Future<DocFont?> systemFontFor(int src, String fontName) async {
    final f = await SystemFonts.find(fontName);
    if (f == null) return null;
    (docFonts[src] ??= {})['sys:${normFontName(f.name)}'] = f;
    return f;
  }

  DocFont? docFontByKey(String? k) {
    if (k == null) return null;
    final i = k.indexOf('|');
    if (i < 0) return null;
    return docFonts[int.tryParse(k.substring(0, i)) ?? -1]?[k.substring(i + 1)];
  }
  bool get canUndo => _hi > 0;
  bool get canRedo => _hi < _hist.length - 1;

  Snapshot _snap() => Snapshot(pages.map((p) => p.copy()).toList(), Map.of(forms), Set.of(dirty));

  void resetHistory() {
    _hist
      ..clear()
      ..add(_snap());
    _hi = 0;
  }

  /// Record the current state as one undo step.
  void commit() {
    if (_hi < _hist.length - 1) _hist.removeRange(_hi + 1, _hist.length);
    _hist.add(_snap());
    if (_hist.length > 100) _hist.removeAt(0);
    _hi = _hist.length - 1;
    changed = true;
    notifyListeners();
  }

  void _restore(Snapshot s) {
    pages = s.pages.map((p) => p.copy()).toList();
    forms = Map.of(s.forms);
    dirty = Set.of(s.dirty);
    sel = null;
    notifyListeners();
  }

  void undo() {
    if (!canUndo) return;
    _hi--;
    _restore(_hist[_hi]);
  }

  void redo() {
    if (!canRedo) return;
    _hi++;
    _restore(_hist[_hi]);
  }

  void touch() => notifyListeners();

  // ---------- geometry ----------
  /// Intrinsic rotation (quarter turns) stored in the source page.
  int intrinsicRot(PageItem p) => p.src < 0 ? 0 : sources[p.src].doc.pages[p.index].rotation.index % 4;

  /// Total quarter turns the reader sees.
  int totalRot(PageItem p) => (intrinsicRot(p) + p.rot) % 4;

  /// Unrotated page size in points.
  Size baseSize(PageItem p) {
    if (p.src < 0) return p.blank!;
    final pg = sources[p.src].doc.pages[p.index];
    return intrinsicRot(p).isOdd ? Size(pg.height, pg.width) : Size(pg.width, pg.height);
  }

  /// Size as displayed (after total rotation) in points.
  Size viewSize(PageItem p) {
    final s = baseSize(p);
    return totalRot(p).isOdd ? Size(s.height, s.width) : s;
  }

  PageItem? pageById(int id) {
    for (final p in pages) {
      if (p.id == id) return p;
    }
    return null;
  }

  Annot? get selected {
    final s = sel;
    if (s == null) return null;
    final p = pageById(s.page);
    if (p == null) return null;
    for (final a in p.annots) {
      if (a.id == s.annot) return a;
    }
    return null;
  }

  void setTool(Tool t) {
    tool = t;
    if (t != Tool.select) {
      sel = null;
      multi.clear();
      clearImageModes();
    }
    notifyListeners();
  }

  /// Normal mode: read, select and copy text, annotate. Editor mode: also change the
  /// PDF's own text and pictures (pick them up, edit text, edit pictures).
  bool editorMode = false;

  /// Background for new text boxes (null = none / transparent, the default).
  Color? textBg;

  Future<void> loadMode() async {
    try {
      editorMode = (await SharedPreferences.getInstance()).getBool('editorMode') ?? false;
      notifyListeners();
    } catch (_) {}
  }

  void setEditorMode(bool on) {
    editorMode = on;
    textSel = null;
    if (!on && (tool == Tool.edittext || tool == Tool.imgarea)) tool = Tool.select;
    if (!on) editingText = null;
    SharedPreferences.getInstance().then((p) => p.setBool('editorMode', on)).catchError((_) => false);
    notifyListeners();
  }

  /// Text of the PDF selected in Normal mode.
  TextSel? textSel;

  /// Extra items selected together with [sel] (same page), for aligning and moving as a group.
  final Set<int> multi = {};
  bool multiMode = false; // touch: taps add to the selection

  /// Ids of everything selected on the selected page.
  Set<int> get selIds {
    final s = sel;
    if (s == null) return const {};
    return multi.contains(s.annot) ? Set.of(multi) : {s.annot};
  }

  List<Annot> get selectedAll {
    final s = sel;
    final p = s == null ? null : pageById(s.page);
    if (p == null) return const [];
    final ids = selIds;
    return [for (final a in p.annots) if (ids.contains(a.id)) a];
  }

  /// Add or remove an item from the multiple selection.
  void toggleInSelection(PageItem p, Annot a) {
    final cur = sel;
    if (cur == null || cur.page != p.id) {
      multi
        ..clear()
        ..add(a.id);
      sel = (page: p.id, annot: a.id);
      return;
    }
    if (!multi.contains(cur.annot)) {
      multi
        ..clear()
        ..add(cur.annot);
    }
    if (multi.contains(a.id) && multi.length > 1) {
      multi.remove(a.id);
      if (cur.annot == a.id) sel = (page: p.id, annot: multi.first);
    } else {
      multi.add(a.id);
      sel = (page: p.id, annot: a.id);
    }
  }

  void selectOnly(PageItem p, Annot a) {
    multi.clear();
    sel = (page: p.id, annot: a.id);
  }

  void deleteSelected() {
    final s = sel;
    if (s == null) return;
    final p = pageById(s.page);
    final items = selectedAll;
    // the cover over a picked-up item's original stays: deleting removes it from the file
    final ids = {for (final a in items) a.id};
    p?.annots.removeWhere((x) => ids.contains(x.id));
    sel = null;
    multi.clear();
    commit();
  }

  // ---------- documents ----------
  Future<void> clear() async {
    final closing = [...sources];
    for (final s in closing) {
      s.worker?.close();
    }
    for (final d in _sfDocs.values) {
      d.dispose();
    }
    _sfDocs.clear();
    _edges.clear();
    _imageRects.clear();
    _loadingImageRects.clear();
    _loadingLines.clear();
    lines.clear();
    ocr.clear();
    docFonts.clear();
    sources.clear();
    pages = [];
    forms = {};
    dirty = {};
    pageSel.clear();
    sel = null;
    changed = false;
    // released in the background: the screen needn't wait for it
    for (final s in closing) {
      s.doc.dispose().catchError((Object e) => debugPrint('close: $e'));
    }
  }

  /// PDFium gets the whole file in memory: reading a large file bit by bit
  /// through callbacks is far slower. Only the first page is loaded before it
  /// is shown; the others follow in the background.
  static Future<px.PdfDocument> _open(Uint8List bytes, String name, [px.PdfPasswordProvider? password]) => px.PdfDocument.openData(bytes,
      sourceName: name,
      passwordProvider: password,
      useProgressiveLoading: true,
      maxSizeToCacheOnMemory: !kIsWeb && Platform.isAndroid ? 200 << 20 : 2000 << 20);

  /// Load a PDF as an additional source and return its index.
  /// Characters of the last opened book that no font here has.
  String missingChars = '';

  /// Text size for e-books, in points (kept between sessions).
  static double bookSize = 11.5;
  static bool _bookSizeRead = false;

  Future<int> addSource(Uint8List bytes, String name, {String? path, String? uri}) async {
    missingChars = '';
    final book = kIsWeb ? null : bookKind(bytes, name);
    if (book == null) return _addPdf(bytes, name, path: path, uri: uri);
    if (!_bookSizeRead) {
      _bookSizeRead = true;
      try {
        bookSize = (await SharedPreferences.getInstance()).getDouble('bookSize') ?? bookSize;
      } catch (_) {}
    }
    final before = fileProgress.value;
    fileProgress.value = 'Laying out the book…';
    try {
      final r = await bookToPdf(bytes, book, name, bookSize);
      missingChars = r.missing;
      return await _addPdf(r.bytes, name, path: path, uri: uri, book: book, original: bytes);
    } finally {
      fileProgress.value = before;
    }
  }

  /// The open e-book, if the document is one.
  SourceDoc? get book => sources.isNotEmpty && sources.first.book != null ? sources.first : null;

  /// Lay the open book out again with another text size, staying at about the same place.
  Future<void> resizeBook(double size) async {
    final b = book;
    if (b == null) return;
    bookSize = size;
    SharedPreferences.getInstance().then((p) => p.setDouble('bookSize', size)).catchError((_) => false);
    final at = pages.isEmpty ? 0.0 : currentPage / pages.length;
    await openBytes(b.original, b.name, path: b.path, uri: b.uri);
    currentPage = (at * pages.length).round().clamp(0, pages.length - 1);
    notifyListeners();
  }

  Future<int> _addPdf(Uint8List bytes, String name, {String? path, String? uri, BookKind? book, Uint8List? original}) async {
    var tries = 0;
    var usedPassword = false;
    final first = await _open(
        bytes,
        name,
        askPassword == null
            ? null
            : () async {
                final pw = await askPassword!(name, tries++ > 0);
                if (pw != null) usedPassword = true;
                return pw;
              });
    var doc = first;
    var data = bytes;
    var prot = Protection.none;
    if (first.isEncrypted) {
      prot = Protection(encrypted: true, openPassword: usedPassword, method: Protection.methodOf(bytes), perms: first.permissions);
      // Work on an unlocked copy: everything (text, fonts, editing, saving) then just works,
      // and saving writes a PDF without the password.
      try {
        await first.loadPagesProgressively<void>();
        final clean = await first.encodePdf(removeSecurity: true);
        doc = await _open(clean, name);
        await first.dispose();
        data = clean;
      } catch (e) {
        debugPrint('unlock failed: $e');
      }
    }
    final src = SourceDoc(name: name, bytes: data, doc: doc, path: path, uri: uri, original: original ?? bytes, protection: prot, book: book);
    final big = !kIsWeb && data.length >= workerFrom;
    if (big) {
      src.worker = DocWorker(data);
    } else {
      src.fields = readFields(data);
    }
    sources.add(src);
    final at = sources.length - 1;
    src.isReady = false;
    src.ready = _finishLoading(src);
    if (!big && doc.pages.length <= 20) await src.ready;
    return at;
  }

  /// Measure the remaining pages and find the form fields, after the first page is up.
  Future<void> _finishLoading(SourceDoc src) async {
    bool open() => sources.any((x) => identical(x, src));
    try {
      await Future.wait([
        src.doc.loadPagesProgressively<void>(onPageLoadProgress: (done, total, _) {
          if (!open()) return false;
          notifyListeners();
          return true;
        }),
        if (src.worker != null)
          src.worker!.ask('fields').then((r) {
            if (r is List<FieldInfo>) src.fields = r;
          }),
      ]);
    } catch (e) {
      debugPrint('loading pages: $e');
    }
    src.isReady = true;
    if (src.worker != null && open()) notifyListeners();
  }

  Future<void> openBytes(Uint8List bytes, String name, {String? path, String? uri}) async {
    await clear();
    final si = await addSource(bytes, name, path: path, uri: uri);
    pages = [for (var i = 0; i < sources[si].doc.pages.length; i++) PageItem(id: nextId(), src: si, index: i)];
    title = name;
    currentPage = 0;
    resetHistory();
    notifyListeners();
  }

  Future<void> openPath(String path) async {
    final f = File(path);
    await openBytes(await readPdfFile(path), f.uri.pathSegments.isNotEmpty ? f.uri.pathSegments.last : 'document.pdf', path: path);
  }

  Future<void> appendBytes(Uint8List bytes, String name, {int? at}) async {
    final si = await addSource(bytes, name);
    final np = [for (var i = 0; i < sources[si].doc.pages.length; i++) PageItem(id: nextId(), src: si, index: i)];
    pages.insertAll((at ?? pages.length).clamp(0, pages.length), np);
    commit();
  }

  /// The single source file this document can be saved back to, if any.
  SourceDoc? get saveTarget {
    if (sources.isEmpty) return null;
    final used = pages.where((p) => p.src >= 0).map((p) => p.src).toSet();
    if (used.length != 1) return null;
    final s = sources[used.first];
    if (s.book != null) return null; // never write a PDF over the e-book
    return (s.path != null || s.uri != null) ? s : null;
  }

  static List<FieldInfo> readFields(Uint8List bytes) {
    sf.PdfDocument? d;
    try {
      d = sf.PdfDocument(inputBytes: bytes);
      return fieldsOf(d);
    } catch (e) {
      debugPrint('form read failed: $e');
      return [];
    } finally {
      d?.dispose();
    }
  }

  static List<FieldInfo> fieldsOf(sf.PdfDocument d) {
    final out = <FieldInfo>[];
    try {
      final fields = d.form.fields;
      for (var i = 0; i < fields.count; i++) {
        final f = fields[i];
        final pg = f.page;
        if (pg == null) continue;
        final pi = d.pages.indexOf(pg);
        if (pi < 0) continue;
        final name = f.name ?? 'field$i';
        if (f is sf.PdfTextBoxField) {
          out.add(FieldInfo(name: name, kind: FieldKind.text, page: pi, rects: [f.bounds], value: f.text,
              multiline: f.multiline, readOnly: f.readOnly));
        } else if (f is sf.PdfCheckBoxField) {
          out.add(FieldInfo(name: name, kind: FieldKind.check, page: pi, rects: [f.bounds], value: f.isChecked, readOnly: f.readOnly));
        } else if (f is sf.PdfComboBoxField) {
          final opts = <String>[for (var j = 0; j < f.items.count; j++) f.items[j].text];
          out.add(FieldInfo(name: name, kind: FieldKind.combo, page: pi, rects: [f.bounds], value: f.selectedIndex,
              options: opts, readOnly: f.readOnly));
        } else if (f is sf.PdfRadioButtonListField) {
          final rects = <Rect>[for (var j = 0; j < f.items.count; j++) f.items[j].bounds];
          final opts = <String>[for (var j = 0; j < f.items.count; j++) f.items[j].value];
          out.add(FieldInfo(name: name, kind: FieldKind.radio, page: pi, rects: rects, value: f.selectedIndex,
              options: opts, readOnly: f.readOnly));
        }
      }
    } catch (e) {
      debugPrint('form read failed: $e');
    }
    return out;
  }
}
