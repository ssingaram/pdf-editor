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
      final objs = _parseObjects(pdf);
      for (final e in objs.dicts.entries) {
        final d = e.value;
        if (!d.contains('/FontFile2') && !d.contains('/FontFile3')) continue;
        final nm = RegExp(r'/FontName\s*/([^\s/\[\]<>()]+)').firstMatch(d)?.group(1);
        if (nm == null) continue;
        final ref = RegExp(r'/FontFile([23])\s+(\d+)\s+\d+\s+R').firstMatch(d);
        if (ref == null) continue;
        final num = int.parse(ref.group(2)!);
        final sd = objs.streamDicts[num], raw = objs.streams[num];
        if (sd == null || raw == null) continue;
        if (ref.group(1) == '3' && !RegExp(r'/Subtype\s*/OpenType').hasMatch(sd)) continue; // bare CFF can't be reused
        Uint8List data = raw;
        if (sd.contains('/FlateDecode')) {
          try {
            data = Uint8List.fromList(ZLibCodec().decode(raw));
          } catch (_) {
            continue;
          }
        }
        final cps = ttfCodepoints(data);
        if (cps == null || cps.isEmpty) continue;
        final name = _unescape(nm).replaceFirst(RegExp(r'^[A-Z]{6}\+'), '');
        final f = DocFont(name, data, cps);
        try {
          f.family = 'docfont${_familySeq++}';
          await ui.loadFontFromList(data, fontFamily: f.family);
        } catch (e) {
          f.family = null;
        }
        out[normFontName(nm)] = f;
      }
    } catch (e) {
      debugPrint('font extraction failed: $e');
    }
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
        final lenM = RegExp(r'/Length\s+(\d+)(?!\s+\d+\s+R)').firstMatch(dict);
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
