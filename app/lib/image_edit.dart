import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

/// Non-destructive image adjustments, applied to the original pixels in this order:
/// rotate/flip, crop (normalised, in the rotated orientation), colour, filter.
class ImgParams {
  ImgParams({this.crop = const Rect.fromLTRB(0, 0, 1, 1), this.turns = 0, this.flipH = false, this.flipV = false,
      this.bright = 1, this.contrast = 1, this.sat = 1, this.filter = 'none'});
  Rect crop;
  int turns;
  bool flipH, flipV;
  double bright, contrast, sat;
  String filter; // none, gray, sepia, invert

  ImgParams copy() => ImgParams(crop: crop, turns: turns, flipH: flipH, flipV: flipV, bright: bright, contrast: contrast, sat: sat, filter: filter);
  bool get isIdentity =>
      crop == const Rect.fromLTRB(0, 0, 1, 1) && turns % 4 == 0 && !flipH && !flipV && bright == 1 && contrast == 1 && sat == 1 && filter == 'none';

  Map<String, dynamic> toMap() => {
        'l': crop.left, 't': crop.top, 'r': crop.right, 'b': crop.bottom, 'turns': turns, 'fh': flipH, 'fv': flipV,
        'br': bright, 'co': contrast, 'sa': sat, 'fi': filter,
      };
}

/// Runs in a background isolate.
Uint8List processImage(Map<String, dynamic> a) {
  final src = img.decodeImage(a['bytes'] as Uint8List);
  if (src == null) throw Exception('Unsupported image');
  var im = src;
  final turns = (a['turns'] as int) % 4;
  if (turns != 0) im = img.copyRotate(im, angle: 90 * turns);
  if (a['fh'] == true) im = img.flipHorizontal(im);
  if (a['fv'] == true) im = img.flipVertical(im);
  final l = (a['l'] as double), t = (a['t'] as double), r = (a['r'] as double), b = (a['b'] as double);
  if (l > 0 || t > 0 || r < 1 || b < 1) {
    final x = (l * im.width).round().clamp(0, im.width - 1), y = (t * im.height).round().clamp(0, im.height - 1);
    final w = ((r - l) * im.width).round().clamp(1, im.width - x), h = ((b - t) * im.height).round().clamp(1, im.height - y);
    im = img.copyCrop(im, x: x, y: y, width: w, height: h);
  }
  final br = a['br'] as double, co = a['co'] as double, sa = a['sa'] as double;
  if (br != 1 || co != 1 || sa != 1) im = img.adjustColor(im, brightness: br, contrast: co, saturation: sa);
  switch (a['fi']) {
    case 'gray':
      im = img.grayscale(im);
    case 'sepia':
      im = img.sepia(im);
    case 'invert':
      im = img.invert(im);
  }
  final jpeg = a['jpeg'] == true && !im.hasAlpha;
  return Uint8List.fromList(jpeg ? img.encodeJpg(im, quality: 92) : img.encodePng(im));
}

Future<Uint8List> applyParams(Uint8List original, ImgParams p) {
  final isJpeg = original.length > 3 && original[0] == 0xFF && original[1] == 0xD8;
  return compute(processImage, {'bytes': original, 'jpeg': isJpeg, ...p.toMap()});
}

/// Colour matrix approximating the adjustments, for a live preview.
List<double> previewMatrix(ImgParams p) {
  List<double> mul(List<double> a, List<double> b) {
    // 4x5 matrices (row-major) composed as a∘b
    final r = List<double>.filled(20, 0);
    for (var i = 0; i < 4; i++) {
      for (var j = 0; j < 5; j++) {
        var v = j == 4 ? a[i * 5 + 4] : 0.0;
        for (var k = 0; k < 4; k++) {
          v += a[i * 5 + k] * (j == 4 ? b[k * 5 + 4] : b[k * 5 + j]);
        }
        r[i * 5 + j] = v;
      }
    }
    return r;
  }

  const id = <double>[1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];
  var m = List<double>.of(id);
  final b = p.bright, c = p.contrast, s = p.sat;
  m = mul([b, 0, 0, 0, 0, 0, b, 0, 0, 0, 0, 0, b, 0, 0, 0, 0, 0, 1, 0], m);
  final o = 128 * (1 - c);
  m = mul([c, 0, 0, 0, o, 0, c, 0, 0, o, 0, 0, c, 0, o, 0, 0, 0, 1, 0], m);
  const lr = .2126, lg = .7152, lb = .0722;
  m = mul([
    lr * (1 - s) + s, lg * (1 - s), lb * (1 - s), 0, 0,
    lr * (1 - s), lg * (1 - s) + s, lb * (1 - s), 0, 0,
    lr * (1 - s), lg * (1 - s), lb * (1 - s) + s, 0, 0,
    0, 0, 0, 1, 0
  ], m);
  switch (p.filter) {
    case 'gray':
      m = mul([lr, lg, lb, 0, 0, lr, lg, lb, 0, 0, lr, lg, lb, 0, 0, 0, 0, 0, 1, 0], m);
    case 'sepia':
      m = mul([.393, .769, .189, 0, 0, .349, .686, .168, 0, 0, .272, .534, .131, 0, 0, 0, 0, 0, 1, 0], m);
    case 'invert':
      m = mul([-1, 0, 0, 0, 255, 0, -1, 0, 0, 255, 0, 0, -1, 0, 255, 0, 0, 0, 1, 0], m);
  }
  return m;
}

