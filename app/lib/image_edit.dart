import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

/// Kept for history snapshots of older edits (crop etc. are now baked into pixels).
class ImgParams {
  ImgParams copy() => ImgParams();
}

/// Live colour adjustments (all neutral at 0). Applied as one 4x5 colour matrix,
/// so the on-page preview and the applied result are identical.
class Adjust {
  double brightness = 0, contrast = 0, saturation = 0, hue = 0, warmth = 0, tint = 0, exposure = 0;
  bool get neutral => brightness == 0 && contrast == 0 && saturation == 0 && hue == 0 && warmth == 0 && tint == 0 && exposure == 0;
  void reset() => brightness = contrast = saturation = hue = warmth = tint = exposure = 0;

  List<double> matrix() {
    var m = _id();
    final e = math.pow(2, exposure).toDouble();
    m = _mul([e, 0, 0, 0, 0, 0, e, 0, 0, 0, 0, 0, e, 0, 0, 0, 0, 0, 1, 0], m);
    final b = brightness * 255;
    m = _mul([1, 0, 0, 0, b, 0, 1, 0, 0, b, 0, 0, 1, 0, b, 0, 0, 0, 1, 0], m);
    final c = 1 + contrast, o = 128 * (1 - c);
    m = _mul([c, 0, 0, 0, o, 0, c, 0, 0, o, 0, 0, c, 0, o, 0, 0, 0, 1, 0], m);
    final s = 1 + saturation;
    const lr = .2126, lg = .7152, lb = .0722;
    m = _mul([
      lr * (1 - s) + s, lg * (1 - s), lb * (1 - s), 0, 0,
      lr * (1 - s), lg * (1 - s) + s, lb * (1 - s), 0, 0,
      lr * (1 - s), lg * (1 - s), lb * (1 - s) + s, 0, 0,
      0, 0, 0, 1, 0
    ], m);
    if (hue != 0) {
      final a = hue * math.pi / 180, cs = math.cos(a), sn = math.sin(a);
      m = _mul([
        .213 + cs * .787 - sn * .213, .715 - cs * .715 - sn * .715, .072 - cs * .072 + sn * .928, 0, 0,
        .213 - cs * .213 + sn * .143, .715 + cs * .285 + sn * .140, .072 - cs * .072 - sn * .283, 0, 0,
        .213 - cs * .213 - sn * .787, .715 - cs * .715 + sn * .715, .072 + cs * .928 + sn * .072, 0, 0,
        0, 0, 0, 1, 0
      ], m);
    }
    final w = warmth * 40, t = tint * 40;
    m = _mul([1, 0, 0, 0, w, 0, 1, 0, 0, t, 0, 0, 1, 0, -w, 0, 0, 0, 1, 0], m);
    return m;
  }

  static List<double> _id() => [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];
  static List<double> _mul(List<double> a, List<double> b) {
    final r = List<double>.filled(20, 0);
    for (var i = 0; i < 4; i++) {
      for (var j = 0; j < 5; j++) {
        var v = j == 4 ? a[i * 5 + 4] : 0.0;
        for (var k = 0; k < 4; k++) {
          v += a[i * 5 + k] * b[k * 5 + j];
        }
        r[i * 5 + j] = v;
      }
    }
    return r;
  }
}

/// Effects offered in the Effects panel: id, label, whether it has a strength slider.
const effects = <(String, String, bool)>[
  ('autofix', 'Auto fix', false),
  ('gray', 'Greyscale', false),
  ('sepia', 'Sepia', true),
  ('invert', 'Negative', false),
  ('blur', 'Blur', true),
  ('sharpen', 'Sharpen', true),
  ('soften', 'Soften', true),
  ('emboss', 'Emboss', true),
  ('edges', 'Find edges', true),
  ('sketch', 'Sketch', true),
  ('pixelate', 'Pixelate', true),
  ('posterize', 'Posterize', true),
  ('vignette', 'Vignette', true),
  ('noise', 'Add noise', true),
  ('solarize', 'Solarize', true),
  ('threshold', 'Black & white', true),
];

