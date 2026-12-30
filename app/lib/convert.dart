import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'export.dart' show makeZip;
import 'fonts.dart';
import 'ocr.dart' show deviceOcr, deviceOcrSupported;
import 'pdfium_text.dart';
import 'state.dart';

/// Formats a PDF can be exported to.
enum ExportFormat {
  word('Word document', 'docx', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', Icons.description_outlined),
  powerpoint('PowerPoint presentation', 'pptx', 'application/vnd.openxmlformats-officedocument.presentationml.presentation', Icons.slideshow_outlined),
  excel('Excel workbook', 'xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', Icons.table_chart_outlined),
  text('Plain text', 'txt', 'text/plain', Icons.notes),
  html('Web page (HTML)', 'html', 'text/html', Icons.language),
  png('Images (PNG)', 'png', 'image/png', Icons.image_outlined),
  jpeg('Images (JPEG)', 'jpg', 'image/jpeg', Icons.photo_outlined);

  const ExportFormat(this.label, this.ext, this.mime, this.icon);
  final String label, ext, mime;
  final IconData icon;
}

class ExportOptions {
  /// Read scanned pages (no text layer) with the device's text recognition.
  bool ocr = true;

  /// PowerPoint: each page as one picture (exact look) instead of editable text boxes.
  bool slidesAsPictures = false;

