import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

/// A font embedded in a source PDF that can be reused for edited text.
class DocFont {
  DocFont(this.name, this.bytes, this.codepoints);
  final String name; // display name without subset prefix
  final Uint8List bytes; // TrueType / OpenType program
  final Set<int> codepoints; // characters the (subset) font contains
  String? family; // Flutter font family once loaded
  bool usable = true;

  bool covers(String text) {
    for (final r in text.runes) {
      if (r == 0x20 || r == 0x0A || r == 0x09 || r == 0xA0) continue;
      if (!codepoints.contains(r)) return false;
    }
    return true;
  }

  /// Every character, spaces included, has a glyph.
  bool coversAll(String text) {
    for (final r in text.runes) {
      if (r == 0x0A || r == 0x09) continue;
      if (!codepoints.contains(r)) return false;
    }
    return true;
  }

  /// [text] split into runs this font has (true) and lacks (false).
  List<(String, bool)> segments(String text) {
    final out = <(String, bool)>[];
    for (final r in text.runes) {
      final ch = String.fromCharCode(r);
      final own = codepoints.contains(r);
      if (out.isNotEmpty && out.last.$2 == own) {
        out[out.length - 1] = ('${out.last.$1}$ch', own);
      } else {
        out.add((ch, own));
      }
    }
    return out;
  }

  List<String> missing(String text) {
    final m = <String>{};
    for (final r in text.runes) {
      if (r == 0x20 || r == 0x0A || r == 0x09 || r == 0xA0) continue;
      if (!codepoints.contains(r)) m.add(String.fromCharCode(r));
    }
    return m.toList();
  }

  final Map<double, sf.PdfFont> _pdf = {};
  sf.PdfFont? pdfFont(double size) {
    if (!usable) return null;
    try {
      return _pdf[size] ??= sf.PdfTrueTypeFont(bytes, size);
    } catch (e) {
      debugPrint('font $name not usable for PDF output: $e');
      usable = false;
      return null;
    }
  }
}

