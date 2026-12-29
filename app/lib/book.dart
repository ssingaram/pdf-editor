import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import 'bookcore.dart';
import 'files.dart';

/// Reading e-books: EPUB, Kindle (MOBI, AZW, AZW3, PRC without copy
/// protection), FictionBook, comics (CBZ, CBT, CBR, CB7), text and web pages.
/// All become the same list of blocks, which book_pdf.dart lays out as pages.

enum BookKind { epub, mobi, fb2, comic, text, html, packedComic, djvu, kfx }

/// Extensions the app opens besides PDF.
const bookExtensions = ['epub', 'mobi', 'azw', 'azw3', 'prc', 'fb2', 'fbz', 'cbz', 'cbr', 'cb7', 'cbt', 'djvu', 'djv', 'kfx', 'azw8', 'txt', 'html', 'htm', 'xhtml'];
const openExtensions = ['pdf', ...bookExtensions];

final _ext = RegExp('\\.(fb2\\.zip|${openExtensions.join('|')})\$', caseSensitive: false);

/// A file name the app can open.
bool isReadable(String name) => _ext.hasMatch(name);

/// The extension of a document's name.
final docEnding = _ext;

/// The name without the document's extension.
String docBase(String name) => name.replaceAll(_ext, '');

class Run {
  const Run(this.text, {this.bold = false, this.italic = false, this.mono = false, this.scale = 1, this.rise = 0, this.underline = false, this.strike = false});
  final String text; // '\n': line break
  final bool bold, italic, mono, underline, strike;
  final double scale, rise; // rise: superscript (+) or subscript (−), in ems
}

enum BAlign { left, center, right }

sealed class Block {
  List<String> ids = []; // link targets at this place
}

class Para extends Block {
  Para(this.runs, {this.heading = 0, this.align = BAlign.left, this.indent = 0, this.left = 0, this.bullet, this.pre = false, this.before = 0, this.after = .55});
  final List<Run> runs;
  final int heading; // 1–6, 0: normal text
  final BAlign align;
  final double indent, left, before, after; // in ems
  final String? bullet;
  final bool pre;
  String get text => runs.map((r) => r.text).join();
}

class Pic extends Block {
  Pic(this.bytes, {this.full = false});
  final Uint8List bytes;
  final bool full; // a page of its own (comics, covers)
}

class Rule extends Block {}

class PageBreak extends Block {}

class BTable extends Block {
  BTable(this.rows);
  final List<List<Para>> rows;
}

typedef TocEntry = ({String title, int level, String target});

class Book {
  Book({this.title = '', this.author = '', required this.blocks, List<TocEntry>? toc}) : toc = toc ?? [];
  String title, author;
  final List<Block> blocks;
  List<TocEntry> toc;
}

bool _starts(Uint8List b, List<int> sig, [int at = 0]) {
  if (b.length < at + sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (b[at + i] != sig[i]) return false;
  }
  return true;
}

String _ascii(Uint8List b, int from, int n) => b.length < from + n ? '' : latin1.decode(Uint8List.sublistView(b, from, from + n));

/// What kind of book [bytes] are, going by the content first; null: not a book
/// (a PDF, normally). Throws a [FileProblem] for books that can't be read.
BookKind? bookKind(Uint8List bytes, String name) {
  final head = _ascii(bytes, 0, math.min(1024, bytes.length));
  if (head.contains('%PDF-')) return null;
  final n = name.toLowerCase();
  if (_starts(bytes, [0x50, 0x4B, 3, 4])) {
    // the name of the first entry, and of the rest in the directory at the end
    if (n.endsWith('.epub') || head.contains('mimetypeapplication/epub')) return BookKind.epub;
    if (n.endsWith('.fbz') || n.endsWith('.fb2.zip')) return BookKind.fb2;
    if (n.endsWith('.cbz') || n.endsWith('.cbr') || n.endsWith('.cb7')) return BookKind.comic;
    final List<String> names;
    try {
      names = [for (final f in ZipDecoder().decodeBytes(bytes).files) f.name.toLowerCase()];
    } catch (_) {
      return null;
    }
    if (names.contains('meta-inf/container.xml')) return BookKind.epub;
    if (names.any((x) => RegExp(r'\.(voucher|kfx|azw)$').hasMatch(x) || x.startsWith('amzn'))) throw const FileProblem('This Kindle download is packed for the Kindle app and can’t be opened. If Amazon offers the book as EPUB or PDF under “Manage Your Content and Devices”, that copy opens here');
    if (names.any((x) => x.endsWith('.fb2'))) return BookKind.fb2;
    if (names.any(_isPicture) && !names.any((x) => x == '[content_types].xml')) return BookKind.comic;
    return null;
  }
  final pdb = _ascii(bytes, 60, 8);
  if (pdb == 'BOOKMOBI' || pdb == 'TEXtREAd') return BookKind.mobi;
  if (head.startsWith('CONT') && bytes.length > 18) return BookKind.kfx;
  if (head.startsWith('TPZ') || _starts(bytes, [0xEA, 0x44, 0x52, 0x4D, 0x49, 0x4F, 0x4E])) {
    throw const FileProblem('This Kindle book is copy-protected (DRM). It only opens in the Kindle app. If Amazon offers it as EPUB or PDF under “Manage Your Content and Devices”, that copy opens here');
  }
  if (head.startsWith('Rar!') || _starts(bytes, [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])) return BookKind.packedComic;
  if (_ascii(bytes, 257, 5) == 'ustar' || n.endsWith('.cbt')) return BookKind.comic;
  if (head.startsWith('AT&TFORM')) return BookKind.djvu;
  if (head.startsWith('ITSF')) throw const FileProblem('Windows help files (CHM) can’t be opened');
  if (head.contains('<FictionBook') || n.endsWith('.fb2')) return BookKind.fb2;
  if (RegExp(r'\.x?html?$').hasMatch(n)) return BookKind.html;
  if (n.endsWith('.txt')) return BookKind.text;
  if (_ext.hasMatch(n) && !n.endsWith('.pdf')) throw const FileProblem('This e-book is damaged or not in the format its name says');
  return null;
}