/// One pixel operation, run in a background isolate. Returns PNG (or JPEG for opaque JPEG sources).
Uint8List imageOp(Map<String, dynamic> a) {
  final bytes = a['bytes'] as Uint8List;
  var im = img.decodeImage(bytes);
  if (im == null) throw Exception('Unsupported image');
  if (im.numChannels < 4 && (a['op'] == 'bgremove' || a['op'] == 'corners')) im = im.convert(numChannels: 4);
  final amt = (a['amount'] as num?)?.toDouble() ?? .5;
  switch (a['op']) {
    case 'rot90':
      im = img.copyRotate(im, angle: 90 * (a['turns'] as int));
    case 'flipH':
      im = img.flipHorizontal(im);
    case 'flipV':
      im = img.flipVertical(im);
    case 'crop':
      final x = ((a['l'] as double) * im.width).round().clamp(0, im.width - 1), y = ((a['t'] as double) * im.height).round().clamp(0, im.height - 1);
      final w = (((a['r'] as double) - (a['l'] as double)) * im.width).round().clamp(1, im.width - x);
      final h = (((a['b'] as double) - (a['t'] as double)) * im.height).round().clamp(1, im.height - y);
      im = img.copyCrop(im, x: x, y: y, width: w, height: h);
    case 'resize':
      final k = (a['scale'] as num).toDouble();
      im = img.copyResize(im, width: math.max(1, (im.width * k).round()), interpolation: img.Interpolation.cubic);
    case 'matrix':
      final m = (a['m'] as List).cast<double>();
      for (final p in im) {
        final r = p.r.toDouble(), g = p.g.toDouble(), b = p.b.toDouble(), al = p.a.toDouble();
        p
          ..r = (m[0] * r + m[1] * g + m[2] * b + m[3] * al + m[4]).clamp(0, 255)
          ..g = (m[5] * r + m[6] * g + m[7] * b + m[8] * al + m[9]).clamp(0, 255)
          ..b = (m[10] * r + m[11] * g + m[12] * b + m[13] * al + m[14]).clamp(0, 255);
      }
    case 'effect':
      im = _effect(im, a['name'] as String, amt);
    case 'bgremove':
      im = _removeBackground(im, ((a['tolerance'] as num?) ?? 40).toDouble());
    case 'corners':
      im = _roundCorners(im, amt);
    case 'border':
      im = _border(im, (a['width'] as num).toInt(), a['color'] as int);
  }
  final jpeg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && !im.hasAlpha;
  return Uint8List.fromList(jpeg ? img.encodeJpg(im, quality: 92) : img.encodePng(im));
}

img.Image _effect(img.Image im, String name, double t) {
  switch (name) {
    case 'autofix':
      return img.normalize(im, min: 0, max: 255);
    case 'gray':
      return img.grayscale(im);
    case 'sepia':
      return img.sepia(im, amount: t);
    case 'invert':
      return img.invert(im);
    case 'blur':
      return img.gaussianBlur(im, radius: math.max(1, (t * 12).round()));
    case 'sharpen':
      final k = t * 2;
      return img.convolution(im, filter: [0, -k, 0, -k, 1 + 4 * k, -k, 0, -k, 0]);
    case 'soften':
      return img.smooth(im, weight: 1 + (1 - t) * 6);
    case 'emboss':
      return img.emboss(im, amount: t);
    case 'edges':
      return img.sobel(im, amount: t);
    case 'sketch':
      return img.sketch(im, amount: t);
    case 'pixelate':
      return img.pixelate(im, size: math.max(2, (t * 40).round()));
    case 'posterize':
      return img.quantize(im, numberOfColors: math.max(2, (2 + (1 - t) * 30).round()));
    case 'vignette':
      return img.vignette(im, amount: t);
    case 'noise':
      return img.noise(im, t * 60);
    case 'solarize':
      return img.solarize(im, threshold: (255 * (1 - t)).round());
    case 'threshold':
      return img.luminanceThreshold(im, threshold: t);
  }
  return im;
}