  /// Resolution for page images and pictures.
  double dpi = 150;
}

// ---------------------------------------------------------------------------
// What is on each page
// ---------------------------------------------------------------------------

class PagePic {
  PagePic(this.rect, this.bytes, this.ext);
  final Rect rect; // page points, top-left origin
  final Uint8List bytes;
  final String ext; // png / jpeg
}

class PageInfo {
  PageInfo(this.width, this.height);
  final double width, height;
  List<TLine> lines = [];
  List<PagePic> pics = [];
  Uint8List? image; // the whole page, when asked for
}

img.Image? _render(dynamic r) {
  if (r == null) return null;
  final Uint8List px0 = r.pixels as Uint8List;
  final im = img.Image.fromBytes(width: r.width as int, height: r.height as int, bytes: px0.buffer, bytesOffset: px0.offsetInBytes, numChannels: 4, order: img.ChannelOrder.bgra);
  return im;
}

/// Read text, pictures and (optionally) page images from a finished PDF.
Future<List<PageInfo>> analysePdf(Uint8List pdf,
    {bool text = true, bool pictures = true, String? pageImage, bool ocr = false, double dpi = 150, void Function(int done, int total)? progress}) async {
  final out = <PageInfo>[];
  final sd = text ? sf.PdfDocument(inputBytes: pdf) : null;
  final edges = text ? PdfImageFinder.findEdges(pdf) : const <int, List<List<double>>>{};
  final picRects = pictures ? PdfImageFinder.findAll(pdf) : const <int, List<List<double>>>{};
  final doc = await px.PdfDocument.openData(pdf);
  try {
    final ex = sd == null ? null : sf.PdfTextExtractor(sd);
    for (var i = 0; i < doc.pages.length; i++) {
      progress?.call(i, doc.pages.length);
      final page = doc.pages[i];
      final info = PageInfo(page.width, page.height);
      if (ex != null) {
        try {
          info.lines = splitAtBorders(buildLines(ex.extractTextLines(startPageIndex: i, endPageIndex: i)), edges[i] ?? const []);
        } catch (e) {
          debugPrint('text on page ${i + 1}: $e');
        }
        info.lines = await verifiedLines(doc, i, info.lines, () async => edges[i] ?? const []);
      }
      final rects = [
        for (final v in picRects[i] ?? const <List<double>>[])
          if ((v[2] - v[0]) >= 8 && (v[3] - v[1]) >= 8) Rect.fromLTRB(math.max(0, v[0]), math.max(0, v[1]), math.min(page.width, v[2]), math.min(page.height, v[3]))
      ].where((r) => r.width > 4 && r.height > 4).toList();
      final scanned = text && info.lines.isEmpty;
      final full = rects.any((r) => r.width * r.height > page.width * page.height * .85);
      final needRender = pageImage != null || rects.isNotEmpty || (ocr && scanned);
      if (needRender) {
        final k = dpi / 72;
        final w = (page.width * k).round(), h = (page.height * k).round();
        final r = await page.render(width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF);
        final im = _render(r);
        r?.dispose();
        if (im != null) {
          if (pageImage != null) info.image = pageImage == 'jpeg' ? img.encodeJpg(im, quality: 90) : img.encodePng(im, level: 6);
          if (pictures) {
            for (final rc in rects) {
              // a full-page scan becomes the picture only when there is no text to rebuild
              if (rc.width * rc.height > page.width * page.height * .85 && !scanned) continue;
              final c = img.copyCrop(im, x: (rc.left * k).round(), y: (rc.top * k).round(), width: math.max(1, (rc.width * k).round()), height: math.max(1, (rc.height * k).round()));
              final photo = c.width * c.height > 40000;
              info.pics.add(PagePic(rc, photo ? img.encodeJpg(c, quality: 88) : img.encodePng(c), photo ? 'jpeg' : 'png'));
            }
          }
          if (ocr && scanned && deviceOcrSupported) {
            try {
              final lines = await deviceOcr(img.encodePng(im));
              var row = 0;
              info.lines = [
                for (final l in lines)
                  if (l.text.trim().isNotEmpty)
                    () {
                      final b = Rect.fromLTRB(l.box.left / k, l.box.top / k, l.box.right / k, l.box.bottom / k);
                      return TLine(text: l.text.trim(), bounds: b, size: math.max(4, b.height * .78), font: '', ocr: true, row: row++);
                    }()
              ];
              // the scan itself is not repeated behind recognised text
              if (info.lines.isNotEmpty && full) info.pics.removeWhere((p) => p.rect.width * p.rect.height > page.width * page.height * .85);
            } catch (e) {
              debugPrint('OCR page ${i + 1}: $e');
            }
          }
        }
      }
      out.add(info);
    }
  } finally {
    await doc.dispose();
    sd?.dispose();
  }
  progress?.call(out.length, out.length);
  return out;
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

String _x(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F￾￿]'), '');

/// A usable font family name from a PDF font name ("ABCDEF+TimesNewRomanPS-BoldMT" -> "Times New Roman").
String familyName(String pdfName) {
  var n = pdfName.replaceFirst(RegExp(r'^[A-Z]{6}\+'), '');
  n = n.split(RegExp(r'[-,]')).first;
  n = n.replaceAll(RegExp(r'(PSMT|PS|MT|Std|Pro|LT)$'), '');
  n = n.replaceAll(RegExp(r'(Bold|Italic|Oblique|Regular|Semibold|Light|Medium|Black)+$', caseSensitive: false), '');
  n = n.replaceAllMapped(RegExp(r'(?<=[a-z])(?=[A-Z])'), (_) => ' ').trim();
  if (n.isEmpty) return 'Calibri';
  const map = {'Helvetica': 'Arial', 'Times': 'Times New Roman', 'Times Roman': 'Times New Roman', 'Courier': 'Courier New', 'Symbol': 'Symbol'};
  return map[n] ?? n;
}

/// Lines grouped into rows (things on the same line of the page), top to bottom.
List<List<TLine>> textRows(List<TLine> lines) {
  final ls = [...lines]..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
  final rows = <List<TLine>>[];
  for (final l in ls) {
    List<TLine>? hit;
    for (final r in rows.reversed.take(3)) {
      final top = r.map((x) => x.bounds.top).reduce(math.max), bottom = r.map((x) => x.bounds.bottom).reduce(math.min);
      final h = math.min(l.bounds.height, r.first.bounds.height);
      if (math.min(bottom, l.bounds.bottom) - math.max(top, l.bounds.top) > h * .45) {
        hit = r;
        break;
      }
    }
    if (hit != null) {
      hit.add(l);
    } else {
      rows.add([l]);
    }
  }
  for (final r in rows) {
    r.sort((a, b) => a.bounds.left.compareTo(b.bounds.left));
  }
  rows.sort((a, b) => a.first.bounds.top.compareTo(b.first.bounds.top));
  return rows;
}

Rect _rowBox(List<TLine> r) => r.map((l) => l.bounds).reduce((a, b) => a.expandToInclude(b));

Future<Archive> _base(String name) async {
  final data = await rootBundle.load('assets/ooxml/$name');
  return ZipDecoder().decodeBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
}

Uint8List _zip(Archive base, Map<String, List<int>> replace, {Set<String> drop = const {}}) {
  final a = Archive();
  for (final f in base.files) {
    if (!f.isFile || replace.containsKey(f.name) || drop.contains(f.name)) continue;
    a.addFile(ArchiveFile(f.name, f.size, f.content));
  }
  replace.forEach((k, v) => a.addFile(ArchiveFile(k, v.length, v)));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

String _core(String title) {
  final now = DateTime.now().toUtc().toIso8601String().split('.').first;
  return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
      '<dc:title>${_x(title)}</dc:title><dc:creator>PDF Editor</dc:creator><cp:lastModifiedBy>PDF Editor</cp:lastModifiedBy>'
      '<dcterms:created xsi:type="dcterms:W3CDTF">${now}Z</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">${now}Z</dcterms:modified></cp:coreProperties>';
}

String _addImageTypes(String types) {
  var t = types;
  if (!t.contains('Extension="png"')) t = t.replaceFirst('<Default ', '<Default Extension="png" ContentType="image/png"/><Default ');
  if (!t.contains('Extension="jpeg"')) t = t.replaceFirst('<Default ', '<Default Extension="jpeg" ContentType="image/jpeg"/><Default ');
  return t;
}

// ---------------------------------------------------------------------------
// Word
// ---------------------------------------------------------------------------

Future<Uint8List> toDocx(List<PageInfo> pages, String title) async {
  final base = await _base('docx_base.zip');
  final media = <String, List<int>>{};
  final rels = <String>[];
  var n = 0;
  final body = StringBuffer();
  final first = pages.isEmpty ? PageInfo(612, 792) : pages.first;
  final marginL = math.max(36.0, math.min(90.0, pages.expand((p) => p.lines).map((l) => l.bounds.left).fold<double>(90, math.min)));
  const marginR = 54.0;
  String run(TLine l, String text) {
    final f = l.font.isEmpty ? '' : familyName(l.font);
    final sz = (l.size * 2).round().clamp(2, 3276);
    return '<w:r><w:rPr>${f.isEmpty ? '' : '<w:rFonts w:ascii="${_x(f)}" w:hAnsi="${_x(f)}" w:cs="${_x(f)}"/>'}${l.bold ? '<w:b/>' : ''}${l.italic ? '<w:i/>' : ''}'
        '<w:sz w:val="$sz"/><w:szCs w:val="$sz"/></w:rPr><w:t xml:space="preserve">${_x(text)}</w:t></w:r>';
  }

  String picture(PagePic p, double maxW) {
    n++;
    final name = 'image$n.${p.ext}';
    media['word/media/$name'] = p.bytes;
    rels.add('<Relationship Id="rIdPic$n" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/$name"/>');
    final k = p.rect.width > maxW ? maxW / p.rect.width : 1.0;
    final cx = (p.rect.width * k * 12700).round(), cy = (p.rect.height * k * 12700).round();
    return '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$n" name="Picture $n"/>'
        '<wp:cNvGraphicFramePr><a:graphicFrameLocks xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" noChangeAspect="1"/></wp:cNvGraphicFramePr>'
        '<a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:nvPicPr><pic:cNvPr id="$n" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="rIdPic$n"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
        '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
  }

  for (var pi = 0; pi < pages.length; pi++) {
    final p = pages[pi];
    final maxW = p.width - marginL - marginR;
    final items = <(double, Object)>[
      for (final r in textRows(p.lines)) (_rowBox(r).top, r),
      for (final pic in p.pics) (pic.rect.top, pic),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    double? prevBottom;
    // current paragraph
    final para = StringBuffer();
    String pPr = '';
    TLine? lastLine;
    double? paraLeft;
    void flush() {
      if (para.isEmpty) return;
      body.write('<w:p>$pPr$para</w:p>');
      para.clear();
      lastLine = null;
      paraLeft = null;
    }

    for (final (top, it) in items) {
      if (it is PagePic) {
        flush();
        final before = prevBottom == null ? 0 : ((top - prevBottom!) * 20).round().clamp(0, 1440);
        final ind = ((it.rect.left - marginL) * 20).round().clamp(0, 14400);
        body.write('<w:p><w:pPr><w:spacing w:before="$before" w:after="0"/>${ind > 40 ? '<w:ind w:left="$ind"/>' : ''}</w:pPr>${picture(it, maxW)}</w:p>');
        prevBottom = it.rect.bottom;
        continue;
      }
      final row = it as List<TLine>;
      final box = _rowBox(row);
      final l0 = row.first;
      final gap = prevBottom == null ? 0.0 : top - prevBottom!;
      // continue the paragraph: same size, same left edge, normal line spacing, single run
      final ll = lastLine;
      final cont = ll != null &&
          row.length == 1 &&
          (ll.size - l0.size).abs() < .6 &&
          ll.bold == l0.bold &&
          paraLeft != null &&
          (box.left - paraLeft!).abs() < l0.size * .8 &&
          gap < l0.size * .9 &&
          gap > -l0.size * .3;
      if (cont) {
        final joinNoSpace = ll.text.endsWith('-') && !ll.text.endsWith(' -');
        para.write(run(l0, joinNoSpace ? l0.text : ' ${l0.text}'));
      } else {
        flush();
        final centered = (box.center.dx - p.width / 2).abs() < 8 && box.left - marginL > 30;
        final ind = centered ? 0 : ((box.left - marginL) * 20).round().clamp(-720, 14400);
        final before = (gap * 20).round().clamp(0, 1440);
        pPr = '<w:pPr><w:spacing w:before="$before" w:after="0" w:line="${(l0.size * 1.15 * 20).round().clamp(120, 4000)}" w:lineRule="atLeast"/>'
            '${ind.abs() > 40 ? '<w:ind w:left="$ind"/>' : ''}${centered ? '<w:jc w:val="center"/>' : ''}</w:pPr>';
        for (var i = 0; i < row.length; i++) {
          if (i > 0) {
            final g = row[i].bounds.left - row[i - 1].bounds.right;
            if (g > row[i].size * 1.2) {
              para.write('<w:r><w:tab/></w:r>');
            } else if (g > row[i].size * .15) {
              para.write(run(row[i], ' '));
            }
          }
          para.write(run(row[i], row[i].text));
        }
        paraLeft = box.left;
      }
      lastLine = row.last;
      if (row.length > 1) lastLine = null; // tables / columns: one paragraph per row
      prevBottom = box.bottom;
    }
    flush();
    if (pi < pages.length - 1) body.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
  }
  final pw = (first.width * 20).round(), ph = (first.height * 20).round();
  body.write('<w:sectPr><w:pgSz w:w="$pw" w:h="$ph"${pw > ph ? ' w:orient="landscape"' : ''}/>'
      '<w:pgMar w:top="720" w:right="${(marginR * 20).round()}" w:bottom="720" w:left="${(marginL * 20).round()}" w:header="360" w:footer="360" w:gutter="0"/></w:sectPr>');
  final doc = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>$body</w:body></w:document>';
  final baseRels = utf8.decode(base.findFile('word/_rels/document.xml.rels')!.content as List<int>);
  final types = utf8.decode(base.findFile('[Content_Types].xml')!.content as List<int>);
  return _zip(base, {
    'word/document.xml': utf8.encode(doc),
    'word/_rels/document.xml.rels': utf8.encode(baseRels.replaceFirst('</Relationships>', '${rels.join()}</Relationships>')),
    '[Content_Types].xml': utf8.encode(_addImageTypes(types)),
    'docProps/core.xml': utf8.encode(_core(title)),
    ...media,
  });
}

// ---------------------------------------------------------------------------
// PowerPoint
// ---------------------------------------------------------------------------

Future<Uint8List> toPptx(List<PageInfo> pages, String title, {bool asPictures = false}) async {
  final base = await _base('pptx_base.zip');
  const emu = 12700;
  final first = pages.isEmpty ? PageInfo(720, 540) : pages.first;
  final sw = (first.width * emu).round().clamp(914400, 51206400), sh = (first.height * emu).round().clamp(914400, 51206400);
  final files = <String, List<int>>{};
  var media = 0;
  for (var i = 0; i < pages.length; i++) {
    final p = pages[i];
    final k = math.min(sw / emu / p.width, sh / emu / p.height);
    final ox = (sw - p.width * k * emu) / 2, oy = (sh - p.height * k * emu) / 2;
    int ex(double v) => (v * k * emu).round();
    final shapes = StringBuffer();
    final rels = <String>['<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout7.xml"/>'];
    var id = 2;
    void pic(Rect r, Uint8List bytes, String ext) {
      media++;
      final name = 'image$media.$ext';
      files['ppt/media/$name'] = bytes;
      final rid = 'rId${rels.length + 1}';
      rels.add('<Relationship Id="$rid" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/$name"/>');
      shapes.write('<p:pic><p:nvPicPr><p:cNvPr id="${id++}" name="Picture $media"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>'
          '<p:blipFill><a:blip r:embed="$rid"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
          '<p:spPr><a:xfrm><a:off x="${(ox + ex(r.left)).round()}" y="${(oy + ex(r.top)).round()}"/><a:ext cx="${math.max(1, ex(r.width))}" cy="${math.max(1, ex(r.height))}"/></a:xfrm>'
          '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>');
    }

    if (asPictures && p.image != null) {
      pic(Rect.fromLTWH(0, 0, p.width, p.height), p.image!, 'png');
    } else {
      for (final pc in p.pics) {
        pic(pc.rect, pc.bytes, pc.ext);
      }
      for (final l in p.lines) {
        final f = l.font.isEmpty ? '' : familyName(l.font);
        final sz = (l.size * k * 100).round().clamp(100, 400000);
        shapes.write('<p:sp><p:nvSpPr><p:cNvPr id="${id++}" name="Text ${id - 1}"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>'
            '<p:spPr><a:xfrm><a:off x="${(ox + ex(l.bounds.left)).round()}" y="${(oy + ex(l.bounds.top)).round()}"/>'
            '<a:ext cx="${math.max(1, ex(l.bounds.width * 1.04))}" cy="${math.max(1, ex(l.bounds.height))}"/></a:xfrm>'
            '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>'
            '<p:txBody><a:bodyPr wrap="none" lIns="0" tIns="0" rIns="0" bIns="0" anchor="ctr"><a:noAutofit/></a:bodyPr><a:lstStyle/>'
            '<a:p><a:r><a:rPr lang="en-US" sz="$sz"${l.bold ? ' b="1"' : ''}${l.italic ? ' i="1"' : ''} dirty="0"><a:solidFill><a:srgbClr val="000000"/></a:solidFill>'
            '${f.isEmpty ? '' : '<a:latin typeface="${_x(f)}"/><a:cs typeface="${_x(f)}"/>'}</a:rPr><a:t>${_x(l.text)}</a:t></a:r></a:p></p:txBody></p:sp>');
      }
    }
    files['ppt/slides/slide${i + 1}.xml'] = utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
        '$shapes</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>');
    files['ppt/slides/_rels/slide${i + 1}.xml.rels'] =
        utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${rels.join()}</Relationships>');
  }
  var pres = utf8.decode(base.findFile('ppt/presentation.xml')!.content as List<int>);
  pres = pres.replaceFirst(RegExp(r'<p:sldSz [^>]*/>'), '<p:sldSz cx="$sw" cy="$sh"/>');
  final ids = [for (var i = 0; i < pages.length; i++) '<p:sldId id="${256 + i}" r:id="rIdS${i + 1}"/>'].join();
  pres = pres.replaceFirst('</p:sldMasterIdLst>', '</p:sldMasterIdLst><p:sldIdLst>$ids</p:sldIdLst>');
  var prels = utf8.decode(base.findFile('ppt/_rels/presentation.xml.rels')!.content as List<int>);
  prels = prels.replaceFirst(
      '</Relationships>',
      '${[
        for (var i = 0; i < pages.length; i++)
          '<Relationship Id="rIdS${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide${i + 1}.xml"/>'
      ].join()}</Relationships>');
  var types = _addImageTypes(utf8.decode(base.findFile('[Content_Types].xml')!.content as List<int>));
  types = types.replaceFirst(
      '</Types>',
      '${[
        for (var i = 0; i < pages.length; i++)
          '<Override PartName="/ppt/slides/slide${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>'
      ].join()}</Types>');
  return _zip(base, {
    ...files,
    'ppt/presentation.xml': utf8.encode(pres),
    'ppt/_rels/presentation.xml.rels': utf8.encode(prels),
    '[Content_Types].xml': utf8.encode(types),
    'docProps/core.xml': utf8.encode(_core(title)),
  });
}

// ---------------------------------------------------------------------------
// Excel: each page a sheet, text placed in rows and columns
// ---------------------------------------------------------------------------

String _col(int c) {
  var s = '';
  var n = c + 1;
  while (n > 0) {
    final m = (n - 1) % 26;
    s = String.fromCharCode(65 + m) + s;
    n = (n - 1) ~/ 26;
  }
  return s;
}

num? _number(String t) {
  final s = t.trim().replaceAll(RegExp(r'[,\s]'), '').replaceFirst(RegExp(r'^[$€£¥]'), '');
  if (!RegExp(r'^[-+]?(\d+\.?\d*|\.\d+)$').hasMatch(s)) return null;
  if (s.length > 1 && s.startsWith('0') && !s.startsWith('0.')) return null; // codes like 0123
  return num.tryParse(s);
}

/// Cells of a page: rows and column positions found from where text starts.
List<List<(String, bool)>> tableOf(PageInfo p) {
  final rows = textRows(p.lines);
  final lefts = [for (final r in rows) for (final l in r) l.bounds.left]..sort();
  final anchors = <double>[];
  for (final x in lefts) {
    if (anchors.isEmpty || x - anchors.last > 8) anchors.add(x);
  }
  int colOf(double x) {
    var c = 0;
    for (var i = 0; i < anchors.length; i++) {
      if (anchors[i] <= x + 4) c = i;
    }
    return c;
  }

  return [
    for (final r in rows)
      () {
        final cells = <int, (String, bool)>{};
        for (final l in r) {
          final c = colOf(l.bounds.left);
          final prev = cells[c];
          cells[c] = prev == null ? (l.text, l.bold) : ('${prev.$1} ${l.text}', prev.$2 || l.bold);
        }
        final n = cells.keys.isEmpty ? 0 : cells.keys.reduce(math.max) + 1;
        return [for (var i = 0; i < n; i++) cells[i] ?? ('', false)];
      }()
  ];
}

Uint8List toXlsx(List<PageInfo> pages) {
  final files = <String, List<int>>{};
  final sheets = <String>[];
  final wbRels = <String>[];
  for (var i = 0; i < pages.length; i++) {
    final t = tableOf(pages[i]);
    final widths = <int, int>{};
    final rows = StringBuffer();
    for (var r = 0; r < t.length; r++) {
      rows.write('<row r="${r + 1}">');
      for (var c = 0; c < t[r].length; c++) {
        final (text, bold) = t[r][c];
        if (text.isEmpty) continue;
        widths[c] = math.max(widths[c] ?? 8, math.min(60, text.length + 2));
        final ref = '${_col(c)}${r + 1}';
        final n = _number(text);
        rows.write(n != null
            ? '<c r="$ref"${bold ? ' s="1"' : ''}><v>$n</v></c>'
            : '<c r="$ref" t="inlineStr"${bold ? ' s="1"' : ''}><is><t xml:space="preserve">${_x(text)}</t></is></c>');
      }
      rows.write('</row>');
    }
    final cols = widths.isEmpty
        ? ''
        : '<cols>${[for (final e in (widths.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) '<col min="${e.key + 1}" max="${e.key + 1}" width="${e.value}" customWidth="1"/>'].join()}</cols>';
    files['xl/worksheets/sheet${i + 1}.xml'] = utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '$cols<sheetData>$rows</sheetData></worksheet>');
    sheets.add('<sheet name="Page ${i + 1}" sheetId="${i + 1}" r:id="rId${i + 1}"/>');
    wbRels.add('<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>');
  }
  if (pages.isEmpty) {
    files['xl/worksheets/sheet1.xml'] = utf8.encode(
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>');
    sheets.add('<sheet name="Page 1" sheetId="1" r:id="rId1"/>');
    wbRels.add('<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>');
  }
  wbRels.add('<Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>');
  files['xl/workbook.xml'] = utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<sheets>${sheets.join()}</sheets></workbook>');
  files['xl/_rels/workbook.xml.rels'] =
      utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${wbRels.join()}</Relationships>');
  files['xl/styles.xml'] = utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<fonts count="2"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font><font><b/><sz val="11"/><name val="Calibri"/><family val="2"/></font></fonts>'
      '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      '<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs>'
      '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>');
  final n = math.max(1, pages.length);
  files['[Content_Types].xml'] = utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
      '${[for (var i = 0; i < n; i++) '<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'].join()}'
      '</Types>');
  files['_rels/.rels'] = utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>');
  final a = Archive();
  files.forEach((k, v) => a.addFile(ArchiveFile(k, v.length, v)));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