Book readBook(Uint8List bytes, BookKind kind, String name) {
  final Book b;
  try {
    b = switch (kind) {
      BookKind.epub => _Epub(bytes).read(),
      BookKind.mobi => _Mobi(bytes).read(),
      BookKind.fb2 => _fb2(bytes),
      BookKind.comic => comicOf(_comicPages(bytes)),
      BookKind.packedComic => comicOf(coreFiles(coreRead(bytes.first == 0x52 ? CoreKind.rar : CoreKind.sevenZip, bytes))),
      BookKind.kfx => _kfx(coreFiles(coreRead(CoreKind.kfx, bytes))),
      BookKind.djvu => throw StateError('laid out already'),
      BookKind.html => _htmlBook(decodeText(bytes)),
      BookKind.text => _textBook(decodeText(bytes)),
    };
  } on FileProblem {
    rethrow;
  } catch (e) {
    throw FileProblem('This e-book is damaged and can’t be opened (${e.runtimeType})');
  }
  if (!b.blocks.any((x) => x is Pic || x is BTable || x is Para)) throw const FileProblem('Nothing readable was found in this e-book');
  if (b.title.isEmpty) b.title = docBase(name);
  if (b.toc.isEmpty) _tocFromHeadings(b);
  return b;
}

void _tocFromHeadings(Book b) {
  var n = 0;
  final top = b.blocks.whereType<Para>().where((p) => p.heading > 0).fold<int>(6, (m, p) => math.min(m, p.heading));
  for (final p in b.blocks.whereType<Para>()) {
    final t = p.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (p.heading == 0 || p.heading > top + 2 || t.isEmpty) continue;
    final id = '#toc${n++}';
    p.ids.add(id);
    b.toc.add((title: t, level: p.heading - top, target: id));
  }
}

// ---------- text decoding ----------

const _cp1251 = 'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—\u0098™љ›њќћџ\u00a0ЎўЈ¤Ґ¦§Ё©Є«¬\u00ad®Ї°±Ііґµ¶·ё№є»јЅѕї';
const _cp1252 = '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ';

String _single(Uint8List b, bool cyrillic) {
  final out = StringBuffer();
  for (final c in b) {
    if (c < 0x80) {
      out.writeCharCode(c);
    } else if (cyrillic) {
      out.write(c >= 0xC0 ? String.fromCharCode(0x410 + c - 0xC0) : _cp1251[c - 0x80]);
    } else {
      out.write(c < 0xA0 ? _cp1252[c - 0x80] : String.fromCharCode(c));
    }
  }
  return out.toString();
}

/// Text in the encoding it says or shows itself to be in.
String decodeText(Uint8List b, [String? says]) {
  if (_starts(b, [0xEF, 0xBB, 0xBF])) return utf8.decode(Uint8List.sublistView(b, 3), allowMalformed: true);
  if (_starts(b, [0xFF, 0xFE]) || _starts(b, [0xFE, 0xFF])) {
    final little = b[0] == 0xFF;
    return String.fromCharCodes([for (var i = 2; i + 1 < b.length; i += 2) little ? b[i] | b[i + 1] << 8 : b[i] << 8 | b[i + 1]]);
  }
  final head = _ascii(b, 0, math.min(1024, b.length));
  final enc = (says ?? RegExp('(?:encoding|charset)\\s*=\\s*["\']?([\\w-]+)', caseSensitive: false).firstMatch(head)?.group(1) ?? '').toLowerCase();
  if (enc.contains('1251')) return _single(b, true);
  if (enc.contains('1252') || enc.contains('8859-1') || enc == 'latin1') return _single(b, false);
  try {
    return utf8.decode(b);
  } on FormatException {
    // no valid UTF-8: Western or Russian, whichever the letters suggest
    var high = 0, cyr = 0;
    for (var i = 0; i < b.length && i < 200000; i++) {
      if (b[i] >= 0x80) {
        high++;
        if (b[i] >= 0xC0 && i > 0 && b[i - 1] >= 0xC0) cyr++;
      }
    }
    return enc.contains('utf') ? utf8.decode(b, allowMalformed: true) : _single(b, cyr > high * .5);
  }
}

// ---------- web pages (inside EPUB, Kindle and converted FictionBook) ----------

typedef _Css = Map<String, Map<String, String>>;

/// The simple rules of a style sheet: tag, .class, tag.class and #id.
void _parseCss(String css, _Css into) {
  css = css.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  for (final m in RegExp(r'([^{}]+)\{([^{}]*)\}').allMatches(css)) {
    final props = _decls(m[2]!);
    if (props.isEmpty) continue;
    for (final s in m[1]!.split(',')) {
      final t = s.trim();
      if (!RegExp(r'^[\w-]*([.#][\w-]+)?$').hasMatch(t) || t.isEmpty) continue;
      (into[t.toLowerCase()] ??= {}).addAll(props);
    }
  }
}

Map<String, String> _decls(String s) => {
      for (final d in s.split(';'))
        if (d.contains(':')) d.substring(0, d.indexOf(':')).trim().toLowerCase(): d.substring(d.indexOf(':') + 1).replaceAll('!important', '').trim().toLowerCase()
    };

double? _em(String? v, [double of = 1]) {
  final m = RegExp(r'^(-?[\d.]+)(em|rem|px|pt|%)?$').firstMatch(v ?? '');
  final n = double.tryParse(m?[1] ?? '');
  if (n == null) return null;
  return switch (m![2]) { 'px' => n / 16, 'pt' => n / 12, '%' => n / 100 * of, _ => n };
}

class _Style {
  const _Style({this.bold = false, this.italic = false, this.mono = false, this.pre = false, this.scale = 1, this.rise = 0, this.underline = false, this.strike = false, this.align = BAlign.left, this.indent = 0, this.left = 0, this.heading = 0});
  final bool bold, italic, mono, pre, underline, strike;
  final double scale, rise, indent, left;
  final BAlign align;
  final int heading;
  _Style copy({bool? bold, bool? italic, bool? mono, bool? pre, double? scale, double? rise, bool? underline, bool? strike, BAlign? align, double? indent, double? left, int? heading}) => _Style(
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      mono: mono ?? this.mono,
      pre: pre ?? this.pre,
      scale: scale ?? this.scale,
      rise: rise ?? this.rise,
      underline: underline ?? this.underline,
      strike: strike ?? this.strike,
      align: align ?? this.align,
      indent: indent ?? this.indent,
      left: left ?? this.left,
      heading: heading ?? this.heading);
}

const _void = {'br', 'hr', 'img', 'image', 'input', 'link', 'meta', 'col', 'area', 'base', 'embed', 'param', 'source', 'track', 'wbr'};