/// Makes the dominant border colour (the background) transparent, with a soft edge.
img.Image _removeBackground(img.Image im, double tol) {
  final counts = <int, int>{};
  void count(img.Pixel p) {
    final k = ((p.r.toInt() >> 3) << 10) | ((p.g.toInt() >> 3) << 5) | (p.b.toInt() >> 3);
    counts[k] = (counts[k] ?? 0) + 1;
  }

  for (var x = 0; x < im.width; x++) {
    count(im.getPixel(x, 0));
    count(im.getPixel(x, im.height - 1));
  }
  for (var y = 0; y < im.height; y++) {
    count(im.getPixel(0, y));
    count(im.getPixel(im.width - 1, y));
  }
  final k = counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  final br = ((k >> 10) & 31) * 8 + 4, bg = ((k >> 5) & 31) * 8 + 4, bb = (k & 31) * 8 + 4;
  for (final p in im) {
    final d = math.sqrt(math.pow(p.r - br, 2) + math.pow(p.g - bg, 2) + math.pow(p.b - bb, 2));
    if (d < tol) {
      p.a = 0;
    } else if (d < tol * 1.6) {
      p.a = (p.a * (d - tol) / (tol * .6)).clamp(0, 255);
    }
  }
  return im;
}

img.Image _roundCorners(img.Image im, double t) {
  final r = t * math.min(im.width, im.height) / 2;
  for (final p in im) {
    final x = p.x + .5, y = p.y + .5;
    final cx = x < r ? r : (x > im.width - r ? im.width - r : x);
    final cy = y < r ? r : (y > im.height - r ? im.height - r : y);
    final d = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy));
    if (d > r) {
      p.a = 0;
    } else if (d > r - 1) {
      p.a = p.a * (r - d);
    }
  }
  return im;
}

img.Image _border(img.Image im, int w, int argb) {
  final c = img.ColorRgba8((argb >> 16) & 255, (argb >> 8) & 255, argb & 255, (argb >> 24) & 255);
  final out = img.Image(width: im.width + 2 * w, height: im.height + 2 * w, numChannels: 4);
  img.fill(out, color: c);
  img.compositeImage(out, im, dstX: w, dstY: w);
  return out;
}

Future<Uint8List> runOp(Uint8List bytes, String op, [Map<String, dynamic> extra = const {}]) => compute(imageOp, {'bytes': bytes, 'op': op, ...extra});

/// Downscaled copy for fast effect previews.
Future<Uint8List> previewBytes(ui.Image src, {int maxSide = 900}) async {
  final k = math.min(1.0, maxSide / math.max(src.width, src.height));
  final w = math.max(1, (src.width * k).round()), h = math.max(1, (src.height * k).round());
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawImageRect(src, Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()), Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..filterQuality = FilterQuality.medium);
  final out = await rec.endRecording().toImage(w, h);
  final bd = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  return bd!.buffer.asUint8List();
}

/// One paint stroke on an image, in image pixel coordinates.
class Stroke {
  Stroke(this.color, this.size, this.erase);
  final Color color;
  final double size;
  final bool erase;
  final List<Offset> pts = [];
}

/// Bakes strokes into the image (eraser makes pixels transparent). Returns PNG bytes.
Future<Uint8List> bakeStrokes(ui.Image src, List<Stroke> strokes) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final full = Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble());
  c.saveLayer(full, Paint());
  c.drawImage(src, Offset.zero, Paint());
  for (final s in strokes) {
    final paint = Paint()
      ..color = s.erase ? const Color(0xFF000000) : s.color
      ..strokeWidth = s.size
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..blendMode = s.erase ? BlendMode.clear : BlendMode.srcOver;
    if (s.pts.length == 1) {
      c.drawCircle(s.pts.first, s.size / 2, paint..style = PaintingStyle.fill);
    } else {
      final path = Path()..moveTo(s.pts.first.dx, s.pts.first.dy);
      for (final q in s.pts.skip(1)) {
        path.lineTo(q.dx, q.dy);
      }
      c.drawPath(path, paint);
    }
  }
  c.restore();
  final out = await rec.endRecording().toImage(src.width, src.height);
  final bd = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  return bd!.buffer.asUint8List();
}