// ---------------------------------------------------------------------------
// Text and HTML
// ---------------------------------------------------------------------------

String rowText(List<TLine> r) {
  final b = StringBuffer(r.first.text);
  for (var i = 1; i < r.length; i++) {
    final g = r[i].bounds.left - r[i - 1].bounds.right;
    b.write(g > r[i].size * 1.2 ? '\t' : (g > r[i].size * .15 ? ' ' : ''));
    b.write(r[i].text);
  }
  return b.toString();
}

String toText(List<PageInfo> pages) {
  final b = StringBuffer();
  for (var i = 0; i < pages.length; i++) {
    if (i > 0) b.write('\n\n');
    double? prev;
    for (final r in textRows(pages[i].lines)) {
      final box = _rowBox(r);
      if (prev != null && box.top - prev > r.first.size * 1.1) b.write('\n');
      b.writeln(rowText(r));
      prev = box.bottom;
    }
  }
  return b.toString();
}

String toHtml(List<PageInfo> pages, String title) {
  final b = StringBuffer('<!DOCTYPE html><html><head><meta charset="utf-8"><title>${_x(title)}</title>'
      '<style>body{background:#eee;margin:0;padding:20px;font-family:Arial,sans-serif}.page{position:relative;background:#fff;margin:0 auto 20px;box-shadow:0 1px 4px #0003;overflow:hidden}'
      '.page span{position:absolute;white-space:pre;line-height:1}.page img{position:absolute}</style></head><body>');
  for (final p in pages) {
    b.write('<div class="page" style="width:${p.width.toStringAsFixed(1)}pt;height:${p.height.toStringAsFixed(1)}pt">');
    for (final pic in p.pics) {
      b.write('<img alt="" src="data:image/${pic.ext};base64,${base64Encode(pic.bytes)}" style="left:${pic.rect.left.toStringAsFixed(1)}pt;top:${pic.rect.top.toStringAsFixed(1)}pt;'
          'width:${pic.rect.width.toStringAsFixed(1)}pt;height:${pic.rect.height.toStringAsFixed(1)}pt">');
    }
    for (final l in p.lines) {
      final f = l.font.isEmpty ? '' : familyName(l.font);
      b.write('<span style="left:${l.bounds.left.toStringAsFixed(1)}pt;top:${l.bounds.top.toStringAsFixed(1)}pt;font-size:${l.size.toStringAsFixed(1)}pt;'
          '${f.isEmpty ? '' : "font-family:'${_x(f)}',Arial,sans-serif;"}${l.bold ? 'font-weight:bold;' : ''}${l.italic ? 'font-style:italic;' : ''}">${_x(l.text)}</span>');
    }
    b.write('</div>');
  }
  b.write('</body></html>');
  return b.toString();
}