/// Full-screen style editor. Returns the new parameters (and opacity) or null when cancelled.
class ImageEditor extends StatefulWidget {
  const ImageEditor({super.key, required this.original, required this.params, required this.opacity});
  final ui.Image original;
  final ImgParams params;
  final double opacity;
  @override
  State<ImageEditor> createState() => _ImageEditorState();
}

class _ImageEditorState extends State<ImageEditor> {
  late ImgParams p = widget.params.copy();
  late double opacity = widget.opacity;
  int? _drag; // which crop handle: 0..3 corners, 4 = move
  Rect _startCrop = Rect.zero;
  Offset _startPos = Offset.zero;

  Size get _oriented {
    final w = widget.original.width.toDouble(), h = widget.original.height.toDouble();
    return p.turns.isOdd ? Size(h, w) : Size(w, h);
  }

  Widget _orientedImage() {
    Widget child = RawImage(image: widget.original, fit: BoxFit.fill);
    child = RotatedBox(quarterTurns: p.turns % 4, child: child);
    if (p.flipH || p.flipV) {
      child = Transform(alignment: Alignment.center, transform: Matrix4.diagonal3Values(p.flipH ? -1 : 1, p.flipV ? -1 : 1, 1), child: child);
    }
    return ColorFiltered(colorFilter: ColorFilter.matrix(previewMatrix(p)), child: child);
  }