/// The HTML reader takes `<a id="x"/>` for an opening tag: close such tags properly.
String _closeTags(String s) => s.replaceAllMapped(RegExp(r'<([a-zA-Z][\w:-]*)((?:\s+[^<>]*?)?)\s*/>'), (m) => _void.contains(m[1]!.toLowerCase()) ? m[0]! : '<${m[1]}${m[2]}></${m[1]}>');

class _Walker {
  _Walker({required this.css, required this.image, this.file = ''});
  final _Css css;
  final Uint8List? Function(String src) image;
  final String file; // ids become "file#id"
  final List<Block> out = [];
  List<Run> _runs = [];
  final List<String> _ids = [];
  _Style _para = const _Style();
  double _before = 0, _after = .55;
  String? _bullet;
  bool _space = true; // the text so far ends in a space (or is empty)

  static const _blocks = {
    'p', 'div', 'section', 'article', 'header', 'footer', 'aside', 'main', 'nav', 'figure', 'figcaption', 'blockquote', 'address', 'center', 'ul', 'ol', 'li', 'dl', 'dt', 'dd', 'pre', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'body', 'form', 'fieldset', 'details', 'summary', 'hgroup' //
  };

  void _add(Block b) {
    b.ids.addAll(_ids);
    _ids.clear();
    out.add(b);
  }

  void _flush() {
    while (_runs.isNotEmpty && !_para.pre && _runs.last.text.trim().isEmpty) {
      _runs.removeLast();
    }
    if (_runs.isNotEmpty) {
      _add(Para(_runs, heading: _para.heading, align: _para.align, indent: _bullet == null ? _para.indent : 0, left: _para.left, bullet: _bullet, pre: _para.pre, before: _before, after: _after));
      _bullet = null;
      _before = 0;
    }
    _runs = [];
    _space = true;
  }

  void _text(String t, _Style s) {
    if (!s.pre) {
      t = t.replaceAll(RegExp(r'[ \t\r\n\f]+'), ' ');
      if (_space && t.startsWith(' ')) t = t.substring(1);
    } else {
      t = t.replaceAll('\r', '').replaceAll('\t', '    ');
    }
    t = t.replaceAll('\u00ad', '').replaceAll('\u200b', '').replaceAll('\ufeff', '');
    if (t.isEmpty) return;
    if (_runs.isEmpty) _para = s;
    _runs.add(Run(t, bold: s.bold, italic: s.italic, mono: s.mono, scale: s.scale, rise: s.rise, underline: s.underline, strike: s.strike));
    _space = !s.pre && t.endsWith(' ');
  }

  static String? _attr(dom.Element e, String name) {
    for (final a in e.attributes.entries) {
      final k = a.key.toString().toLowerCase();
      if (k == name || k.endsWith(':$name') || k.endsWith(' $name')) return a.value;
    }
    return null;
  }

  Map<String, String> _props(dom.Element e) {
    final tag = e.localName ?? '';
    final p = <String, String>{...?css[tag]};
    for (final c in e.classes) {
      final k = c.toLowerCase();
      p.addAll(css['.$k'] ?? const {});
      p.addAll(css['$tag.$k'] ?? const {});
    }
    if (e.id.isNotEmpty) p.addAll(css['#${e.id.toLowerCase()}'] ?? const {});
    final own = e.attributes['style'];
    if (own != null) p.addAll(_decls(own));
    return p;
  }

