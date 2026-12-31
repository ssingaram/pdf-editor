import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
// the text stretch setting has no public name
// ignore: implementation_imports
import 'package:syncfusion_flutter_pdf/src/pdf/implementation/graphics/fonts/pdf_string_format.dart' show PdfStringFormatHelper;

import 'edit_text.dart';
import 'fonts.dart';
import 'ocr.dart';
import 'page_view.dart' show lineBaselines, textBgRect, textSize;
import 'state.dart';

sf.PdfColor _c(Color c) => sf.PdfColor((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());

const _rots = [px.PdfPageRotation.none, px.PdfPageRotation.clockwise90, px.PdfPageRotation.clockwise180, px.PdfPageRotation.clockwise270];

sf.PdfFont pdfFont(Annot a) {
  final f = a.font == 'doc' ? a.fam : a.font;
  final fam = f == 'serif'
      ? sf.PdfFontFamily.timesRoman
      : f == 'mono'
          ? sf.PdfFontFamily.courier
          : sf.PdfFontFamily.helvetica;
  final styles = <sf.PdfFontStyle>[if (a.bold) sf.PdfFontStyle.bold, if (a.italic) sf.PdfFontStyle.italic];
  if (styles.isEmpty) return sf.PdfStandardFont(fam, a.size);
  if (styles.length == 1) return sf.PdfStandardFont(fam, a.size, style: styles.first);
  return sf.PdfStandardFont(fam, a.size, multiStyle: styles);
}

/// Distance from the top of a line to the baseline, as the PDF writer places the standard fonts.
double stdBaseline(Annot a) {
  final f = a.font == 'doc' ? a.fam : a.font;
  final v = f == 'serif'
      ? (a.bold ? (a.italic ? 921 : 935) : (a.italic ? 883 : 898))
      : f == 'mono'
          ? (a.bold ? 801 : 805)
          : (a.bold ? 962 : 931);
  return v / 1000 * a.size;
}

/// Fill (and optionally flatten) form fields of one source with the edited values.
void _applyForms(sf.PdfDocument d, int src, EditorState s, bool flatten) {
  final fields = d.form.fields;
  for (var i = 0; i < fields.count; i++) {
    final f = fields[i];
    final key = '$src|${f.name}';
    if (!s.dirty.contains(key)) continue;
    final v = s.forms[key];
    try {
      if (f is sf.PdfTextBoxField) {
        f.text = (v ?? '').toString();
      } else if (f is sf.PdfCheckBoxField) {
        f.isChecked = v == true;
      } else if (f is sf.PdfComboBoxField) {
        if (v is int && v >= 0) f.selectedIndex = v;
      } else if (f is sf.PdfRadioButtonListField) {
        if (v is int && v >= 0) f.selectedIndex = v;
      }
    } catch (_) {}
  }
  if (flatten && fields.count > 0) d.form.flattenAllFields();
}

/// Invisible text from OCR, so scanned pages become searchable and selectable.
void _drawOcrLayer(sf.PdfPage page, PageItem p, EditorState s) {
  if (p.src < 0) return;
  final o = s.ocr[EditorState.key(p)];
  if (o == null || !o.searchable) return;
  final g = page.graphics;
  g.save();
  g.setTransparency(0);
  final brush = sf.PdfSolidBrush(sf.PdfColor(0, 0, 0));
  for (final l in o.lines) {
    final words = l.words.isNotEmpty ? l.words : [OcrWord(l.text, l.box)];
    for (final w in words) {
      final t = w.text.trim();
      if (t.isEmpty || w.box.height <= 0) continue;
      final size = (w.box.height * .85).clamp(2.0, 300.0);
      final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, size);
      double width;
      try {
        width = font.measureString(t).width;
      } catch (_) {
        continue;
      }
      final cs = t.length > 1 ? (w.box.width - width) / t.length : 0.0;
      try {
        g.drawString(t, font, brush: brush, bounds: Rect.fromLTWH(w.box.left, w.box.top, 0, 0), format: sf.PdfStringFormat(characterSpacing: cs));
      } catch (_) {}
    }
  }
  g.restore();
}