// ---------------------------------------------------------------------------

/// Convert a finished PDF to [f]. Several page images come back as a .zip.
Future<(Uint8List, String ext)> exportPdf(Uint8List pdf, ExportFormat f, ExportOptions o, String title, {void Function(int, int)? progress}) async {
  switch (f) {
    case ExportFormat.png || ExportFormat.jpeg:
      final pages = await analysePdf(pdf, text: false, pictures: false, pageImage: f == ExportFormat.png ? 'png' : 'jpeg', dpi: o.dpi, progress: progress);
      if (pages.length == 1) return (pages.first.image!, f.ext);
      return (makeZip([for (var i = 0; i < pages.length; i++) ('$title-page-${(i + 1).toString().padLeft(3, '0')}.${f.ext}', pages[i].image!)]), 'zip');
    case ExportFormat.powerpoint:
      final pages = await analysePdf(pdf, pictures: !o.slidesAsPictures, text: !o.slidesAsPictures, pageImage: o.slidesAsPictures ? 'png' : null, ocr: o.ocr, dpi: o.dpi, progress: progress);
      return (await toPptx(pages, title, asPictures: o.slidesAsPictures), f.ext);
    case ExportFormat.word:
      final pages = await analysePdf(pdf, ocr: o.ocr, dpi: o.dpi, progress: progress);
      return (await toDocx(pages, title), f.ext);
    case ExportFormat.excel:
      final pages = await analysePdf(pdf, pictures: false, ocr: o.ocr, dpi: o.dpi, progress: progress);
      return (toXlsx(pages), f.ext);
    case ExportFormat.text:
      final pages = await analysePdf(pdf, pictures: false, ocr: o.ocr, dpi: o.dpi, progress: progress);
      return (Uint8List.fromList(utf8.encode(toText(pages))), f.ext);
    case ExportFormat.html:
      final pages = await analysePdf(pdf, ocr: o.ocr, dpi: o.dpi, progress: progress);
      return (Uint8List.fromList(utf8.encode(toHtml(pages, title))), f.ext);
  }
}