  void walk(dom.Node n, _Style s, {int list = 0}) {
    if (n is dom.Text) return _text(n.data, s);
    if (n is! dom.Element) {
      for (final c in n.nodes) {
        walk(c, s, list: list);
      }
      return;
    }
    final tag = n.localName ?? '';
    if (const {'script', 'style', 'head', 'title', 'template', 'audio', 'video', 'object', 'iframe', 'rt', 'rp', 'math'}.contains(tag)) return;
    final p = _props(n);
    if (p['display'] == 'none') return;
    final block = _blocks.contains(tag);
    if (block) _flush();
    for (final id in [n.id, if (tag == 'a') n.attributes['name'] ?? '']) {
      if (id.isNotEmpty) _ids.add('$file#$id');
    }
    final brk = p['page-break-before'] ?? p['break-before'];
    if (block && (brk == 'always' || brk == 'page')) _add(PageBreak());

    // style
    final w = p['font-weight'], d = p['text-decoration'] ?? '', f = p['font-family'] ?? '';
    var t = s;
    if (block && s.indent != 0) t = t.copy(indent: 0);
    switch (tag) {
      case 'b' || 'strong' || 'th' || 'dt':
        t = t.copy(bold: true);
      case 'i' || 'em' || 'cite' || 'var' || 'dfn' || 'address':
        t = t.copy(italic: true);
      case 'u' || 'ins':
        t = t.copy(underline: true);
      case 's' || 'strike' || 'del':
        t = t.copy(strike: true);
      case 'code' || 'tt' || 'kbd' || 'samp':
        t = t.copy(mono: true, scale: t.scale * .9);
      case 'pre':
        t = t.copy(mono: true, pre: true, scale: t.scale * .85);
      case 'sup':
        t = t.copy(rise: .33, scale: t.scale * .7);
      case 'sub':
        t = t.copy(rise: -.15, scale: t.scale * .7);
      case 'small':
        t = t.copy(scale: t.scale * .85);
      case 'big':
        t = t.copy(scale: t.scale * 1.2);
      case 'center':
        t = t.copy(align: BAlign.center);
      case 'blockquote' || 'dd':
        t = t.copy(left: t.left + 1.6);
      case 'ul' || 'ol':
        t = t.copy(left: t.left + 1.5);
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        t = t.copy(heading: int.parse(tag[1]), bold: true);
    }
    if (w == 'bold' || w == 'bolder' || (int.tryParse(w ?? '') ?? 0) >= 600) t = t.copy(bold: true);
    if (w == 'normal' || w == '400') t = t.copy(bold: false);
    if (p['font-style'] == 'italic' || p['font-style'] == 'oblique') t = t.copy(italic: true);
    if (p['font-style'] == 'normal') t = t.copy(italic: false);
    if (d.contains('underline')) t = t.copy(underline: true);
    if (d.contains('line-through')) t = t.copy(strike: true);
    if (f.contains('mono') || f.contains('courier')) t = t.copy(mono: true);
    if (!const {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}.contains(tag)) {
      final z = _em(p['font-size']) ?? switch (p['font-size']) { 'small' || 'smaller' => .85, 'x-small' => .7, 'large' || 'larger' => 1.2, 'x-large' => 1.5, 'xx-large' => 2.0, _ => null };
      if (z != null && z > 0) t = t.copy(scale: (t.scale * z).clamp(.6, 2.4));
    }
    final a = p['text-align'] ?? n.attributes['align']?.toLowerCase();
    if (a != null) t = t.copy(align: a == 'center' ? BAlign.center : a == 'right' || a == 'end' ? BAlign.right : BAlign.left);
    var after = .55;
    if (block) {
      final ind = _em(p['text-indent'], 20) ?? (tag == 'p' ? _em(n.attributes['width']) : null);
      if (ind != null && ind > 0) {
        t = t.copy(indent: math.min(ind, 2.5));
        after = 0; // indented paragraphs follow each other without a gap, as in print
      }
      final ml = _em(p['margin-left'], 20);
      if (ml != null && ml > 0 && tag != 'body') t = t.copy(left: math.min(t.left + ml, 8));
      after = math.max(after, math.min(_em(p['margin-bottom']) ?? 0, 2));
      _before = math.max(_before, math.min(_em(p['margin-top']) ?? _em(n.attributes['height']) ?? 0, 3));
      if (t.heading > 0) after = .6;
      _after = after;
    }

    switch (tag) {
      case 'br':
        _runs.isEmpty && out.isNotEmpty ? _before = math.min(_before + 1, 3) : _runs.add(const Run('\n'));
        _space = true;
        return;
      case 'hr':
        _flush();
        _add(n.classes.contains('pagebreak') ? PageBreak() : Rule());
        return;
      case 'img' || 'image':
        final src = _attr(n, 'src') ?? _attr(n, 'href') ?? _attr(n, 'recindex');
        final b = src == null ? null : image(src);
        if (b == null) {
          final alt = n.attributes['alt'];
          if (alt != null && alt.trim().isNotEmpty) _text('[$alt]', t.copy(italic: true));
          return;
        }
        _flush();
        _add(Pic(b));
        return;
      case 'table':
        _table(n, t);
        return;
      case 'li':
        final parent = n.parent;
        if (parent?.localName == 'ol') {
          final items = parent!.children.where((c) => c.localName == 'li').toList();
          _bullet = '${(int.tryParse(parent.attributes['start'] ?? '') ?? 1) + items.indexOf(n)}.';
        } else {
          _bullet = list > 1 ? '–' : '•';
        }
        _after = .2;
    }
    final deeper = tag == 'ul' || tag == 'ol' ? list + 1 : list;
    for (final c in n.nodes) {
      walk(c, t, list: deeper);
      if (block) _after = tag == 'li' ? .2 : after;
    }
    if (tag == 'td' || tag == 'th') _text(' ', t);
    if (block) _flush();
    if (tag == 'li') _bullet = null;
    final end = p['page-break-after'] ?? p['break-after'];
    if (block && (end == 'always' || end == 'page')) _add(PageBreak());
  }

  void _table(dom.Element t, _Style s) {
    _flush();
    final rows = <List<Para>>[], pics = <Block>[];
    for (final r in t.querySelectorAll('tr')) {
      final cells = <Para>[];
      for (final c in r.children.where((c) => c.localName == 'td' || c.localName == 'th')) {
        final w = _Walker(css: css, image: image, file: file)..walk(c, s.copy(left: 0, indent: 0));
        w._flush();
        _ids.addAll([...w._ids, for (final b in w.out) ...b.ids]);
        final runs = <Run>[];
        for (final b in w.out) {
          if (b is Para) {
            if (runs.isNotEmpty) runs.add(const Run('\n'));
            runs.addAll(b.runs);
          } else if (b is Pic) {
            pics.add(Pic(b.bytes));
          }
        }
        cells.add(Para(runs, align: w.out.whereType<Para>().firstOrNull?.align ?? BAlign.left));
      }
      if (cells.any((c) => c.runs.isNotEmpty)) rows.add(cells);
    }
    if (rows.isNotEmpty) {
      if (rows.every((r) => r.length == 1)) {
        // a frame, not a table
        for (final r in rows) {
          _add(Para(r.first.runs, align: r.first.align, left: s.left));
        }
      } else {
        _add(BTable(rows));
      }
    }
    pics.forEach(_add);
  }

  List<Block> finish() {
    _flush();
    if (_ids.isNotEmpty && out.isNotEmpty) out.last.ids.addAll(_ids);
    return out;
  }
}

List<Block> _page(String source, {required _Css css, required Uint8List? Function(String) image, String file = ''}) {
  final d = html.parse(_closeTags(source));
  final own = d.querySelectorAll('style');
  if (own.isNotEmpty) {
    css = {for (final e in css.entries) e.key: {...e.value}};
    for (final s in own) {
      _parseCss(s.text, css);
    }
  }
  final w = _Walker(css: css, image: image, file: file);
  final body = d.body;
  if (body != null) w.walk(body, const _Style());
  return w.finish();
}

Uint8List? _dataUri(String s) {
  if (!s.startsWith('data:image')) return null;
  try {
    return UriData.parse(s.replaceAll(RegExp(r'\s'), '')).contentAsBytes();
  } catch (_) {
    return null;
  }
}

Book _htmlBook(String s) => Book(title: html.parse(s).querySelector('title')?.text.trim() ?? '', blocks: _page(s, css: {}, image: _dataUri));

Book _textBook(String s) {
  s = s.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll('\t', '    ');
  final lines = s.split('\n');
  final filled = lines.where((l) => l.trim().isNotEmpty).toList();
  // lines all kept to a width were broken by hand: join them up again
  final longest = filled.fold<int>(0, (m, l) => math.max(m, l.length));
  final wrapped = longest <= 100 && filled.length > 20 && filled.where((l) => l.length > longest * .6).length > filled.length * .5;
  final blocks = <Block>[];
  void para(String t) {
    t = t.trim();
    if (t.isEmpty) return;
    final head = t.length < 70 && RegExp(r'^(chapter|part|book|prologue|epilogue|appendix)\b', caseSensitive: false).hasMatch(t);
    blocks.add(Para([Run(t, bold: head)], heading: head ? 2 : 0));
  }

  if (wrapped) {
    s.split(RegExp(r'\n\s*\n')).forEach((p) => para(p.split('\n').map((l) => l.trim()).join(' ')));
  } else {
    lines.forEach(para);
  }
  return Book(blocks: blocks);
}