/// Draw annotations on an unrotated page. [turns] is the total clockwise rotation
/// the reader will see, used to keep text and images upright.
void _draw(sf.PdfPage page, PageItem p, int turns, EditorState s) {
  _drawOcrLayer(page, p, s);
  final g = page.graphics;
  for (final a in p.annots) {
    switch (a.type) {
      case AType.rect:
        g.drawRectangle(pen: sf.PdfPen(_c(a.color), width: a.width), bounds: a.rect);
      case AType.whiteout:
        final cover = coverOf(p, a, s); // of an edited line only the changed part
        if (cover == null) break;
        final patch = a.imageKey == null ? null : s.images[a.imageKey];
        if (patch != null) {
          g.save();
          g.setClip(bounds: cover);
          g.drawImage(sf.PdfBitmap(patch.bytes), a.rect);
          g.restore();
        } else {
          g.drawRectangle(brush: sf.PdfSolidBrush(_c(a.color)), bounds: cover);
        }
      case AType.highlight:
        g.save();
        g.setTransparency(0.4, mode: sf.PdfBlendMode.multiply);
        g.drawRectangle(brush: sf.PdfSolidBrush(_c(a.color)), bounds: a.rect);
        g.restore();
      case AType.line:
        g.drawLine(sf.PdfPen(_c(a.color), width: a.width)..lineCap = sf.PdfLineCap.round, a.a, a.b);
      case AType.pen:
        final pen = sf.PdfPen(_c(a.color), width: a.width)
          ..lineCap = sf.PdfLineCap.round
          ..lineJoin = sf.PdfLineJoin.round;
        for (var i = 1; i < a.pts.length; i++) {
          g.drawLine(pen, a.pts[i - 1], a.pts[i]);
        }
      case AType.text:
        final docF = a.font == 'doc' ? s.docFontByKey(a.docFont) : null;
        final doc = docF?.pdfFont(a.size);
        final fmt = doc != null
            ? sf.PdfStringFormat(characterSpacing: a.lsDoc, wordSpacing: a.wsDoc, measureTrailingSpaces: true)
            : sf.PdfStringFormat(characterSpacing: a.lsStd, measureTrailingSpaces: true);
        g.save();
        g.translateTransform(a.a.dx, a.a.dy);
        if (turns != 0) g.rotateTransform(-90.0 * turns);
        final line = layoutLine(a, s);
        if (a.bg != null) {
          final sz = textSize(a, s);
          g.drawRectangle(brush: sf.PdfSolidBrush(_c(a.bg!)), bounds: textBgRect(sz, a.size));
        }
        // bold asked for but the font has no bold face: draw the outline too
        final fakeBold = doc != null && docF != null && a.bold && !docF.isBold ? sf.PdfPen(_c(a.color), width: a.size * .035) : null;
        final brush = sf.PdfSolidBrush(_c(a.color));
        final std = pdfFont(a.copy()..font = a.font == 'doc' ? a.fam : a.font);
        // both fonts on the same baseline as on the screen
        void put(String t, bool own, double x, double base, sf.PdfStringFormat f) {
          final useDoc = own && doc != null && docF != null;
          final top = base - (useDoc ? docF.pdfBaseline(a.size) : stdBaseline(a));
          g.drawString(t, useDoc ? doc : std, brush: brush, pen: useDoc ? fakeBold : null, bounds: Rect.fromLTWH(x, top, 0, 0), format: f);
        }

        if (line != null) {
          final keep = staysInPage(a, p, s);
          final f = sf.PdfStringFormat(characterSpacing: line.o.ls / line.o.hs, measureTrailingSpaces: true);
          PdfStringFormatHelper.getHelper(f).scalingFactor = line.o.hs * 100;
          for (final r in line.runs(a, s, keep ? line.from : 0, keep ? line.to : a.text.length)) {
            put(r.text, r.own, r.x, line.o.base, f);
          }
        } else {
          final rows = a.text.split('\n'), bases = lineBaselines(a, s);
          for (final (i, row) in rows.indexed) {
            if (row.isEmpty) continue;
            final base = bases[math.min(i, bases.length - 1)];
            if (doc != null && docF != null && !docF.coversAll(row)) {
              // characters the document font lacks are written in the closest standard font
              var x = 0.0;
              for (final (t, own) in docF.segments(row)) {
                put(t, own, x, base, fmt);
                x += (own ? doc : std).measureString(t, format: fmt).width;
              }
            } else {
              put(row, doc != null, 0, base, fmt);
            }
          }
        }
        g.restore();
      case AType.image:
        final im = s.images[a.imageKey];
        if (im == null) break;
        g.save();
        if (a.opacity < 1) g.setTransparency(a.opacity.clamp(0.0, 1.0));
        g.translateTransform(a.a.dx, a.a.dy);
        if (turns != 0) g.rotateTransform(-90.0 * turns);
        g.translateTransform(a.w / 2, a.h / 2);
        if (a.angle != 0) g.rotateTransform(a.angle * 180 / math.pi);
        g.drawImage(sf.PdfBitmap(im.bytes), Rect.fromLTWH(-a.w / 2, -a.h / 2, a.w, a.h));
        g.restore();
    }
  }
}

Uint8List _whiteJpeg() {
  final im = img.Image(width: 8, height: 8);
  img.fill(im, color: img.ColorRgb8(255, 255, 255));
  return Uint8List.fromList(img.encodeJpg(im));
}

/// Build the output PDF for [list] (all pages, or a selection for extract/split).
/// Source bytes with everything under white-outs (deleted, moved or retyped
/// content) really removed, not just covered.
Uint8List _redacted(EditorState s, int si, List<PageItem> list) {
  final rects = <int, List<Rect>>{};
  for (final p in list) {
    if (p.src != si) continue;
    for (final a in p.annots) {
      if (a.type != AType.whiteout) continue;
      final r = coverOf(p, a, s);
      if (r != null) (rects[p.index] ??= []).add(r);
    }
  }
  if (rects.isEmpty) return s.sources[si].bytes;
  try {
    return PdfRedactor.redact(s.sources[si].bytes, rects);
  } catch (e) {
    debugPrint('redaction skipped: $e');
    return s.sources[si].bytes;
  }
}