// ---------------------------------------------------------------------------
// Colours under a region of a rendered page (for text placed back on the page)
// ---------------------------------------------------------------------------

/// Background (paper) and ink colours inside [r] (pixel coordinates).
(Color, Color) colorsIn(img.Image im, Rect r) {
  final x0 = r.left.floor().clamp(0, im.width - 1), y0 = r.top.floor().clamp(0, im.height - 1);
  final x1 = r.right.ceil().clamp(x0 + 1, im.width), y1 = r.bottom.ceil().clamp(y0 + 1, im.height);
  final ring = <int>[], all = <(int, int)>[];
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      final p = im.getPixel(x, y);
      final c = (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt();
      final l = (p.r * 299 + p.g * 587 + p.b * 114) ~/ 1000;
      all.add((l.toInt(), c));
      if (y == y0 || y == y1 - 1 || x == x0 || x == x1 - 1) ring.add(c);
    }
  }
  if (all.isEmpty) return (Colors.white, Colors.black);
  ring.sort();
  final bg = ring.isEmpty ? 0xFFFFFF : ring[ring.length ~/ 2];
  all.sort((a, b) => a.$1.compareTo(b.$1));
  final dark = all.take(math.max(1, all.length ~/ 12)).toList();
  final ink = dark[dark.length ~/ 2].$2;
  return (Color(0xFF000000 | bg), Color(0xFF000000 | ink));
}