// ---------- EPUB ----------

class _Epub {
  _Epub(Uint8List bytes) {
    for (final f in ZipDecoder().decodeBytes(bytes).files) {
      if (f.isFile) _files[f.name.replaceAll('\\', '/')] = f;
    }
    for (final k in _files.keys) {
      _lower[k.toLowerCase()] = k;
    }
  }
  final Map<String, ArchiveFile> _files = {};
  final Map<String, String> _lower = {};

  Uint8List? _bytes(String path) {
    final f = _files[path] ?? _files[_lower[path.toLowerCase()]];
    return f == null ? null : Uint8List.fromList(f.content as List<int>);
  }

  String? _string(String path) {
    final b = _bytes(path);
    return b == null ? null : decodeText(b);
  }

  static String _resolve(String from, String href) {
    try {
      href = Uri.decodeFull(href);
    } catch (_) {}
    final parts = from.split('/')..removeLast();
    if (href.startsWith('/')) parts.clear();
    for (final p in href.split('/')) {
      if (p == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (p != '.' && p.isNotEmpty) {
        parts.add(p);
      }
    }
    return parts.join('/');
  }

  Book read() {
    final enc = _string('META-INF/encryption.xml');
    if (enc != null) {
      // fonts may be scrambled; anything else means copy protection
      final locked = RegExp('URI="([^"]+)"').allMatches(enc).map((m) => m[1]!.toLowerCase()).where((u) => !RegExp(r'\.(otf|ttf|woff2?)$').hasMatch(u));
      if (locked.isNotEmpty) throw const FileProblem('This book is copy-protected (DRM). It only opens in the app of the shop it came from');
    }
    final c = _string('META-INF/container.xml');
    var opf = c == null ? null : RegExp('full-path\\s*=\\s*["\']([^"\']+)').firstMatch(c)?.group(1);
    opf ??= _files.keys.where((k) => k.toLowerCase().endsWith('.opf')).firstOrNull;
    if (opf == null) throw const FileProblem('This e-book is damaged: its list of contents is missing');
    final x = XmlDocument.parse(_string(opf)!.trimLeft());
    Iterable<XmlElement> all(XmlNode n, String tag) => n.descendants.whereType<XmlElement>().where((e) => e.name.local == tag);
    final byId = <String, ({String path, String type, String props})>{};
    for (final i in all(x, 'item')) {
      byId[i.getAttribute('id') ?? ''] = (path: _resolve(opf, i.getAttribute('href') ?? ''), type: i.getAttribute('media-type') ?? '', props: i.getAttribute('properties') ?? '');
    }
    final sheets = <String, _Css>{};
    final pics = <String, Uint8List?>{};
    final blocks = <Block>[];
    final spine = [for (final r in all(x, 'itemref')) byId[r.getAttribute('idref') ?? '']].nonNulls.toList();
    for (final item in spine) {
      if (item.type.startsWith('image/')) {
        final b = _bytes(item.path);
        if (b != null) blocks.add(Pic(b, full: true)..ids.add(item.path));
        continue;
      }
      final src = _string(item.path);
      if (src == null) continue;
      final css = <String, Map<String, String>>{};
      for (final m in RegExp(r'<link\b[^>]*>', caseSensitive: false).allMatches(src)) {
        final h = RegExp('href\\s*=\\s*["\']([^"\']+)').firstMatch(m[0]!)?.group(1);
        if (h == null || !h.toLowerCase().contains('.css')) continue;
        final p = _resolve(item.path, h);
        final sheet = sheets[p] ??= () {
          final into = <String, Map<String, String>>{};
          _parseCss(_string(p) ?? '', into);
          return into;
        }();
        sheet.forEach((k, v) => (css[k] ??= {}).addAll(v));
      }
      final got = _page(src, css: css, file: item.path, image: (s) => _dataUri(s) ?? (pics[_resolve(item.path, s.split('#').first)] ??= _bytes(_resolve(item.path, s.split('#').first))));
      if (got.isEmpty) continue;
      if (blocks.isNotEmpty) blocks.add(PageBreak());
      // a page with nothing but a picture (the cover) shows it large
      if (got.length == 1 && got.first is Pic) {
        blocks.add(Pic((got.first as Pic).bytes, full: true)..ids.addAll([item.path, ...got.first.ids]));
      } else {
        got.first.ids.insert(0, item.path);
        blocks.addAll(got);
      }
    }
    final book = Book(title: all(x, 'title').firstOrNull?.innerText.trim() ?? '', author: all(x, 'creator').map((e) => e.innerText.trim()).join(', '), blocks: blocks);
    try {
      final nav = byId.values.where((i) => i.props.split(' ').contains('nav')).firstOrNull;
      final ncx = byId.values.where((i) => i.type == 'application/x-dtbncx+xml' || i.path.endsWith('.ncx')).firstOrNull;
      if (nav != null) _nav(nav.path, book.toc);
      if (book.toc.isEmpty && ncx != null) _ncx(ncx.path, book.toc);
    } catch (_) {
      book.toc.clear();
    }
    return book;
  }

  String _target(String from, String href) {
    final i = href.indexOf('#');
    final path = i == 0 ? from : _resolve(from, i < 0 ? href : href.substring(0, i));
    return i < 0 ? path : '$path${href.substring(i)}';
  }

  void _nav(String path, List<TocEntry> toc) {
    final d = html.parse(_closeTags(_string(path) ?? ''));
    final navs = d.querySelectorAll('nav');
    final n = navs.where((e) => e.attributes.entries.any((a) => a.key.toString().endsWith('type') && a.value == 'toc')).firstOrNull ?? navs.firstOrNull;
    void list(dom.Element ol, int level) {
      for (final li in ol.children.where((e) => e.localName == 'li')) {
        final a = li.children.where((e) => e.localName == 'a' || e.localName == 'span').firstOrNull;
        final sub = li.children.where((e) => e.localName == 'ol').firstOrNull;
        final t = a?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
        final h = a?.attributes['href'];
        if (t.isNotEmpty && h != null) toc.add((title: t, level: level, target: _target(path, h)));
        if (sub != null) list(sub, h == null ? level : level + 1);
      }
    }

    final ol = n?.querySelector('ol');
    if (ol != null) list(ol, 0);
  }

  void _ncx(String path, List<TocEntry> toc) {
    final x = XmlDocument.parse((_string(path) ?? '').trimLeft());
    void points(XmlElement e, int level) {
      for (final p in e.childElements.where((c) => c.name.local == 'navPoint')) {
        final t = p.childElements.where((c) => c.name.local == 'navLabel').firstOrNull?.innerText.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
        final src = p.childElements.where((c) => c.name.local == 'content').firstOrNull?.getAttribute('src');
        if (t.isNotEmpty && src != null) toc.add((title: t, level: level, target: _target(path, src)));
        points(p, level + 1);
      }
    }

    final map = x.descendants.whereType<XmlElement>().where((e) => e.name.local == 'navMap').firstOrNull;
    if (map != null) points(map, 0);
  }
}

// ---------- FictionBook ----------

Book _fb2(Uint8List bytes) {
  if (_starts(bytes, [0x50, 0x4B])) {
    final f = ZipDecoder().decodeBytes(bytes).files.where((f) => f.name.toLowerCase().endsWith('.fb2')).first;
    bytes = Uint8List.fromList(f.content as List<int>);
  }
  final x = XmlDocument.parse(decodeText(bytes).trimLeft());
  Iterable<XmlElement> all(XmlNode n, String tag) => n.descendants.whereType<XmlElement>().where((e) => e.name.local == tag);
  final pics = {for (final b in all(x, 'binary')) b.getAttribute('id') ?? '': b.innerText};
  Uint8List? image(String s) {
    try {
      return base64.decode(pics[s.replaceFirst('#', '')]!.replaceAll(RegExp(r'\s'), ''));
    } catch (_) {
      return null;
    }
  }

  String? href(XmlElement e) => e.attributes.where((a) => a.name.local == 'href').firstOrNull?.value;
  final out = StringBuffer();
  const esc = HtmlEscape();
  void write(XmlNode n, int depth) {
    if (n is XmlText || n is XmlCDATA) {
      out.write(esc.convert(n.value ?? ''));
      return;
    }
    if (n is! XmlElement) return;
    final id = n.getAttribute('id'), at = id == null ? '' : ' id="${esc.convert(id)}"';
    void inner(String open, String close, [int d = 0]) {
      out.write(open);
      for (final c in n.children) {
        write(c, depth + d);
      }
      out.write(close);
    }

    switch (n.name.local) {
      case 'body':
        inner('<div$at>', '</div>');
      case 'section':
        if (depth <= 1) out.write('<hr class="pagebreak">');
        inner('<div$at>', '</div>', 1);
      case 'title':
        final h = depth.clamp(1, 4);
        out.write('<h$h>');
        var first = true;
        for (final c in n.childElements) {
          if (!first) out.write('<br>');
          first = false;
          for (final k in c.children) {
            write(k, depth);
          }
        }
        out.write('</h$h>');
      case 'subtitle':
        inner('<p$at align="center"><b>', '</b></p>');
      case 'p':
        inner('<p$at>', '</p>');
      case 'v':
        inner('<div>', '</div>');
      case 'stanza':
        inner('<div style="margin-bottom:.8em">', '</div><br>');
      case 'poem' || 'cite' || 'epigraph':
        inner('<blockquote$at>', '</blockquote>');
      case 'text-author':
        inner('<p align="right"><i>', '</i></p>');
      case 'empty-line':
        out.write('<div>&nbsp;</div>');
      case 'image':
        out.write('<img src="${esc.convert(href(n) ?? '')}">');
      case 'emphasis':
        inner('<i>', '</i>');
      case 'strong':
        inner('<b>', '</b>');
      case 'strikethrough':
        inner('<s>', '</s>');
      case 'code':
        inner('<code>', '</code>');
      case 'sup' || 'sub' || 'table' || 'tr' || 'td' || 'th':
        inner('<${n.name.local}$at>', '</${n.name.local}>');
      default:
        inner('', '');
    }
  }

  final info = all(x, 'title-info').firstOrNull;
  final cover = info == null ? null : all(info, 'coverpage').expand((c) => all(c, 'image')).firstOrNull;
  for (final b in x.rootElement.childElements.where((e) => e.name.local == 'body')) {
    write(b, 1);
  }
  final front = cover == null ? null : image(href(cover) ?? '');
  final author = info == null ? null : all(info, 'author').firstOrNull;
  final blocks = _page(out.toString(), css: {}, image: image);
  while (blocks.isNotEmpty && blocks.first is PageBreak) {
    blocks.removeAt(0);
  }
  return Book(
      title: info == null ? '' : all(info, 'book-title').firstOrNull?.innerText.trim() ?? '',
      author: author == null ? '' : [for (final t in ['first-name', 'middle-name', 'last-name']) ...all(author, t).map((e) => e.innerText.trim())].where((s) => s.isNotEmpty).join(' '),
      blocks: [if (front != null) ...[Pic(front, full: true), PageBreak()], ...blocks]);
}

// ---------- Kindle's KFX (unpacked by the app's own library) ----------

Book _kfx(Map<String, Uint8List> f) {
  String text(String k) => f[k] == null ? '' : utf8.decode(f[k]!, allowMalformed: true).trim();
  final cover = f[text('cover')], blocks = <Block>[];
  for (final k in f.keys.where((k) => k.startsWith('page/'))) {
    final got = _page(text(k), css: {}, image: (s) => f[s]);
    if (got.isEmpty) continue;
    if (blocks.isNotEmpty) blocks.add(PageBreak());
    blocks.addAll(got.length == 1 && got.first is Pic ? [Pic((got.first as Pic).bytes, full: true)..ids.addAll(got.first.ids)] : got);
  }
  return Book(title: text('title'), author: text('author'), blocks: [if (cover != null && blocks.firstOrNull is! Pic) ...[Pic(cover, full: true), PageBreak()], ...blocks], toc: [
    for (final l in text('toc').split('\n'))
      if (l.split('\t') case [final level, final title, final at]) (title: title, level: int.tryParse(level) ?? 0, target: at)
  ]);
}

// ---------- comics ----------

bool _isPicture(String n) => RegExp(r'\.(jpe?g|png|gif|webp|bmp)$', caseSensitive: false).hasMatch(n) && !n.contains('__MACOSX') && !n.split('/').last.startsWith('.');

/// "page2" before "page10".
int naturalOrder(String a, String b) {
  final re = RegExp(r'\d+|\D+');
  final x = re.allMatches(a.toLowerCase()).map((m) => m[0]!).toList(), y = re.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final p = BigInt.tryParse(x[i]), q = BigInt.tryParse(y[i]);
    final c = p != null && q != null ? p.compareTo(q) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length - y.length;
}

Map<String, Uint8List> _comicPages(Uint8List bytes) {
  final a = _starts(bytes, [0x50, 0x4B]) ? ZipDecoder().decodeBytes(bytes) : TarDecoder().decodeBytes(bytes);
  return {
    for (final f in a.files)
      if (f.isFile && _isPicture(f.name)) f.name: Uint8List.fromList(f.content as List<int>)
  };
}

Book comicOf(Map<String, Uint8List> pages) => Book(blocks: [for (final n in pages.keys.where(_isPicture).toList()..sort(naturalOrder)) Pic(pages[n]!, full: true)]);

// ---------- Kindle (Mobipocket, KF8) ----------

class _Mobi {
  _Mobi(this.b) : d = ByteData.sublistView(b);
  final Uint8List b;
  final ByteData d;
  late final int count = d.getUint16(76);