Future<Uint8List> buildPdf(EditorState s, List<PageItem> list, {bool flatten = false}) async {
  await s.ready(); // every page measured, all form fields known
  final used = list.where((p) => p.src >= 0).map((p) => p.src).toSet();

  // Fast path: one untouched source (same pages, same order, no rotation) —
  // fill forms and draw directly, keeping form fields editable.
  if (used.length == 1 && list.every((p) => p.src >= 0)) {
    final si = used.first, src = s.sources[si];
    final same = list.length == src.doc.pages.length &&
        List.generate(list.length, (i) => list[i].index == i && list[i].rot == 0 && s.intrinsicRot(list[i]) == 0).every((x) => x);
    if (same) {
      final d = sf.PdfDocument(inputBytes: _redacted(s, si, list));
      try {
        _applyForms(d, si, s, flatten);
        for (var i = 0; i < list.length; i++) {
          _draw(d.pages[i], list[i], 0, s);
        }
        return Uint8List.fromList(await d.save());
      } finally {
        d.dispose();
      }
    }
  }

  // 1. Forms: fill and flatten each source (page assembly would drop the form).
  final opened = <int, px.PdfDocument>{};
  final temp = <px.PdfDocument>[];
  try {
    for (final si in used) {
      var bytes = _redacted(s, si, list);
      if (s.sources[si].fields.isNotEmpty) {
        final d = sf.PdfDocument(inputBytes: bytes);
        try {
          _applyForms(d, si, s, true);
          bytes = Uint8List.fromList(await d.save());
        } finally {
          d.dispose();
        }
      }
      opened[si] = await px.PdfDocument.openData(bytes, sourceName: 'src$si', maxSizeToCacheOnMemory: bytes.length);
    }
    // 2. Assemble the pages, all unrotated.
    final pagesA = <px.PdfPage>[];
    for (final p in list) {
      if (p.src < 0) {
        final b = await px.PdfDocument.createFromJpegData(_whiteJpeg(), width: p.blank!.width, height: p.blank!.height, sourceName: 'blank${p.id}');
        temp.add(b);
        pagesA.add(b.pages[0]);
      } else {
        pagesA.add(opened[p.src]!.pages[p.index].rotatedTo(px.PdfPageRotation.none));
      }
    }
    final a = await px.PdfDocument.createNew(sourceName: 'assembled');
    temp.add(a);
    a.pages = pagesA;
    final bytesA = await a.encodePdf();

    // 3. Draw annotations on the unrotated pages.
    final d = sf.PdfDocument(inputBytes: bytesA);
    Uint8List bytesB;
    try {
      for (var i = 0; i < list.length; i++) {
        _draw(d.pages[i], list[i], s.totalRot(list[i]), s);
      }
      bytesB = Uint8List.fromList(await d.save());
    } finally {
      d.dispose();
    }

    // 4. Apply the final rotation of each page.
    final turns = [for (final p in list) s.totalRot(p)];
    if (turns.every((t) => t == 0)) return bytesB;
    final b = await px.PdfDocument.openData(bytesB, sourceName: 'annotated', maxSizeToCacheOnMemory: bytesB.length);
    temp.add(b);
    final rotated = [for (var i = 0; i < b.pages.length; i++) b.pages[i].rotatedTo(_rots[turns[i]])];
    b.pages = rotated;
    return await b.encodePdf();
  } finally {
    for (final d in [...opened.values, ...temp]) {
      await d.dispose();
    }
  }
}

/// Minimal ZIP writer (stored entries) for split output.
Uint8List makeZip(List<(String, Uint8List)> files) {
  final crcTable = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });
  int crc32(Uint8List d) {
    var c = 0xFFFFFFFF;
    for (final b in d) {
      c = crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  final out = BytesBuilder(), central = BytesBuilder();
  var offset = 0;
  final now = DateTime.now();
  final dosTime = (now.hour << 11) | (now.minute << 5) | (now.second ~/ 2);
  final dosDate = ((now.year - 1980) << 9) | (now.month << 5) | now.day;
  for (final (name, data) in files) {
    final nm = Uint8List.fromList(name.codeUnits.map((c) => c < 128 ? c : 95).toList());
    final crc = crc32(data);
    final h = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(10, dosTime, Endian.little)
      ..setUint16(12, dosDate, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nm.length, Endian.little);
    out
      ..add(h.buffer.asUint8List())
      ..add(nm)
      ..add(data);
    final c = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(12, dosTime, Endian.little)
      ..setUint16(14, dosDate, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nm.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central
      ..add(c.buffer.asUint8List())
      ..add(nm);
    offset += 30 + nm.length + data.length;
  }
  final cd = central.toBytes();
  final e = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, files.length, Endian.little)
    ..setUint16(10, files.length, Endian.little)
    ..setUint32(12, cd.length, Endian.little)
    ..setUint32(16, offset, Endian.little);
  out
    ..add(cd)
    ..add(e.buffer.asUint8List());
  return out.toBytes();
}