/// The page's background over [r] (pixels), rebuilt from the rows just above and
/// below it; null when the plain colour [bg] already matches.
Uint8List? backgroundPatch(img.Image im, Rect r, Color bg) {
  final x0 = r.left.floor().clamp(0, im.width - 1), y0 = r.top.floor().clamp(0, im.height - 1);
  final x1 = r.right.ceil().clamp(x0 + 1, im.width), y1 = r.bottom.ceil().clamp(y0 + 1, im.height);
  final w = x1 - x0, h = y1 - y0;
  if (w * h > 4000000) return null;
  final br = (bg.r * 255).round(), bgg = (bg.g * 255).round(), bb = (bg.b * 255).round();
  List<int> px(int x, int y) {
    final p = im.getPixel(x, y.clamp(0, im.height - 1));
    return [p.r.toInt(), p.g.toInt(), p.b.toInt()];
  }

  int dist(List<int> c) => (c[0] - br).abs() + (c[1] - bgg).abs() + (c[2] - bb).abs();
  List<int> sample(int x, int from, int step) {
    for (var i = 0; i < 4; i++) {
      final c = px(x, from + step * i);
      if (dist(c) < 90) return c;
    }
    return [br, bgg, bb];
  }

  var spread = 0;
  final above = <List<int>>[], below = <List<int>>[];
  for (var x = x0; x < x1; x++) {
    final a = sample(x, y0 - 2, -1), b = sample(x, y1 + 1, 1);
    above.add(a);
    below.add(b);
    spread = math.max(spread, math.max(dist(a), dist(b)));
  }
  if (spread < 14) return null;
  final out = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    final t = h == 1 ? 0.0 : y / (h - 1);
    for (var x = 0; x < w; x++) {
      final a = above[x], b = below[x];
      out.setPixelRgb(x, y, (a[0] + (b[0] - a[0]) * t).round(), (a[1] + (b[1] - a[1]) * t).round(), (a[2] + (b[2] - a[2]) * t).round());
    }
  }
  return img.encodePng(out, level: 4);
}