  Uint8List rec(int i) {
    if (i < 0 || i >= count) throw const FormatException('record');
    final from = d.getUint32(78 + 8 * i), to = i + 1 < count ? d.getUint32(78 + 8 * (i + 1)) : b.length;
    return Uint8List.sublistView(b, from, math.min(to, b.length));
  }

  Book read() {
    final h = rec(0), hd = ByteData.sublistView(h);
    final packing = hd.getUint16(0), texts = hd.getUint16(8);
    if (hd.getUint16(12) != 0) throw const FileProblem('This Kindle book is copy-protected (DRM). It only opens in the Kindle app');
    final mobi = _ascii(h, 16, 4) == 'MOBI';
    final len = mobi ? hd.getUint32(20) : 0;
    final version = mobi ? hd.getUint32(36) : 1;
    final utf = mobi && hd.getUint32(28) == 65001;
    final extra = mobi && len >= 228 && h.length >= 244 ? hd.getUint16(242) : 0;
    final firstPic = mobi && h.length >= 112 ? hd.getUint32(108) : count;
    var title = '', author = '', cover = -1;
    if (mobi && h.length >= 92) {
      final at = hd.getUint32(84), n = hd.getUint32(88);
      if (at + n <= h.length) title = decodeText(Uint8List.sublistView(h, at, at + n), utf ? 'utf-8' : '1252');
    }
    final ex = 16 + len;
    if (mobi && _ascii(h, ex, 4) == 'EXTH') {
      var at = ex + 12;
      for (var i = hd.getUint32(ex + 8); i > 0 && at + 8 <= h.length; i--) {
        final type = hd.getUint32(at), n = hd.getUint32(at + 4);
        if (n < 8 || at + n > h.length) break;
        final v = Uint8List.sublistView(h, at + 8, at + n);
        if (type == 100) author = [author, decodeText(v, utf ? 'utf-8' : '1252')].where((s) => s.isNotEmpty).join(', ');
        if (type == 503) title = decodeText(v, utf ? 'utf-8' : '1252');
        if (type == 201 && n == 12) cover = hd.getUint32(at + 8);
        at += n;
      }
    }

    // the text
    final _Huff? huff = packing == 17480 ? _Huff([for (var i = 0; i < hd.getUint32(116); i++) rec(hd.getUint32(112) + i)]) : null;
    final all = BytesBuilder(copy: false);
    for (var i = 1; i <= texts; i++) {
      var t = rec(i);
      t = Uint8List.sublistView(t, 0, math.max(0, t.length - _trailing(t, extra)));
      all.add(switch (packing) { 1 => t, 2 => palmUnpack(t), 17480 => huff!.unpack(t), _ => throw const FormatException('compression') });
    }
    var raw = all.takeBytes();
    Uint8List? image(int n) {
      if (n < 1 || firstPic + n - 1 >= count) return null;
      final r = rec(firstPic + n - 1);
      final ok = _starts(r, [0xFF, 0xD8]) || _starts(r, [0x89, 0x50]) || _ascii(r, 0, 3) == 'GIF' || _ascii(r, 0, 2) == 'BM';
      return ok ? r : null;
    }

    final css = <String, Map<String, String>>{};
    final blocks = <Block>[];
    final toc = <TocEntry>[];
    if (version >= 8) {
      // KF8: web pages, then their style sheets
      var end = raw.length;
      final f = h.length >= 200 ? hd.getUint32(192) : 0xFFFFFFFF;
      if (f < count && _ascii(rec(f), 0, 4) == 'FDST') {
        final r = rec(f), rd = ByteData.sublistView(r), n = rd.getUint32(8);
        for (var i = 0; i < n; i++) {
          final s = rd.getUint32(12 + 8 * i), e = rd.getUint32(16 + 8 * i);
          if (i == 0) {
            end = e;
          } else if (e <= raw.length) {
            final part = utf8.decode(Uint8List.sublistView(raw, s, e), allowMalformed: true);
            if (!part.trimLeft().startsWith('<')) _parseCss(part, css);
          }
        }
      }
      final text = utf8.decode(Uint8List.sublistView(raw, 0, math.min(end, raw.length)), allowMalformed: true);
      final starts = [for (final m in RegExp(r'<html\b', caseSensitive: false).allMatches(text)) m.start];
      if (starts.isEmpty || starts.first > 2000) starts.insert(0, 0);
      for (var i = 0; i < starts.length; i++) {
        final part = _page(text.substring(starts[i], i + 1 < starts.length ? starts[i + 1] : text.length), css: css, image: (s) {
          final m = RegExp(r'kindle:embed:([0-9A-V]+)', caseSensitive: false).firstMatch(s);
          return m == null ? null : image(int.parse(m[1]!, radix: 32));
        });
        if (part.isEmpty) continue;
        if (blocks.isNotEmpty) blocks.add(PageBreak());
        blocks.addAll(part.length == 1 && part.first is Pic ? [Pic((part.first as Pic).bytes, full: true)] : part);
      }
    } else if (!mobi && !latin1.decode(raw).contains(RegExp(r'<(html|p|br|body)\b', caseSensitive: false))) {
      return _textBook(decodeText(raw))..title = title;
    } else {
      // links give byte positions: put a mark at each
      final flat = latin1.decode(raw);
      final marks = {for (final m in RegExp(r'filepos\s*=\s*"?0*(\d+)', caseSensitive: false).allMatches(flat)) int.parse(m[1]!)}.where((p) => p > 0 && p <= raw.length).toList()..sort();
      final guide = RegExp(r'<reference\b[^>]*type\s*=\s*"?toc[^>]*filepos\s*=\s*"?0*(\d+)', caseSensitive: false).firstMatch(flat);
      final out = BytesBuilder();
      var at = 0;
      for (final m in marks) {
        out.add(Uint8List.sublistView(raw, at, m));
        out.add(ascii.encode('<a id="fp$m"></a>'));
        at = m;
      }
      out.add(Uint8List.sublistView(raw, at));
      raw = out.takeBytes();
      final text = (utf ? utf8.decode(raw, allowMalformed: true) : _single(raw, false)).replaceAll(RegExp(r'<mbp:pagebreak[^>]*>', caseSensitive: false), '<hr class="pagebreak">').replaceAll(RegExp(r'</mbp:pagebreak>', caseSensitive: false), '');
      blocks.addAll(_page(text, css: css, image: (s) => image(int.tryParse(s) ?? 0)));
      if (guide != null) {
        final from = text.indexOf('id="fp${int.parse(guide[1]!)}"');
        if (from >= 0) {
          final stop = text.indexOf('class="pagebreak"', from);
          for (final m in RegExp(r'<a\b[^>]*filepos\s*=\s*"?0*(\d+)[^>]*>([\s\S]*?)</a>', caseSensitive: false).allMatches(text.substring(from, stop < 0 ? text.length : stop))) {
            final t = html.parseFragment(m[2]!).text?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
            if (t.isNotEmpty) toc.add((title: t, level: 0, target: '#fp${int.parse(m[1]!)}'));
          }
        }
      }
    }
    final front = cover >= 0 ? image(cover + 1) : null;
    return Book(title: title.trim(), author: author.trim(), blocks: [if (front != null && blocks.firstOrNull is! Pic) ...[Pic(front, full: true), PageBreak()], ...blocks], toc: toc);
  }