  void _rotate(int d) => setState(() {
        final c = p.crop;
        // keep the crop on the same part of the picture
        p.crop = d > 0 ? Rect.fromLTRB(1 - c.bottom, c.left, 1 - c.top, c.right) : Rect.fromLTRB(c.top, 1 - c.right, c.bottom, 1 - c.left);
        p.turns = (p.turns + d) % 4;
      });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget slider(String label, double v, double min, double max, void Function(double) on) => Row(children: [
          SizedBox(width: 92, child: Text(label)),
          Expanded(child: Slider(value: v.clamp(min, max), min: min, max: max, onChanged: (x) => setState(() => on(x)))),
          SizedBox(width: 44, child: Text('${((v - (label == 'Opacity' ? 0 : 1)) * 100).round()}${label == 'Opacity' ? '%' : ''}', textAlign: TextAlign.right)),
        ]);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980, maxHeight: 760),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth > 720;
            final preview = LayoutBuilder(builder: (context, area) {
              final o = _oriented, k = (area.maxWidth / o.width).clamp(0.0, area.maxHeight / o.height);
              final w = o.width * k, h = o.height * k;
              final cr = Rect.fromLTRB(p.crop.left * w, p.crop.top * h, p.crop.right * w, p.crop.bottom * h);
              Widget handle(int i, Offset at) => Positioned(
                    left: at.dx - 12,
                    top: at.dy - 12,
                    child: GestureDetector(
                      onPanStart: (d) {
                        _drag = i;
                        _startCrop = p.crop;
                        _startPos = d.globalPosition;
                      },
                      onPanUpdate: (d) => _dragCrop(d.globalPosition, w, h),
                      child: Container(width: 24, height: 24, decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, border: Border.all(color: scheme.primary, width: 3))),
                    ),
                  );
              return Center(
                child: SizedBox(
                  width: w,
                  height: h,
                  child: Stack(clipBehavior: Clip.none, children: [
                    Positioned.fill(child: Opacity(opacity: opacity.clamp(.15, 1), child: _orientedImage())),
                    // dim outside the crop
                    Positioned.fill(child: CustomPaint(painter: _CropShade(cr))),
                    Positioned.fromRect(
                      rect: cr,
                      child: GestureDetector(
                        onPanStart: (d) {
                          _drag = 4;
                          _startCrop = p.crop;
                          _startPos = d.globalPosition;
                        },
                        onPanUpdate: (d) => _dragCrop(d.globalPosition, w, h),
                        child: Container(decoration: BoxDecoration(border: Border.all(color: Colors.white, width: 2))),
                      ),
                    ),
                    handle(0, cr.topLeft),
                    handle(1, cr.topRight),
                    handle(2, cr.bottomRight),
                    handle(3, cr.bottomLeft),
                  ]),
                ),
              );
            });
            final controls = SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 4, children: [
                  IconButton(tooltip: 'Rotate left', onPressed: () => _rotate(3), icon: const Icon(Icons.rotate_left)),
                  IconButton(tooltip: 'Rotate right', onPressed: () => _rotate(1), icon: const Icon(Icons.rotate_right)),
                  IconButton(tooltip: 'Flip horizontally', onPressed: () => setState(() => p.flipH = !p.flipH), icon: const Icon(Icons.flip)),
                  IconButton(
                      tooltip: 'Flip vertically',
                      onPressed: () => setState(() => p.flipV = !p.flipV),
                      icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.flip))),
                  IconButton(tooltip: 'Reset crop', onPressed: () => setState(() => p.crop = const Rect.fromLTRB(0, 0, 1, 1)), icon: const Icon(Icons.crop_free)),
                ]),
                const SizedBox(height: 8),
                slider('Brightness', p.bright, .3, 1.7, (v) => p.bright = v),
                slider('Contrast', p.contrast, .3, 1.7, (v) => p.contrast = v),
                slider('Saturation', p.sat, 0, 2, (v) => p.sat = v),
                slider('Opacity', opacity, .1, 1, (v) => opacity = v),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  for (final f in const [('none', 'Original'), ('gray', 'Greyscale'), ('sepia', 'Sepia'), ('invert', 'Invert')])
                    ChoiceChip(label: Text(f.$2), selected: p.filter == f.$1, onSelected: (_) => setState(() => p.filter = f.$1)),
                ]),
                const SizedBox(height: 12),
                TextButton.icon(
                    onPressed: () => setState(() {
                          p = ImgParams();
                          opacity = 1;
                        }),
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('Reset all')),
              ]),
            );
            return Column(children: [
              Row(children: [
                Text('Edit image', style: Theme.of(context).textTheme.titleLarge),
                const Spacer(),
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: () => Navigator.pop(context, (p, opacity)), child: const Text('Apply')),
              ]),
              const SizedBox(height: 12),
              Expanded(
                child: wide
                    ? Row(children: [Expanded(flex: 3, child: preview), const SizedBox(width: 16), SizedBox(width: 320, child: controls)])
                    : Column(children: [Expanded(child: preview), const SizedBox(height: 12), SizedBox(height: 260, child: controls)]),
              ),
            ]);
          }),
        ),
      ),
    );
  }

  void _dragCrop(Offset pos, double w, double h) {
    final d = pos - _startPos, dx = d.dx / w, dy = d.dy / h, c = _startCrop;
    const minSize = .05;
    Rect r;
    switch (_drag) {
      case 0:
        r = Rect.fromLTRB((c.left + dx).clamp(0, c.right - minSize), (c.top + dy).clamp(0, c.bottom - minSize), c.right, c.bottom);
      case 1:
        r = Rect.fromLTRB(c.left, (c.top + dy).clamp(0, c.bottom - minSize), (c.right + dx).clamp(c.left + minSize, 1), c.bottom);
      case 2:
        r = Rect.fromLTRB(c.left, c.top, (c.right + dx).clamp(c.left + minSize, 1), (c.bottom + dy).clamp(c.top + minSize, 1));
      case 3:
        r = Rect.fromLTRB((c.left + dx).clamp(0, c.right - minSize), c.top, c.right, (c.bottom + dy).clamp(c.top + minSize, 1));
      default:
        final mx = dx.clamp(-c.left, 1 - c.right), my = dy.clamp(-c.top, 1 - c.bottom);
        r = c.shift(Offset(mx, my));
    }
    setState(() => p.crop = r);
  }
}

class _CropShade extends CustomPainter {
  _CropShade(this.crop);
  final Rect crop;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(crop);
    canvas.drawPath(path, Paint()..color = const Color(0x88000000));
  }

  @override
  bool shouldRepaint(covariant _CropShade old) => old.crop != crop;
}