String normFontName(String n) => n.replaceFirst(RegExp(r'^[A-Z]{6}\+'), '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

int _familySeq = 0;

/// Extracts embedded TrueType/OpenType fonts from PDF bytes (keyed by normalised name).
class PdfFontExtractor {
  static Future<Map<String, DocFont>> extract(Uint8List pdf) async {
    final out = <String, DocFont>{};
    try {
      final o = _parseObjects(pdf);
      final fontDict = RegExp(r'/Type\s*/Font\b');
      for (final e in o.dicts.entries) {
        final d = e.value;
        if (!fontDict.hasMatch(d)) continue;
        final sub = RegExp(r'/Subtype\s*/(\w+)').firstMatch(d)?.group(1);
        if (sub != 'TrueType' && sub != 'Type0') continue;
        final base = RegExp(r'/BaseFont\s*/([^\s/\[\]<>()]+)').firstMatch(d)?.group(1);
        if (base == null) continue;
        try {
          final f = sub == 'TrueType' ? _simpleFont(o, d) : _cidFont(o, d);
          if (f == null) continue;
          final (ttf, uni) = f;
          if (uni.isEmpty) continue;
          final name = _unescape(base).replaceFirst(RegExp(r'^[A-Z]{6}\+'), '');
          final rebuilt = rebuildFont(ttf, uni, name);
          if (rebuilt == null) continue;
          final df = DocFont(name, rebuilt, uni.keys.toSet());
          try {
            df.family = 'docfont${_familySeq++}';
            await ui.loadFontFromList(rebuilt, fontFamily: df.family);
          } catch (_) {
            df.family = null;
          }
          out.putIfAbsent(normFontName(base), () => df);
        } catch (err) {
          debugPrint('font $base skipped: $err');
        }
      }
    } catch (e) {
      debugPrint('font extraction failed: $e');
    }
    return out;
  }

  static int? _ref(String d, String key) {
    final m = RegExp('/$key\\s+(\\d+)\\s+\\d+\\s+R').firstMatch(d);
    return m == null ? null : int.parse(m.group(1)!);
  }

  static String? _dictOf(_Objects o, int? num) => num == null ? null : (o.dicts[num] ?? o.streamDicts[num]);

  static Uint8List? _stream(_Objects o, int? num) {
    if (num == null) return null;
    final raw = o.streams[num], sd = o.streamDicts[num];
    if (raw == null || sd == null) return null;
    final fm = RegExp(r'/Filter\s*(\[[^\]]*\]|/\w+)').firstMatch(sd);
    final filters = fm == null ? const <String>[] : RegExp(r'/(\w+)').allMatches(fm.group(1)!).map((m) => m.group(1)!).toList();
    Uint8List data = raw;
    try {
      for (final f in filters) {
        switch (f) {
          case 'FlateDecode' || 'Fl':
            data = Uint8List.fromList(ZLibCodec(raw: false).decode(data));
          case 'ASCII85Decode' || 'A85':
            data = _a85(data);
          case 'ASCIIHexDecode' || 'AHx':
            data = _ahx(data);
          default:
            return data; // image codecs etc.: leave as is
        }
      }
    } catch (_) {
      return null;
    }
    return data;
  }

  static Uint8List _a85(Uint8List b) {
    final out = BytesBuilder();
    final grp = <int>[];
    var i = 0;
    if (b.length > 1 && b[0] == 60 && b[1] == 126) i = 2; // <~
    for (; i < b.length; i++) {
      final c = b[i];
      if (c == 126) break; // ~>
      if (c <= 32) continue;
      if (c == 122 && grp.isEmpty) {
        out.add([0, 0, 0, 0]);
        continue;
      }
      grp.add(c - 33);
      if (grp.length == 5) {
        var v = 0;
        for (final g in grp) {
          v = v * 85 + g;
        }
        out.add([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
        grp.clear();
      }
    }
    if (grp.isNotEmpty) {
      final n = grp.length;
      while (grp.length < 5) {
        grp.add(84);
      }
      var v = 0;
      for (final g in grp) {
        v = v * 85 + g;
      }
      out.add([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255].sublist(0, n - 1));
    }
    return out.toBytes();
  }

  static Uint8List _ahx(Uint8List b) {
    final hex = String.fromCharCodes(b.where((c) => c > 32 && c != 62));
    final s = hex.length.isOdd ? '${hex}0' : hex;
    return Uint8List.fromList([for (var i = 0; i + 1 < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
  }

  /// Font program of a FontDescriptor (TrueType only).
  static Uint8List? _program(_Objects o, String? desc) {
    if (desc == null) return null;
    final f2 = _ref(desc, 'FontFile2');
    if (f2 != null) return _stream(o, f2);
    final f3 = _ref(desc, 'FontFile3');
    if (f3 != null && RegExp(r'/Subtype\s*/OpenType').hasMatch(o.streamDicts[f3] ?? '')) {
      final b = _stream(o, f3);
      // only TrueType-outline OpenType can be rebuilt here
      if (b != null && b.length > 4 && String.fromCharCodes(b.sublist(0, 4)) != 'OTTO') return b;
    }
    return null;
  }

  /// code -> unicode from a ToUnicode CMap stream.
  static Map<int, int> _toUnicode(Uint8List? cmap) {
    final m = <int, int>{};
    if (cmap == null) return m;
    final s = latin1.decode(cmap, allowInvalid: true);
    int? uni(String hex) {
      if (hex.length < 4) return hex.isEmpty ? null : int.parse(hex, radix: 16);
      final units = [for (var i = 0; i + 4 <= hex.length; i += 4) int.parse(hex.substring(i, i + 4), radix: 16)];
      final str = String.fromCharCodes(units);
      final runes = str.runes.toList();
      return runes.length == 1 ? runes.first : null; // skip ligatures
    }

    for (final sec in RegExp(r'beginbfchar([\s\S]*?)endbfchar').allMatches(s)) {
      for (final p in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]*)>').allMatches(sec.group(1)!)) {
        final u = uni(p.group(2)!);
        if (u != null) m[int.parse(p.group(1)!, radix: 16)] = u;
      }
    }
    for (final sec in RegExp(r'beginbfrange([\s\S]*?)endbfrange').allMatches(s)) {
      final body = sec.group(1)!;
      for (final p in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*(<([0-9A-Fa-f]*)>|\[([^\]]*)\])').allMatches(body)) {
        final a = int.parse(p.group(1)!, radix: 16), b = int.parse(p.group(2)!, radix: 16);
        if (b - a > 5000) continue;
        if (p.group(4) != null) {
          final u0 = uni(p.group(4)!);
          if (u0 == null) continue;
          for (var c = a; c <= b; c++) {
            m[c] = u0 + (c - a);
          }
        } else {
          final items = RegExp(r'<([0-9A-Fa-f]*)>').allMatches(p.group(5)!).map((x) => uni(x.group(1)!)).toList();
          for (var c = a; c <= b && c - a < items.length; c++) {
            final u = items[c - a];
            if (u != null) m[c] = u;
          }
        }
      }
    }
    return m;
  }

  static const _winAnsi80 = [
    0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
    0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178
  ];
  static int _winAnsi(int c) => c >= 0x80 && c < 0xA0 ? _winAnsi80[c - 0x80] : c;

  /// Simple TrueType font: unicode -> glyph via (ToUnicode | WinAnsi) and the font's own code cmap.
  static (Uint8List, Map<int, int>)? _simpleFont(_Objects o, String d) {
    final ttf = _program(o, _dictOf(o, _ref(d, 'FontDescriptor')));
    if (ttf == null) return null;
    final codeToGid = _codeCmap(ttf);
    if (codeToGid.isEmpty) return null;
    final tu = _toUnicode(_stream(o, _ref(d, 'ToUnicode')));
    final uni = <int, int>{};
    for (final e in codeToGid.entries) {
      final u = tu[e.key] ?? (e.key >= 0x20 ? _winAnsi(e.key) : 0);
      if (u > 0 && e.value != 0) uni.putIfAbsent(u, () => e.value);
    }
    return (ttf, uni);
  }

  /// Type0 / CIDFontType2: unicode -> glyph via ToUnicode (CID) and CIDToGIDMap.
  static (Uint8List, Map<int, int>)? _cidFont(_Objects o, String d) {
    final dm = RegExp(r'/DescendantFonts\s*\[\s*(\d+)\s+\d+\s+R').firstMatch(d);
    String? cid;
    if (dm != null) {
      cid = _dictOf(o, int.parse(dm.group(1)!));
    } else {
      final arr = _ref(d, 'DescendantFonts');
      final a = _dictOf(o, arr);
      final inner = a == null ? null : RegExp(r'(\d+)\s+\d+\s+R').firstMatch(a);
      cid = inner == null ? null : _dictOf(o, int.parse(inner.group(1)!));
    }
    if (cid == null || !RegExp(r'/Subtype\s*/CIDFontType2').hasMatch(cid)) return null;
    final ttf = _program(o, _dictOf(o, _ref(cid, 'FontDescriptor')));
    if (ttf == null) return null;
    final tu = _toUnicode(_stream(o, _ref(d, 'ToUnicode')));
    if (tu.isEmpty) return null;
    Uint8List? map;
    final mref = _ref(cid, 'CIDToGIDMap');
    if (mref != null) map = _stream(o, mref);
    final uni = <int, int>{};
    for (final e in tu.entries) {
      var gid = e.key;
      if (map != null) {
        if (e.key * 2 + 1 >= map.length) continue;
        gid = (map[e.key * 2] << 8) | map[e.key * 2 + 1];
      }
      if (gid != 0) uni.putIfAbsent(e.value, () => gid);
    }
    return (ttf, uni);
  }

  /// code -> glyph from the font's own cmap ((3,0) symbol or (1,0) Mac Roman), for simple fonts.
  static Map<int, int> _codeCmap(Uint8List b) {
    final out = <int, int>{};
    try {
      final t = _tables(b);
      final cm = t['cmap'];
      if (cm == null) return out;
      final bd = ByteData.sublistView(cm);
      final n = bd.getUint16(2);
      int? sym, mac;
      for (var j = 0; j < n; j++) {
        final r = 4 + 8 * j, pid = bd.getUint16(r), eid = bd.getUint16(r + 2), off = bd.getUint32(r + 4);
        if (pid == 3 && eid == 0) sym ??= off;
        if (pid == 1 && eid == 0) mac ??= off;
        if (pid == 3 && eid == 1) sym ??= off;
      }
      final off = sym ?? mac;
      if (off == null) return out;
      final fmt = bd.getUint16(off);
      if (fmt == 0) {
        for (var c = 0; c < 256; c++) {
          final g = cm[off + 6 + c];
          if (g != 0) out[c] = g;
        }
      } else if (fmt == 4) {
        final seg = bd.getUint16(off + 6) ~/ 2;
        final ends = off + 14, starts = ends + seg * 2 + 2, deltas = starts + seg * 2, ranges = deltas + seg * 2;
        for (var i = 0; i < seg; i++) {
          final e = bd.getUint16(ends + 2 * i), s0 = bd.getUint16(starts + 2 * i), delta = bd.getInt16(deltas + 2 * i), ro = bd.getUint16(ranges + 2 * i);
          for (var c = s0; c <= e && c != 0xFFFF; c++) {
            int g;
            if (ro == 0) {
              g = (c + delta) & 0xFFFF;
            } else {
              final gp = ranges + 2 * i + ro + 2 * (c - s0);
              if (gp + 1 >= cm.length) continue;
              g = bd.getUint16(gp);
              if (g != 0) g = (g + delta) & 0xFFFF;
            }
            if (g != 0) out[c >= 0xF000 && c <= 0xF0FF ? c - 0xF000 : c] = g;
          }
        }
      } else if (fmt == 6) {
        final first = bd.getUint16(off + 6), count = bd.getUint16(off + 8);
        for (var i = 0; i < count; i++) {
          final g = bd.getUint16(off + 10 + 2 * i), c = first + i;
          if (g != 0) out[c >= 0xF000 && c <= 0xF0FF ? c - 0xF000 : c] = g;
        }
      }
    } catch (_) {}
    return out;
  }

  static Map<String, Uint8List> _tables(Uint8List b) {
    final bd = ByteData.sublistView(b);
    final n = bd.getUint16(4), t = <String, Uint8List>{};
    for (var i = 0; i < n; i++) {
      final r = 12 + 16 * i;
      final tag = String.fromCharCodes(b.sublist(r, r + 4));
      final off = bd.getUint32(r + 8), len = bd.getUint32(r + 12);
      if (off + len <= b.length) t[tag] = Uint8List.sublistView(b, off, off + len);
    }
    return t;
  }

  /// Rebuild a TrueType font with a Unicode cmap (and the tables PDF subsets often lack)
  /// so that Flutter and Syncfusion can use it.
  static Uint8List? rebuildFont(Uint8List ttf, Map<int, int> uniToGid, String name) {
    try {
      final t = Map<String, Uint8List>.of(_tables(ttf));
      for (final need in ['glyf', 'loca', 'head', 'hhea', 'hmtx', 'maxp']) {
        if (!t.containsKey(need)) return null;
      }
      final map = Map<int, int>.of(uniToGid)..removeWhere((u, g) => u > 0xFFFF || u < 0x20);
      // make sure there is a space glyph: use an empty glyph if the subset has none
      if (!map.containsKey(0x20)) {
        final head = ByteData.sublistView(t['head']!), longLoca = head.getInt16(50) == 1;
        final loca = ByteData.sublistView(t['loca']!), numGlyphs = ByteData.sublistView(t['maxp']!).getUint16(4);
        for (var g = 1; g < numGlyphs; g++) {
          final a = longLoca ? loca.getUint32(g * 4) : loca.getUint16(g * 2) * 2;
          final b = longLoca ? loca.getUint32(g * 4 + 4) : loca.getUint16(g * 2 + 2) * 2;
          if (a == b) {
            map[0x20] = g;
            break;
          }
        }
      }
      if (map.isEmpty) return null;
      t['cmap'] = _cmap4(map);
      t['post'] ??= _post();
      t['name'] = _name(name);
      t['OS/2'] ??= _os2(t, map, name);
      return _assemble(t);
    } catch (e) {
      debugPrint('rebuild $name failed: $e');
      return null;
    }
  }

  static Uint8List _cmap4(Map<int, int> map) {
    final codes = map.keys.toList()..sort();
    // one segment per run of consecutive codes with consecutive glyphs
    final segs = <List<int>>[]; // start, end, delta
    for (final c in codes) {
      final g = map[c]!;
      if (segs.isNotEmpty && segs.last[1] == c - 1 && ((segs.last[1] + segs.last[2]) & 0xFFFF) + 1 == g) {
        segs.last[1] = c;
      } else {
        segs.add([c, c, (g - c) & 0xFFFF]);
      }
    }
    segs.add([0xFFFF, 0xFFFF, 1]);
    final n = segs.length, len = 16 + 8 * n;
    final b = ByteData(12 + len);
    b.setUint16(0, 0);
    b.setUint16(2, 1);
    b.setUint16(4, 3);
    b.setUint16(6, 1);
    b.setUint32(8, 12);
    var o = 12;
    b.setUint16(o, 4);
    b.setUint16(o + 2, len);
    b.setUint16(o + 4, 0);
    b.setUint16(o + 6, n * 2);
    var p2 = 1, e = 0;
    while (p2 * 2 <= n) {
      p2 *= 2;
      e++;
    }
    b.setUint16(o + 8, p2 * 2);
    b.setUint16(o + 10, e);
    b.setUint16(o + 12, n * 2 - p2 * 2);
    o += 14;
    for (var i = 0; i < n; i++) {
      b.setUint16(o + 2 * i, segs[i][1]);
    }
    o += 2 * n + 2;
    for (var i = 0; i < n; i++) {
      b.setUint16(o + 2 * i, segs[i][0]);
    }
    o += 2 * n;
    for (var i = 0; i < n; i++) {
      b.setUint16(o + 2 * i, segs[i][2]);
    }
    // idRangeOffset all zero
    return b.buffer.asUint8List();
  }

  static Uint8List _post() {
    final b = ByteData(32);
    b.setUint32(0, 0x00030000);
    b.setInt16(8, -100);
    b.setInt16(10, 50);
    return b.buffer.asUint8List();
  }

  static Uint8List _name(String name) {
    final clean = name.replaceAll(RegExp(r'[^A-Za-z0-9\-]'), '');
    final strs = {1: clean, 2: 'Regular', 4: clean, 6: clean};
    final data = BytesBuilder();
    final recs = <List<int>>[];
    for (final e in strs.entries) {
      final u = <int>[];
      for (final c in e.value.codeUnits) {
        u
          ..add(c >> 8)
          ..add(c & 0xFF);
      }
      recs.add([e.key, data.length, u.length]);
      data.add(u);
    }
    final b = ByteData(6 + 12 * recs.length);
    b.setUint16(0, 0);
    b.setUint16(2, recs.length);
    b.setUint16(4, 6 + 12 * recs.length);
    for (var i = 0; i < recs.length; i++) {
      final r = 6 + 12 * i;
      b.setUint16(r, 3);
      b.setUint16(r + 2, 1);
      b.setUint16(r + 4, 0x409);
      b.setUint16(r + 6, recs[i][0]);
      b.setUint16(r + 8, recs[i][2]);
      b.setUint16(r + 10, recs[i][1]);
    }
    return Uint8List.fromList([...b.buffer.asUint8List(), ...data.toBytes()]);
  }

  static Uint8List _os2(Map<String, Uint8List> t, Map<int, int> map, String name) {
    final hhea = ByteData.sublistView(t['hhea']!);
    final asc = hhea.getInt16(4), desc = hhea.getInt16(6), gap = hhea.getInt16(8);
    final bold = RegExp(r'bold|black|heavy', caseSensitive: false).hasMatch(name);
    final italic = RegExp(r'italic|oblique', caseSensitive: false).hasMatch(name);
    final codes = map.keys.toList()..sort();
    final b = ByteData(96);
    b.setUint16(0, 4);
    b.setInt16(2, 500);
    b.setUint16(4, bold ? 700 : 400);
    b.setUint16(6, 5);
    b.setUint32(42, 1); // ulUnicodeRange1: Basic Latin
    b.setUint8(58, 0x4E);
    b.setUint8(59, 0x4F);
    b.setUint8(60, 0x4E);
    b.setUint8(61, 0x45);
    b.setUint16(62, (italic ? 0x01 : 0) | (bold ? 0x20 : 0) | (!bold && !italic ? 0x40 : 0));
    b.setUint16(64, codes.first);
    b.setUint16(66, codes.last);
    b.setInt16(68, asc);
    b.setInt16(70, desc);
    b.setInt16(72, gap);
    b.setUint16(74, asc);
    b.setUint16(76, -desc);
    b.setUint32(78, 1);
    b.setInt16(86, (asc * .5).round());
    b.setInt16(88, (asc * .7).round());
    b.setUint16(92, 0x20);
    b.setUint16(94, 1);
    return b.buffer.asUint8List();
  }

  static Uint8List _assemble(Map<String, Uint8List> t) {
    final tags = t.keys.toList()..sort();
    final n = tags.length;
    var p2 = 1, e = 0;
    while (p2 * 2 <= n) {
      p2 *= 2;
      e++;
    }
    final headerLen = 12 + 16 * n;
    var off = headerLen;
    final offsets = <int>[];
    for (final tag in tags) {
      offsets.add(off);
      off += (t[tag]!.length + 3) & ~3;
    }
    final out = Uint8List(off);
    final bd = ByteData.sublistView(out);
    bd.setUint32(0, 0x00010000);
    bd.setUint16(4, n);
    bd.setUint16(6, p2 * 16);
    bd.setUint16(8, e);
    bd.setUint16(10, n * 16 - p2 * 16);
    for (var i = 0; i < n; i++) {
      final data = t[tags[i]]!;
      out.setRange(offsets[i], offsets[i] + data.length, data);
      var sum = 0;
      for (var k = 0; k < data.length; k += 4) {
        var v = 0;
        for (var j = 0; j < 4; j++) {
          v = (v << 8) | (k + j < data.length ? data[k + j] : 0);
        }
        sum = (sum + v) & 0xFFFFFFFF;
      }
      final r = 12 + 16 * i;
      for (var j = 0; j < 4; j++) {
        out[r + j] = tags[i].codeUnitAt(j);
      }
      bd.setUint32(r + 4, sum);
      bd.setUint32(r + 8, offsets[i]);
      bd.setUint32(r + 12, data.length);
    }
    final hi = tags.indexOf('head');
    if (hi >= 0) bd.setUint32(offsets[hi] + 8, 0); // checkSumAdjustment not recomputed
    return out;
  }

  static String _unescape(String n) => n.replaceAllMapped(RegExp(r'#([0-9A-Fa-f]{2})'), (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)));

  static _Objects _parseObjects(Uint8List b) {
    final text = latin1.decode(b, allowInvalid: true);
    final o = _Objects();
    final re = RegExp(r'(\d+)\s+(\d+)\s+obj\b');
    for (final m in re.allMatches(text)) {
      final num = int.parse(m.group(1)!);
      final start = m.end;
      var end = text.indexOf('endobj', start);
      if (end < 0) end = text.length;
      final si = text.indexOf('stream', start);
      if (si >= 0 && si < end && !text.startsWith('endstream', si - 3)) {
        final dict = text.substring(start, si);
        var ds = si + 6;
        if (ds < text.length && text.codeUnitAt(ds) == 13) ds++;
        if (ds < text.length && text.codeUnitAt(ds) == 10) ds++;
        final lenM = RegExp(r'/Length\s+(\d+)\b(?!\s+\d+\s+R)').firstMatch(dict);
        int de;
        if (lenM != null && ds + int.parse(lenM.group(1)!) <= b.length) {
          de = ds + int.parse(lenM.group(1)!);
        } else {
          de = text.indexOf('endstream', ds);
          if (de < 0) continue;
          while (de > ds && (text.codeUnitAt(de - 1) == 10 || text.codeUnitAt(de - 1) == 13)) {
            de--;
          }
        }
        o.streamDicts[num] = dict;
        o.streams[num] = Uint8List.sublistView(b, ds, de);
        if (RegExp(r'/Type\s*/ObjStm').hasMatch(dict)) _readObjStm(o, dict, o.streams[num]!);
      } else {
        o.dicts[num] = text.substring(start, end);
      }
    }
    return o;
  }

  static void _readObjStm(_Objects o, String dict, Uint8List raw) {
    try {
      final data = dict.contains('/FlateDecode') ? ZLibCodec().decode(raw) : raw;
      final s = latin1.decode(data, allowInvalid: true);
      final n = int.parse(RegExp(r'/N\s+(\d+)').firstMatch(dict)!.group(1)!);
      final first = int.parse(RegExp(r'/First\s+(\d+)').firstMatch(dict)!.group(1)!);
      final head = s.substring(0, first).trim().split(RegExp(r'\s+')).map(int.parse).toList();
      for (var i = 0; i < n && i * 2 + 1 < head.length; i++) {
        final num = head[i * 2], off = first + head[i * 2 + 1];
        final end = i + 1 < n && (i + 1) * 2 + 1 < head.length ? first + head[(i + 1) * 2 + 1] : s.length;
        o.dicts.putIfAbsent(num, () => s.substring(off, end));
      }
    } catch (_) {}
  }

  /// Unicode code points with a real glyph in a TrueType/OpenType font (cmap 3/1, 3/10 or 0/x).
  static Set<int>? ttfCodepoints(Uint8List b) {
    try {
      final bd = ByteData.sublistView(b);
      final numTables = bd.getUint16(4);
      int? cmap;
      for (var i = 0; i < numTables; i++) {
        final rec = 12 + 16 * i;
        if (String.fromCharCodes(b.sublist(rec, rec + 4)) == 'cmap') cmap = bd.getUint32(rec + 8);
      }
      if (cmap == null) return null;
      final n = bd.getUint16(cmap + 2);
      int? off4, off12;
      for (var j = 0; j < n; j++) {
        final r = cmap + 4 + 8 * j, pid = bd.getUint16(r), eid = bd.getUint16(r + 2), off = cmap + bd.getUint32(r + 4);
        final fmt = bd.getUint16(off);
        final unicode = pid == 0 || (pid == 3 && (eid == 1 || eid == 10));
        if (!unicode) continue;
        if (fmt == 12) off12 ??= off;
        if (fmt == 4) off4 ??= off;
      }
      final set = <int>{};
      if (off12 != null) {
        final groups = bd.getUint32(off12 + 12);
        for (var g = 0; g < groups; g++) {
          final p = off12 + 16 + 12 * g, s = bd.getUint32(p), e = bd.getUint32(p + 4), gid = bd.getUint32(p + 8);
          for (var c = s; c <= e && c - s < 70000; c++) {
            if (gid + (c - s) != 0) set.add(c);
          }
        }
        return set;
      }
      if (off4 != null) {
        final segX2 = bd.getUint16(off4 + 6), seg = segX2 ~/ 2;
        final ends = off4 + 14, starts = ends + segX2 + 2, deltas = starts + segX2, ranges = deltas + segX2;
        for (var i = 0; i < seg; i++) {
          final e = bd.getUint16(ends + 2 * i), s = bd.getUint16(starts + 2 * i), delta = bd.getInt16(deltas + 2 * i), ro = bd.getUint16(ranges + 2 * i);
          for (var c = s; c <= e && c != 0xFFFF; c++) {
            int gid;
            if (ro == 0) {
              gid = (c + delta) & 0xFFFF;
            } else {
              final gp = ranges + 2 * i + ro + 2 * (c - s);
              if (gp + 1 >= b.length) continue;
              gid = bd.getUint16(gp);
              if (gid != 0) gid = (gid + delta) & 0xFFFF;
            }
            if (gid != 0) set.add(c);
          }
        }
        return set;
      }
    } catch (_) {}
    return null;
  }
}

class _Objects {
  final Map<int, String> dicts = {};
  final Map<int, String> streamDicts = {};
  final Map<int, Uint8List> streams = {};
}

/// Fonts installed on this device, found by the name a PDF uses for them
/// (PostScript or full name, e.g. "SegoeUI-Bold", "Arial-BoldMT").
class SystemFonts {
  static Future<Map<String, String>>? _index;
  static final Map<String, DocFont?> _loaded = {};

  static List<String> _dirs() {
    final env = Platform.environment, home = env['HOME'] ?? env['USERPROFILE'];
    if (Platform.isWindows) {
      return ['${env['WINDIR'] ?? r'C:\Windows'}\\Fonts', if (env['LOCALAPPDATA'] != null) '${env['LOCALAPPDATA']}\\Microsoft\\Windows\\Fonts'];
    }
    if (Platform.isMacOS) return ['/System/Library/Fonts', '/Library/Fonts', if (home != null) '$home/Library/Fonts'];
    if (Platform.isAndroid) return ['/system/fonts', '/product/fonts'];
    return ['/usr/share/fonts', '/usr/local/share/fonts', if (home != null) '$home/.fonts', if (home != null) '$home/.local/share/fonts'];
  }

  static Map<String, String> scan(List<String> dirs) {
    final out = <String, String>{};
    for (final d in dirs) {
      final dir = Directory(d);
      if (!dir.existsSync()) continue;
      try {
        for (final f in dir.listSync(recursive: true, followLinks: false)) {
          if (f is! File || !RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(f.path)) continue;
          for (final n in fontNames(f.path)) {
            out.putIfAbsent(normFontName(n), () => f.path);
          }
        }
      } catch (_) {}
    }
    return out;
  }

  /// Full (ID 4) and PostScript (ID 6) names from a font file's name table.
  static List<String> fontNames(String path) {
    final names = <String>[];
    RandomAccessFile? raf;
    try {
      raf = File(path).openSync();
      final head = raf.readSync(12);
      if (head.length < 12) return names;
      final hb = ByteData.sublistView(head);
      if (hb.getUint32(0) == 0x74746366) return names; // collection
      final n = hb.getUint16(4);
      final dir = raf.readSync(16 * n), db = ByteData.sublistView(dir);
      for (var i = 0; i < n; i++) {
        if (String.fromCharCodes(dir.sublist(16 * i, 16 * i + 4)) != 'name') continue;
        raf.setPositionSync(db.getUint32(16 * i + 8));
        final t = raf.readSync(db.getUint32(16 * i + 12)), tb = ByteData.sublistView(t);
        final count = tb.getUint16(2), so = tb.getUint16(4);
        for (var r = 0; r < count; r++) {
          final p = 6 + 12 * r;
          final pid = tb.getUint16(p), id = tb.getUint16(p + 6), len = tb.getUint16(p + 8), off = so + tb.getUint16(p + 10);
          if ((id != 4 && id != 6) || off + len > t.length) continue;
          final bytes = t.sublist(off, off + len);
          if (pid == 0 || pid == 3) {
            final cs = <int>[];
            for (var k = 0; k + 1 < bytes.length; k += 2) {
              cs.add(bytes[k] << 8 | bytes[k + 1]);
            }
            names.add(String.fromCharCodes(cs));
          } else if (pid == 1) {
            names.add(latin1.decode(bytes, allowInvalid: true));
          }
        }
      }
    } catch (_) {
    } finally {
      raf?.closeSync();
    }
    return names;
  }

  /// Start listing the installed fonts in the background (the first look-up is then instant).
  static void prewarm() {
    if (kIsWeb) return;
    _index ??= compute(scan, _dirs());
  }

  static Future<DocFont?> find(String pdfFontName) async {
    if (kIsWeb) return null;
    final n = normFontName(pdfFontName);
    if (n.isEmpty) return null;
    final idx = await (_index ??= compute(scan, _dirs()));
    final path = idx[n] ?? idx[n.replaceFirst(RegExp(r'(mt|ps)$'), '')];
    if (path == null) return null;
    if (_loaded.containsKey(path)) return _loaded[path];
    DocFont? df;
    try {
      final bytes = await File(path).readAsBytes();
      df = DocFont(pdfFontName.replaceFirst(RegExp(r'^[A-Z]{6}\+'), ''), bytes, PdfFontExtractor.ttfCodepoints(bytes) ?? <int>{});
      try {
        df.family = 'sysfont${_familySeq++}';
        await ui.loadFontFromList(bytes, fontFamily: df.family);
      } catch (_) {
        df.family = null;
      }
    } catch (_) {}
    return _loaded[path] = df;
  }
}

// ---------- pictures placed on PDF pages ----------

class _Nm {
  const _Nm(this.n);
  final String n;
}

class _Rf {
  const _Rf(this.n);
  final int n;
}

class _Op {
  const _Op(this.op);
  final String op;
}

/// Minimal PDF object / content-stream tokenizer.
class _Px {
  _Px(this.s);
  final String s;
  int i = 0;

  static bool _delim(int c) => c <= 32 || '()<>[]{}/%'.codeUnits.contains(c);

  void ws() {
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 37) {
        while (i < s.length && s.codeUnitAt(i) != 10 && s.codeUnitAt(i) != 13) {
          i++;
        }
      } else if (c <= 32) {
        i++;
      } else {
        break;
      }
    }
  }

  bool get done {
    ws();
    return i >= s.length;
  }

  dynamic value() {
    ws();
    if (i >= s.length) return null;
    final c = s.codeUnitAt(i);
    if (s.startsWith('<<', i)) {
      i += 2;
      final m = <String, dynamic>{};
      while (true) {
        ws();
        if (i >= s.length) break;
        if (s.startsWith('>>', i)) {
          i += 2;
          break;
        }
        final k = value();
        if (k is! _Nm) break;
        m[k.n] = value();
      }
      return m;
    }
    if (c == 91) {
      i++;
      final l = <dynamic>[];
      while (true) {
        ws();
        if (i >= s.length) break;
        if (s.codeUnitAt(i) == 93) {
          i++;
          break;
        }
        final st = i;
        l.add(value());
        if (i == st) i++;
      }
      return l;
    }
    if (c == 47) {
      final st = ++i;
      while (i < s.length && !_delim(s.codeUnitAt(i))) {
        i++;
      }
      return _Nm(s.substring(st, i));
    }
    if (c == 40) {
      var depth = 0;
      while (i < s.length) {
        final ch = s.codeUnitAt(i);
        if (ch == 92) {
          i += 2;
          continue;
        }
        if (ch == 40) depth++;
        if (ch == 41 && --depth == 0) {
          i++;
          break;
        }
        i++;
      }
      return '';
    }
    if (c == 60) {
      final e = s.indexOf('>', i);
      i = e < 0 ? s.length : e + 1;
      return '';
    }
    if (c == 93 || c == 62 || c == 41 || c == 123 || c == 125) {
      i++;
      return null;
    }
    final st = i;
    while (i < s.length && !_delim(s.codeUnitAt(i))) {
      i++;
    }
    final tok = s.substring(st, i);
    final n = num.tryParse(tok);
    if (n != null) {
      if (n is int) {
        final save = i;
        ws();
        final s2 = i;
        while (i < s.length && !_delim(s.codeUnitAt(i))) {
          i++;
        }
        if (int.tryParse(s.substring(s2, i)) != null) {
          ws();
          if (i < s.length && s.codeUnitAt(i) == 82 && (i + 1 >= s.length || _delim(s.codeUnitAt(i + 1)))) {
            i++;
            return _Rf(n);
          }
        }
        i = save;
      }
      return n.toDouble();
    }
    if (tok == 'true') return true;
    if (tok == 'false') return false;
    if (tok == 'null') return null;
    return _Op(tok);
  }
}