  static int _trailing(Uint8List t, int flags) {
    var n = 0;
    for (var f = flags >> 1; f != 0; f >>= 1) {
      if (f & 1 == 0) continue;
      var v = 0;
      final end = t.length - n;
      for (var i = math.max(0, end - 4); i < end; i++) {
        if (t[i] & 0x80 != 0) v = 0;
        v = v << 7 | t[i] & 0x7F;
      }
      n += v;
      if (n >= t.length) return t.length;
    }
    if (flags & 1 != 0 && n < t.length) n += (t[t.length - n - 1] & 3) + 1;
    return n;
  }
}

/// PalmDOC: runs of plain bytes and references to what came before.
Uint8List palmUnpack(Uint8List t) {
  var out = Uint8List(8192), n = 0;
  void put(int c) {
    if (n == out.length) out = Uint8List(n * 2)..setAll(0, out);
    out[n++] = c;
  }

  for (var i = 0; i < t.length;) {
    final c = t[i++];
    if (c >= 1 && c <= 8) {
      for (var k = 0; k < c && i < t.length; k++) {
        put(t[i++]);
      }
    } else if (c < 0x80) {
      put(c);
    } else if (c >= 0xC0) {
      put(0x20);
      put(c ^ 0x80);
    } else if (i < t.length) {
      final v = c << 8 | t[i++], back = v >> 3 & 0x7FF;
      if (back == 0 || back > n) continue;
      for (var k = 0; k < (v & 7) + 3; k++) {
        put(out[n - back]);
      }
    }
  }
  return Uint8List.sublistView(out, 0, n);
}

/// Mobipocket's second compression: codes that stand for phrases, which can
/// themselves be compressed.
class _Huff {
  _Huff(List<Uint8List> recs) {
    final h = ByteData.sublistView(recs.first);
    if (_ascii(recs.first, 0, 4) != 'HUFF') throw const FormatException('HUFF');
    final a = h.getUint32(8), c = h.getUint32(12);
    for (var i = 0; i < 256; i++) {
      final v = h.getUint32(a + 4 * i), len = v & 31;
      _quick.add((len, v & 0x80 != 0, len == 0 ? 0 : ((v >> 8) + 1 << 32 - len) - 1));
    }
    for (var i = 1; i <= 32; i++) {
      _min.add(h.getUint32(c + 8 * (i - 1)) << 32 - i);
      _max.add((h.getUint32(c + 8 * (i - 1) + 4) + 1 << 32 - i) - 1);
    }
    for (final r in recs.skip(1)) {
      final d = ByteData.sublistView(r), total = d.getUint32(8), bits = d.getUint32(12);
      final n = math.min(1 << bits, total - _words.length);
      for (var i = 0; i < n; i++) {
        final at = 16 + d.getUint16(16 + 2 * i), len = d.getUint16(at);
        _words.add(Uint8List.sublistView(r, at + 2, at + 2 + (len & 0x7FFF)));
        _plain.add(len & 0x8000 != 0);
      }
    }
  }
  final List<(int, bool, int)> _quick = [];
  final List<int> _min = [0], _max = [0];
  final List<Uint8List> _words = [];
  final List<bool> _plain = [];

  Uint8List unpack(Uint8List t, [int depth = 0]) {
    if (depth > 32) throw const FormatException('loop');
    final out = BytesBuilder();
    var left = t.length * 8, bit = 0;
    int peek() {
      var v = 0;
      final from = bit >> 3;
      for (var i = 0; i < 5; i++) {
        v = v << 8 | (from + i < t.length ? t[from + i] : 0);
      }
      return v >> 8 - (bit & 7) & 0xFFFFFFFF;
    }

    while (left > 0) {
      final code = peek();
      var (len, done, max) = _quick[code >> 24];
      if (!done) {
        if (len == 0) len = 1;
        while (len < 32 && code < _min[len]) {
          len++;
        }
        max = _max[len];
      }
      bit += len;
      left -= len;
      if (left < 0) break;
      final i = max - code >> 32 - len;
      if (i < 0 || i >= _words.length) break;
      if (!_plain[i]) {
        final w = _words[i];
        _plain[i] = true;
        _words[i] = unpack(w, depth + 1);
      }
      out.add(_words[i]);
    }
    return out.takeBytes();
  }
}