typedef _M = List<double>;
_M _mul(_M m, _M n) => [
      m[0] * n[0] + m[1] * n[2],
      m[0] * n[1] + m[1] * n[3],
      m[2] * n[0] + m[3] * n[2],
      m[2] * n[1] + m[3] * n[3],
      m[4] * n[0] + m[5] * n[2] + n[4],
      m[4] * n[1] + m[5] * n[3] + n[5],
    ];

/// Where pictures are drawn on each page of a PDF.
class PdfImageFinder {
  /// page index -> [left, top, right, bottom] in unrotated page points (top-left origin).
  static Map<int, List<List<double>>> findAll(Uint8List pdf) => _scan(pdf, false);

  /// Vertical lines drawn on each page (box and table borders): [x, top, x, bottom].
  static Map<int, List<List<double>>> findEdges(Uint8List pdf) => _scan(pdf, true);

  static Map<int, List<List<double>>> _scan(Uint8List pdf, bool edges) {
    final out = <int, List<List<double>>>{};
    try {
      final o = PdfFontExtractor._parseObjects(pdf);
      final cache = <int, dynamic>{};
      dynamic obj(int n) => cache.putIfAbsent(n, () {
            final body = o.dicts[n] ?? o.streamDicts[n];
            return body == null ? null : _Px(body).value();
          });
      dynamic res(dynamic v) {
        for (var k = 0; k < 8 && v is _Rf; k++) {
          v = obj(v.n);
        }
        return v;
      }

      final text = latin1.decode(pdf, allowInvalid: true);
      final roots = RegExp(r'/Root\s+(\d+)\s+\d+\s+R').allMatches(text).toList();
      if (roots.isEmpty) return out;
      final root = res(_Rf(int.parse(roots.last.group(1)!)));
      if (root is! Map) return out;
      final pages = <(int, Map, dynamic, dynamic)>[]; // (obj, dict, resources, box)
      void walk(dynamic node, dynamic inhRes, dynamic inhBox, int num, int depth) {
        final d = res(node);
        if (d is! Map || depth > 40) return;
        final r = d['Resources'] ?? inhRes, box = d['CropBox'] ?? d['MediaBox'] ?? inhBox;
        final kids = res(d['Kids']);
        if (kids is List) {
          for (final k in kids) {
            walk(k, r, box, k is _Rf ? k.n : -1, depth + 1);
          }
        } else {
          pages.add((num, d, r, box));
        }
      }

      final pr = root['Pages'];
      walk(pr, null, null, pr is _Rf ? pr.n : -1, 0);
      for (var pi = 0; pi < pages.length; pi++) {
        final (_, d, r, boxV) = pages[pi];
        final box = res(boxV);
        if (box is! List || box.length < 4) continue;
        final bx = [for (final v in box) (res(v) as num).toDouble()];
        final left = math.min(bx[0], bx[2]), top = math.max(bx[1], bx[3]);
        final rects = <List<double>>[];
        final contents = res(d['Contents']);
        final streams = <int>[
          if (d['Contents'] is _Rf && contents is! List) (d['Contents'] as _Rf).n,
          if (contents is List)
            for (final c in contents)
              if (c is _Rf) c.n,
        ];
        void run(String content, dynamic resources, _M ctm0, int depth) {
          final rs = res(resources);
          final xo = rs is Map ? res(rs['XObject']) : null;
          var ctm = ctm0;
          final stack = <_M>[];
          final ops = <dynamic>[];
          final p = _Px(content);
          final path = <(ui.Offset, ui.Offset)>[];
          ui.Offset? cur;
          ui.Offset tr(double x, double y) => ui.Offset(ctm[0] * x + ctm[2] * y + ctm[4], ctm[1] * x + ctm[3] * y + ctm[5]);
          double n(int k) {
            final x = ops.length > k ? ops[ops.length - 1 - k] : 0;
            return x is num ? x.toDouble() : 0.0;
          }
          void addUnit(_M m) {
            final xs = <double>[], ys = <double>[];
            for (final (u, v) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)]) {
              xs.add(m[0] * u + m[2] * v + m[4]);
              ys.add(m[1] * u + m[3] * v + m[5]);
            }
            rects.add([xs.reduce(math.min) - left, top - ys.reduce(math.max), xs.reduce(math.max) - left, top - ys.reduce(math.min)]);
          }

          while (!p.done) {
            final st = p.i;
            final v = p.value();
            if (p.i == st) {
              p.i++;
              continue;
            }
            if (v is! _Op) {
              ops.add(v);
              continue;
            }
            switch (v.op) {
              case 'q':
                stack.add(ctm);
              case 'Q':
                if (stack.isNotEmpty) ctm = stack.removeLast();
              case 'cm':
                if (ops.length >= 6) {
                  final m = [for (final x in ops.sublist(ops.length - 6)) x is num ? x.toDouble() : 0.0];
                  ctm = _mul(m, ctm);
                }
              case 'BI':
                final id = content.indexOf(RegExp(r'\sID\s'), p.i);
                final ei = id < 0 ? -1 : content.indexOf(RegExp(r'\sEI(\s|$)'), id + 4);
                p.i = ei < 0 ? content.length : ei + 3;
                if (!edges) addUnit(ctm);
              case 'm' when edges:
                cur = tr(n(1), n(0));
              case 'l' when edges:
                final q = tr(n(1), n(0));
                final c0 = cur;
                if (c0 != null) path.add((c0, q));
                cur = q;
              case 're' when edges:
                final x = n(3), y = n(2), w = n(1), h = n(0);
                final c = [tr(x, y), tr(x + w, y), tr(x + w, y + h), tr(x, y + h)];
                for (var k = 0; k < 4; k++) {
                  path.add((c[k], c[(k + 1) % 4]));
                }
              case 'S' || 's' || 'f' || 'F' || 'f*' || 'B' || 'B*' || 'b' || 'b*' when edges:
                for (final (a, b) in path) {
                  if ((a.dx - b.dx).abs() < .6 && (a.dy - b.dy).abs() > 4) {
                    final x = (a.dx + b.dx) / 2 - left;
                    rects.add([x, top - math.max(a.dy, b.dy), x, top - math.min(a.dy, b.dy)]);
                  }
                }
                path.clear();
                cur = null;
              case 'n' when edges:
                path.clear();
                cur = null;
              case 'Do':
                final nm = ops.isNotEmpty ? ops.last : null;
                if (nm is _Nm && xo is Map) {
                  final ref = xo[nm.n];
                  if (ref is _Rf) {
                    final sd = res(ref);
                    if (sd is Map) {
                      final sub = sd['Subtype'];
                      if (sub is _Nm && sub.n == 'Image') {
                        if (!edges) addUnit(ctm);
                      } else if (sub is _Nm && sub.n == 'Form' && depth < 4) {
                        final fm = res(sd['Matrix']);
                        final m = fm is List && fm.length == 6 ? [for (final x in fm) (res(x) as num).toDouble()] : <double>[1, 0, 0, 1, 0, 0];
                        final body = PdfFontExtractor._stream(o, ref.n);
                        if (body != null) run(latin1.decode(body, allowInvalid: true), sd['Resources'] ?? resources, _mul(m, ctm), depth + 1);
                      }
                    }
                  }
                }
            }
            ops.clear();
          }
        }

        final buf = StringBuffer();
        for (final sn in streams) {
          final b = PdfFontExtractor._stream(o, sn);
          if (b != null) buf..write(latin1.decode(b, allowInvalid: true))..write('\n');
        }
        run(buf.toString(), r, [1, 0, 0, 1, 0, 0], 0);
        if (rects.isNotEmpty) out[pi] = rects;
      }
    } catch (e) {
      debugPrint('image scan failed: $e');
    }
    return out;
  }
}
