import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:basic_utils/basic_utils.dart' as bu;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:pointycastle/asymmetric/api.dart' show RSAPrivateKey, RSAPublicKey;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

// ===========================================================================
// Saved signatures and initials (pictures you place on the page)
// ===========================================================================

class SavedSig {
  SavedSig({required this.id, required this.kind, required this.label, required this.png});
  final String id;
  final String kind; // 'sig' or 'init'
  String label;
  final Uint8List png;

  Map<String, dynamic> toJson() => {'id': id, 'kind': kind, 'label': label, 'png': base64Encode(png)};
  static SavedSig fromJson(Map<String, dynamic> j) =>
      SavedSig(id: j['id'] as String, kind: j['kind'] as String? ?? 'sig', label: j['label'] as String? ?? '', png: base64Decode(j['png'] as String));
}

class SignatureStore {
  static Future<List<SavedSig>> load() async {
    final p = await SharedPreferences.getInstance();
    var list = [for (final s in p.getStringList('sigStore') ?? const <String>[]) SavedSig.fromJson(jsonDecode(s) as Map<String, dynamic>)];
    // bring over signatures saved by earlier versions
    final old = p.getStringList('signatures');
    if (old != null && old.isNotEmpty) {
      var n = 0;
      list = [
        ...list,
        for (final b in old) SavedSig(id: 'old${DateTime.now().microsecondsSinceEpoch}${n++}', kind: 'sig', label: 'Signature', png: base64Decode(b)),
      ];
      await p.remove('signatures');
      await save(list);
    }
    return list;
  }

  static Future<void> save(List<SavedSig> list) async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList('sigStore', [for (final s in list) jsonEncode(s.toJson())]);
  }

  static Future<String?> defaultId(String kind) async => (await SharedPreferences.getInstance()).getString('sigDefault_$kind');
  static Future<void> setDefault(String kind, String id) async => (await SharedPreferences.getInstance()).setString('sigDefault_$kind', id);

  /// The default signature (or initials), else the newest one.
  static Future<SavedSig?> preferred(String kind) async {
    final all = (await load()).where((s) => s.kind == kind).toList();
    if (all.isEmpty) return null;
    final d = await defaultId(kind);
    return all.firstWhere((s) => s.id == d, orElse: () => all.first);
  }

  static Future<SavedSig> add(Uint8List png, String kind, String label) async {
    final list = await load();
    final s = SavedSig(id: 's${DateTime.now().microsecondsSinceEpoch}', kind: kind, label: label, png: png);
    list.insert(0, s);
    await save(list);
    if (await defaultId(kind) == null) await setDefault(kind, s.id);
    return s;
  }

  static Future<void> remove(String id) async {
    final list = await load()
      ..removeWhere((s) => s.id == id);
    await save(list);
  }
}

// ---------- making signature pictures ----------

class _InkPainter extends CustomPainter {
  _InkPainter(this.strokes, this.color, this.width);
  final List<List<Offset>> strokes;
  final Color color;
  final double width;

  @override
  void paint(Canvas c, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final s in strokes) {
      if (s.length == 1) {
        c.drawCircle(s.first, width / 2, p..style = PaintingStyle.fill);
        p.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()..moveTo(s.first.dx, s.first.dy);
      for (var i = 1; i < s.length - 1; i++) {
        final m = (s[i] + s[i + 1]) / 2;
        path.quadraticBezierTo(s[i].dx, s[i].dy, m.dx, m.dy);
      }
      path.lineTo(s.last.dx, s.last.dy);
      c.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

Future<Uint8List> _picture(Rect r, void Function(Canvas c) draw) async {
  const k = 3.0;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec)
    ..scale(k)
    ..translate(-r.left, -r.top);
  draw(c);
  final im = await rec.endRecording().toImage((r.width * k).ceil(), (r.height * k).ceil());
  final bd = await im.toByteData(format: ui.ImageByteFormat.png);
  im.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List?> strokesToPng(List<List<Offset>> strokes, Color color, double width) async {
  final all = strokes.expand((e) => e).toList();
  if (all.isEmpty) return null;
  var r = Rect.fromPoints(all.first, all.first);
  for (final p in all) {
    r = r.expandToInclude(Rect.fromPoints(p, p));
  }
  return _picture(r.inflate(width + 4), (c) => _InkPainter(strokes, color, width).paint(c, r.size));
}

const sigFonts = [('GreatVibes', 'Elegant'), ('DancingScript', 'Flowing'), ('Caveat', 'Handwritten')];

Future<Uint8List?> textToPng(String text, String family, Color color) async {
  if (text.trim().isEmpty) return null;
  final tp = TextPainter(
      text: TextSpan(text: text.trim(), style: TextStyle(fontFamily: family, fontSize: 64, color: color)), textDirection: TextDirection.ltr)
    ..layout();
  final r = (Offset.zero & tp.size).inflate(6);
  return _picture(r, (c) => tp.paint(c, Offset.zero));
}

/// An imported signature: turned upright, paper made transparent (unless it
/// should stay), trimmed to the ink. A picture that is transparent already keeps
/// its own transparency. [strength] 0–1: how faint a mark still counts as ink.
/// Null: nothing found, or not a picture this can read.
Uint8List? cleanSignatureImage(Uint8List bytes, {bool removePaper = true, double strength = .5, int turns = 0}) {
  img.Image? im;
  try {
    im = img.decodeImage(bytes);
  } catch (_) {}
  if (im == null) return null;
  im = img.bakeOrientation(im); // phone photos are stored sideways
  final longest = math.max(im.width, im.height);
  if (longest > 1600) im = im.width >= im.height ? img.copyResize(im, width: 1600, interpolation: img.Interpolation.average) : img.copyResize(im, height: 1600, interpolation: img.Interpolation.average);
  if (turns % 4 != 0) im = img.copyRotate(im, angle: 90 * (turns % 4));
  im = im.convert(format: img.Format.uint8, numChannels: 4, alpha: im.hasAlpha ? null : 255);
  final w = im.width, h = im.height;
  var clear = 0;
  for (final p in im) {
    if (p.a < 128) clear++;
  }
  final cutOut = clear > w * h * .02;
  if (!cutOut && !removePaper) return img.encodePng(im);

  final out = img.Image(width: w, height: h, numChannels: 4);
  if (cutOut) {
    for (final p in im) {
      if (p.a > 0) out.setPixelRgba(p.x, p.y, p.r, p.g, p.b, p.a);
    }
  } else {
    // Brightness of the paper around each spot, so that shadows and uneven light go too.
    final lum = Float32List(w * h);
    for (final p in im) {
      lum[p.y * w + p.x] = img.getLuminance(p).toDouble();
    }
    final cell = math.max(8, (math.max(w, h) / 14).ceil()), cw = (w / cell).ceil(), chh = (h / cell).ceil();
    final paper = List<double>.filled(cw * chh, 0);
    for (var cy = 0; cy < chh; cy++) {
      for (var cx = 0; cx < cw; cx++) {
        final v = <double>[
          for (var y = cy * cell; y < math.min(h, (cy + 1) * cell); y += 2)
            for (var x = cx * cell; x < math.min(w, (cx + 1) * cell); x += 2) lum[y * w + x]
        ]..sort();
        paper[cy * cw + cx] = v[(v.length * .85).floor().clamp(0, v.length - 1)];
      }
    }
    // a spot filled with ink takes its paper from its neighbours
    final near = [
      for (var cy = 0; cy < chh; cy++)
        for (var cx = 0; cx < cw; cx++)
          () {
            final v = <double>[
              for (var y = math.max(0, cy - 1); y <= math.min(chh - 1, cy + 1); y++)
                for (var x = math.max(0, cx - 1); x <= math.min(cw - 1, cx + 1); x++) paper[y * cw + x]
            ]..sort();
            return math.max(paper[cy * cw + cx], v[v.length ~/ 2]);
          }()
    ];
    double paperAt(int x, int y) {
      final fx = ((x + .5) / cell - .5).clamp(0.0, cw - 1.0), fy = ((y + .5) / cell - .5).clamp(0.0, chh - 1.0);
      final x0 = fx.floor(), y0 = fy.floor(), x1 = math.min(cw - 1, x0 + 1), y1 = math.min(chh - 1, y0 + 1), tx = fx - x0, ty = fy - y0;
      final a = near[y0 * cw + x0] * (1 - tx) + near[y0 * cw + x1] * tx, b = near[y1 * cw + x0] * (1 - tx) + near[y1 * cw + x1] * tx;
      return math.max(1, a * (1 - ty) + b * ty);
    }

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        lum[y * w + x] /= paperAt(x, y); // 1 = paper
      }
    }
    final sorted = [for (var i = 0; i < lum.length; i += 3) lum[i]]..sort();
    final ink = math.min(sorted[(sorted.length * .005).floor()], .85);
    if (sorted[(sorted.length * .0005).floor()] > .85) return null; // a blank sheet
    final cut = ink + (1 - ink) * (.5 + .45 * strength.clamp(0.0, 1.0));
    for (final p in im) {
      final l = lum[p.y * w + p.x];
      if (l >= cut) continue;
      final a = ((cut - l) / math.max(.01, cut - ink) * 255 * 1.6).clamp(0, 255).toInt();
      if (a > 0) out.setPixelRgba(p.x, p.y, p.r, p.g, p.b, a);
    }
  }
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (final p in out) {
    if (p.a <= 40) continue;
    minX = math.min(minX, p.x);
    maxX = math.max(maxX, p.x);
    minY = math.min(minY, p.y);
    maxY = math.max(maxY, p.y);
  }
  if (maxX < 0) return null;
  const pad = 6;
  final x0 = math.max(0, minX - pad), y0 = math.max(0, minY - pad);
  return img.encodePng(img.copyCrop(out, x: x0, y: y0, width: math.min(w, maxX + pad + 1) - x0, height: math.min(h, maxY + pad + 1) - y0));
}

Uint8List? _cleanJob((Uint8List, bool, double, int) j) => cleanSignatureImage(j.$1, removePaper: j.$2, strength: j.$3, turns: j.$4);

/// Pictures the app can't read by itself (HEIC and the like), as PNG by way of the system.
Future<Uint8List?> _viaSystem(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final im = (await codec.getNextFrame()).image;
    final bd = await im.toByteData(format: ui.ImageByteFormat.png);
    im.dispose();
    codec.dispose();
    return bd?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}

bool _readable(Uint8List b) {
  try {
    return img.findDecoderForData(b) != null;
  } catch (_) {
    return false;
  }
}

/// Create a signature or initials: draw, type or import a picture. With
/// [importImage] it asks for the picture at once; [image] is one already read.
Future<SavedSig?> createSignatureDialog(BuildContext context, {String kind = 'sig', Color accent = const Color(0xFFD6342C), bool importImage = false, Uint8List? image}) {
  return showDialog<SavedSig>(context: context, builder: (_) => _CreateSig(kind: kind, accent: accent, importImage: importImage, image: image));
}

class _CreateSig extends StatefulWidget {
  const _CreateSig({required this.kind, required this.accent, this.importImage = false, this.image});
  final bool importImage;
  final Uint8List? image;
  final String kind;
  final Color accent;
  @override
  State<_CreateSig> createState() => _CreateSigState();
}

class _CreateSigState extends State<_CreateSig> with SingleTickerProviderStateMixin {
  late final TabController tabs = TabController(length: 3, vsync: this, initialIndex: widget.importImage || widget.image != null ? 2 : 0);
  late String kind = widget.kind;
  final strokes = <List<Offset>>[];
  Color ink = const Color(0xFF111111);
  double width = 3;
  final name = TextEditingController();
  String font = sigFonts.first.$1;
  Uint8List? source, upload; // the picture as chosen, and as it will be saved
  bool removePaper = true;
  double strength = .5;
  int turns = 0, _job = 0;
  String? problem;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.image != null) {
      _use(widget.image!);
    } else if (widget.importImage) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _pick());
    }
  }

  @override
  void dispose() {
    tabs.dispose();
    name.dispose();
    super.dispose();
  }

  static const inks = [Color(0xFF111111), Color(0xFF0B3D91), Color(0xFF1565C0)];

  Future<void> _save() async {
    setState(() => busy = true);
    Uint8List? png;
    switch (tabs.index) {
      case 0:
        png = await strokesToPng(strokes, ink, width);
      case 1:
        png = await textToPng(name.text, font, ink);
      default:
        png = upload;
    }
    if (png == null) {
      setState(() => busy = false);
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Nothing to save yet')));
      return;
    }
    final label = tabs.index == 1 && name.text.trim().isNotEmpty ? name.text.trim() : (kind == 'sig' ? 'Signature' : 'Initials');
    final s = await SignatureStore.add(png, kind, label);
    if (mounted) Navigator.pop(context, s);
  }

  Future<void> _pick() async {
    Uint8List? b;
    try {
      final f = await FilePicker.pickFile(type: FileType.image);
      if (f == null) return;
      b = await f.readAsBytes();
    } catch (_) {}
    if (!mounted) return;
    if (b == null || b.isEmpty) return setState(() => problem = 'The picture couldn’t be opened.');
    await _use(b);
  }

  Future<void> _use(Uint8List b) async {
    setState(() {
      busy = true;
      problem = null;
    });
    final ok = _readable(b) ? b : await _viaSystem(b);
    if (!mounted) return;
    if (ok == null) {
      return setState(() {
        busy = false;
        source = upload = null;
        problem = 'This kind of picture can’t be read here. Try a PNG or JPG.';
      });
    }
    source = ok;
    turns = 0;
    await _clean();
  }

  Future<void> _clean() async {
    final src = source;
    if (src == null) return;
    final n = ++_job;
    setState(() => busy = true);
    Uint8List? r;
    try {
      r = await compute(_cleanJob, (src, removePaper, strength, turns));
    } catch (_) {}
    if (!mounted || n != _job) return; // changed again meanwhile
    setState(() {
      busy = false;
      upload = r;
      problem = r != null ? null : (removePaper ? 'No signature found on this picture. Switch off “Remove background” to use it as it is.' : 'This picture couldn’t be read.');
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(kind == 'sig' ? 'New signature' : 'New initials'),
      content: SizedBox(
        width: 520,
        height: 380,
        child: Column(children: [
          Align(
            alignment: Alignment.centerLeft,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [ButtonSegment(value: 'sig', label: Text('Signature')), ButtonSegment(value: 'init', label: Text('Initials'))],
                selected: {kind},
                onSelectionChanged: (v) => setState(() => kind = v.first),
              ),
            ),
          ),
          TabBar(controller: tabs, onTap: (_) => setState(() {}), tabs: const [
            Tab(icon: Icon(Icons.gesture), text: 'Draw'),
            Tab(icon: Icon(Icons.keyboard_outlined), text: 'Type'),
            Tab(icon: Icon(Icons.image_outlined), text: 'Import image'),
          ]),
          const SizedBox(height: 10),
          Expanded(
            child: TabBarView(controller: tabs, physics: const NeverScrollableScrollPhysics(), children: [
              // draw
              Column(children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(10)),
                    child: ClipRect(
                      child: Stack(children: [
                        Positioned(left: 20, right: 20, bottom: 40, child: Container(height: 1, color: Colors.black12)),
                        GestureDetector(
                          onPanStart: (d) => setState(() => strokes.add([d.localPosition])),
                          onPanUpdate: (d) => setState(() => strokes.last.add(d.localPosition)),
                          child: CustomPaint(painter: _InkPainter(strokes, ink, width), size: Size.infinite),
                        ),
                      ]),
                    ),
                  ),
                ),
                Row(children: [
                  for (final c in inks) _dot(c),
                  const SizedBox(width: 8),
                  const Text('Pen'),
                  SizedBox(width: 130, child: Slider(min: 1.5, max: 6, value: width, onChanged: (v) => setState(() => width = v))),
                  const Spacer(),
                  TextButton(onPressed: () => setState(strokes.clear), child: const Text('Clear')),
                ]),
              ]),
              // type
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(
                  controller: name,
                  autofocus: false,
                  decoration: InputDecoration(labelText: kind == 'sig' ? 'Your name' : 'Your initials', border: const OutlineInputBorder()),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(children: [
                    for (final (f, label) in sigFonts)
                      RadioListTile<String>(
                        value: f,
                        groupValue: font,
                        onChanged: (v) => setState(() => font = v!),
                        title: Text(name.text.isEmpty ? (kind == 'sig' ? 'Your Name' : 'YN') : name.text,
                            style: TextStyle(fontFamily: f, fontSize: 34, color: ink), maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(label),
                      ),
                  ]),
                ),
                Row(children: [for (final c in inks) _dot(c)]),
              ]),
              // import
              Column(children: [
                Expanded(
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(10)),
                    child: Stack(alignment: Alignment.center, children: [
                      if (upload != null)
                        Padding(padding: const EdgeInsets.all(12), child: Image.memory(upload!, key: const ValueKey('sigImport'), gaplessPlayback: true))
                      else if (!busy)
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(problem ?? 'Use a picture of your signature, initials or company stamp:\na PNG, a scan, or a photo of it on paper.',
                              textAlign: TextAlign.center, style: TextStyle(color: problem == null ? Colors.black54 : widget.accent)),
                        ),
                      if (busy) const CircularProgressIndicator(),
                    ]),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.center, children: [
                  OutlinedButton.icon(onPressed: _pick, icon: const Icon(Icons.upload_file, size: 18), label: Text(source == null ? 'Choose picture…' : 'Another…')),
                  if (source != null) ...[
                    FilterChip(
                        label: const Text('Remove background'),
                        selected: removePaper,
                        onSelected: (v) {
                          removePaper = v;
                          _clean();
                        }),
                    IconButton(
                        tooltip: 'Turn',
                        onPressed: () {
                          turns++;
                          _clean();
                        },
                        icon: const Icon(Icons.rotate_90_degrees_cw_outlined)),
                    if (removePaper)
                      Tooltip(
                        message: 'Left: only strong ink. Right: faint lines too.',
                        child: SizedBox(
                            width: 120, child: Slider(value: strength, onChanged: (v) => setState(() => strength = v), onChangeEnd: (_) => _clean())),
                      ),
                  ],
                ]),
              ]),
            ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: busy || tabs.index == 2 && upload == null ? null : _save, style: FilledButton.styleFrom(backgroundColor: widget.accent), child: const Text('Save')),
      ],
    );
  }

  Widget _dot(Color c) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => setState(() => ink = c),
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: ink == c ? widget.accent : Colors.black26, width: ink == c ? 3 : 1)),
          ),
        ),
      );
}

/// Pick, add, rename, delete and set the default signature and initials.
Future<SavedSig?> manageSignaturesDialog(BuildContext context, {Color accent = const Color(0xFFD6342C)}) {
  return showDialog<SavedSig>(context: context, builder: (_) => _ManageSigs(accent: accent));
}

class _ManageSigs extends StatefulWidget {
  const _ManageSigs({required this.accent});
  final Color accent;
  @override
  State<_ManageSigs> createState() => _ManageSigsState();
}

class _ManageSigsState extends State<_ManageSigs> {
  List<SavedSig> all = [];
  String? defSig, defInit;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final a = await SignatureStore.load();
    final ds = await SignatureStore.defaultId('sig'), di = await SignatureStore.defaultId('init');
    if (mounted) {
      setState(() {
        all = a;
        defSig = ds;
        defInit = di;
      });
    }
  }

  Widget _section(String kind, String title) {
    final list = all.where((s) => s.kind == kind).toList();
    final def = kind == 'sig' ? defSig : defInit;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        const Spacer(),
        TextButton.icon(
          onPressed: () async {
            final s = await createSignatureDialog(context, kind: kind, accent: widget.accent, importImage: true);
            if (s != null) _load();
          },
          icon: const Icon(Icons.image_outlined),
          label: const Text('Import'),
        ),
        TextButton.icon(
          onPressed: () async {
            final s = await createSignatureDialog(context, kind: kind, accent: widget.accent);
            if (s != null) _load();
          },
          icon: const Icon(Icons.add),
          label: const Text('New'),
        ),
      ]),
      if (list.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('None saved yet')),
      Wrap(spacing: 10, runSpacing: 10, children: [
        for (final s in list)
          Container(
            width: 200,
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: (s.id == def || (def == null && s == list.first)) ? widget.accent : Colors.black26, width: s.id == def ? 2 : 1)),
            child: Column(children: [
              InkWell(
                onTap: () => Navigator.pop(context, s),
                child: SizedBox(height: 70, child: Padding(padding: const EdgeInsets.all(6), child: Image.memory(s.png))),
              ),
              Row(children: [
                const SizedBox(width: 8),
                Expanded(child: Text(s.id == def ? '${s.label} · default' : s.label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.black87))),
                if (s.id != def)
                  IconButton(
                      tooltip: 'Make default',
                      iconSize: 18,
                      onPressed: () async {
                        await SignatureStore.setDefault(kind, s.id);
                        _load();
                      },
                      icon: const Icon(Icons.star_border, color: Colors.black54)),
                IconButton(
                    tooltip: 'Delete',
                    iconSize: 18,
                    onPressed: () async {
                      await SignatureStore.remove(s.id);
                      _load();
                    },
                    icon: const Icon(Icons.delete_outline, color: Colors.black54)),
              ]),
            ]),
          ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('My signatures'),
      content: SizedBox(
        width: 660,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Saved on this device. Click one to place it on the page.', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            _section('sig', 'Signatures'),
            const Divider(height: 28),
            _section('init', 'Initials'),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

// ===========================================================================
// Digital IDs (certificates) for cryptographic signatures
// ===========================================================================

class DigitalId {
  DigitalId({required this.id, required this.name, required this.subject, required this.issuer, required this.validTo, required this.selfSigned, required this.pfx});
  final String id, name, subject, issuer;
  final DateTime validTo;
  final bool selfSigned;
  final Uint8List pfx; // PKCS#12, protected by the ID's own password

  bool get expired => validTo.isBefore(DateTime.now());
  String get validText => '${validTo.year}-${validTo.month.toString().padLeft(2, '0')}-${validTo.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'subject': subject, 'issuer': issuer, 'validTo': validTo.millisecondsSinceEpoch, 'self': selfSigned, 'pfx': base64Encode(pfx)};
  static DigitalId fromJson(Map<String, dynamic> j) => DigitalId(
      id: j['id'] as String,
      name: j['name'] as String? ?? '',
      subject: j['subject'] as String? ?? '',
      issuer: j['issuer'] as String? ?? '',
      validTo: DateTime.fromMillisecondsSinceEpoch(j['validTo'] as int? ?? 0),
      selfSigned: j['self'] as bool? ?? false,
      pfx: base64Decode(j['pfx'] as String));
}

class DigitalIds {
  static Future<List<DigitalId>> load() async {
    final p = await SharedPreferences.getInstance();
    return [for (final s in p.getStringList('digitalIds') ?? const <String>[]) DigitalId.fromJson(jsonDecode(s) as Map<String, dynamic>)];
  }

  static Future<void> _save(List<DigitalId> l) async =>
      (await SharedPreferences.getInstance()).setStringList('digitalIds', [for (final d in l) jsonEncode(d.toJson())]);

  /// Check the password opens the ID and read who it belongs to (throws if it doesn't).
  static DigitalId inspect(Uint8List pfx, String password, {bool selfSigned = false, String? name}) {
    final c = sf.PdfCertificate(pfx, password);
    String cn(String dn) => RegExp(r'CN=([^,]+)').firstMatch(dn)?.group(1)?.trim() ?? dn;
    return DigitalId(
        id: 'id${DateTime.now().microsecondsSinceEpoch}',
        name: name ?? cn(c.subjectName),
        subject: c.subjectName,
        issuer: c.issuerName,
        validTo: c.validTo,
        selfSigned: selfSigned || c.subjectName == c.issuerName,
        pfx: pfx);
  }

  static Future<DigitalId> add(DigitalId d) async {
    final l = await load()
      ..insert(0, d);
    await _save(l);
    return d;
  }

  static Future<void> remove(String id) async => _save((await load())..removeWhere((d) => d.id == id));
}

/// A new self-signed Digital ID (RSA 2048, SHA-256), as PKCS#12 bytes.
Uint8List makeSelfSignedId(Map<String, String> a) {
  final pair = bu.CryptoUtils.generateRSAKeyPair(keySize: 2048);
  final priv = pair.privateKey as RSAPrivateKey, pub = pair.publicKey as RSAPublicKey;
  final dn = {'CN': a['name']!, if ((a['org'] ?? '').isNotEmpty) 'O': a['org']!};
  final csr = bu.X509Utils.generateRsaCsrPem(dn, priv, pub);
  final serial = (DateTime.now().millisecondsSinceEpoch ~/ 1000 + math.Random.secure().nextInt(1 << 30)).toString();
  final cert = bu.X509Utils.generateSelfSignedCertificate(priv, csr, int.parse(a['days'] ?? '1825'),
      keyUsage: [bu.KeyUsage.DIGITAL_SIGNATURE, bu.KeyUsage.NON_REPUDIATION], serialNumber: serial, issuer: dn);
  return bu.Pkcs12Utils.generatePkcs12(bu.CryptoUtils.encodeRSAPrivateKeyToPem(priv), [cert], password: a['password'], friendlyName: a['name']);
}

/// Sign [pdf] with a Digital ID. With [bounds] the signature is visible there
/// (showing [appearance]); otherwise it is invisible. Must be the last change made.
Future<Uint8List> signPdf(Uint8List pdf,
    {required Uint8List pfx,
    required String password,
    int pageIndex = 0,
    Rect? bounds,
    Uint8List? appearance,
    String? name,
    String? reason,
    String? location,
    String? contact}) async {
  final doc = sf.PdfDocument(inputBytes: pdf);
  try {
    final page = doc.pages[pageIndex.clamp(0, doc.pages.count - 1)];
    final field = sf.PdfSignatureField(page, 'Signature${DateTime.now().millisecondsSinceEpoch}',
        bounds: bounds ?? Rect.zero,
        signature: sf.PdfSignature(
          certificate: sf.PdfCertificate(pfx, password),
          signedName: name,
          reason: (reason ?? '').isEmpty ? null : reason,
          locationInfo: (location ?? '').isEmpty ? null : location,
          contactInfo: (contact ?? '').isEmpty ? null : contact,
          digestAlgorithm: sf.DigestAlgorithm.sha256,
          cryptographicStandard: sf.CryptographicStandard.cades,
        ));
    if (bounds != null && appearance != null && bounds.width > 0 && bounds.height > 0) {
      field.appearance.normal.graphics!.drawImage(sf.PdfBitmap(appearance), Rect.fromLTWH(0, 0, bounds.width, bounds.height));
    }
    doc.form.fields.add(field);
    return Uint8List.fromList(await doc.save());
  } finally {
    doc.dispose();
  }
}

/// Settings chosen for one digital signing.
class SignRequest {
  SignRequest(this.id, this.password, this.reason, this.location, this.visible);
  final DigitalId id;
  final String password, reason, location;
  final bool visible;
}

/// Choose (or create / import) a Digital ID and the signing details.
Future<SignRequest?> digitalSignDialog(BuildContext context, {required bool hasVisible, Color accent = const Color(0xFFD6342C)}) =>
    showDialog<SignRequest>(context: context, builder: (_) => _SignDialog(hasVisible: hasVisible, accent: accent));

class _SignDialog extends StatefulWidget {
  const _SignDialog({required this.hasVisible, required this.accent});
  final bool hasVisible;
  final Color accent;
  @override
  State<_SignDialog> createState() => _SignDialogState();
}

class _SignDialogState extends State<_SignDialog> {
  List<DigitalId> ids = [];
  DigitalId? chosen;
  final pw = TextEditingController(), reason = TextEditingController(text: 'I approve this document'), location = TextEditingController();
  String? error;
  bool busy = false, visible = true;

  @override
  void initState() {
    super.initState();
    visible = widget.hasVisible;
    _load();
  }

  Future<void> _load() async {
    final l = await DigitalIds.load();
    if (!mounted) return;
    setState(() {
      ids = l;
      chosen = l.isEmpty ? null : (chosen != null ? l.firstWhere((d) => d.id == chosen!.id, orElse: () => l.first) : l.first);
    });
  }

  Future<void> _import() async {
    final f = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['pfx', 'p12']);
    if (f == null || !mounted) return;
    final bytes = await f.readAsBytes();
    if (!mounted) return;
    final p = await _askPassword(context, 'Password for ${f.name}');
    if (p == null) return;
    try {
      final d = DigitalIds.inspect(bytes, p);
      await DigitalIds.add(d);
      chosen = d;
      await _load();
    } catch (e) {
      setState(() => error = 'That file or password didn’t work ($e)');
    }
  }

  Future<void> _create() async {
    final r = await showDialog<Map<String, String>>(context: context, builder: (_) => const _NewIdDialog());
    if (r == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final pfx = await compute(makeSelfSignedId, r);
      final d = DigitalIds.inspect(pfx, r['password']!, selfSigned: true);
      await DigitalIds.add(d);
      chosen = d;
      pw.text = r['password']!;
      await _load();
    } catch (e) {
      error = 'Couldn’t create the Digital ID: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  void _sign() {
    final d = chosen;
    if (d == null) return;
    try {
      sf.PdfCertificate(d.pfx, pw.text);
    } catch (_) {
      setState(() => error = 'Wrong password for this Digital ID');
      return;
    }
    Navigator.pop(context, SignRequest(d, pw.text, reason.text.trim(), location.text.trim(), visible && widget.hasVisible));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: Icon(Icons.verified_outlined, color: widget.accent),
      title: const Text('Sign with a Digital ID'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
                'A digital signature proves who signed and shows if the PDF is changed afterwards. It is added when you save, so make all other changes first.',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            if (ids.isEmpty)
              const Text('You have no Digital ID yet. Create one here, or import one you got from your company or a certificate provider (.pfx / .p12).'),
            for (final d in ids)
              RadioListTile<String>(
                value: d.id,
                groupValue: chosen?.id,
                onChanged: (_) => setState(() {
                  chosen = d;
                  error = null;
                }),
                title: Text(d.name),
                subtitle: Text('${d.selfSigned ? 'Self-signed' : 'Issued by ${RegExp(r'CN=([^,]+)').firstMatch(d.issuer)?.group(1) ?? d.issuer}'} · '
                    '${d.expired ? 'EXPIRED ' : 'valid until '}${d.validText}'),
                secondary: IconButton(
                  tooltip: 'Remove this Digital ID from the app',
                  onPressed: () async {
                    await DigitalIds.remove(d.id);
                    if (chosen?.id == d.id) chosen = null;
                    _load();
                  },
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            Wrap(spacing: 8, children: [
              OutlinedButton.icon(onPressed: busy ? null : _create, icon: const Icon(Icons.add_moderator_outlined), label: const Text('Create Digital ID…')),
              OutlinedButton.icon(onPressed: busy ? null : _import, icon: const Icon(Icons.file_open_outlined), label: const Text('Import .pfx / .p12…')),
            ]),
            if (busy) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
            if (chosen != null) ...[
              const SizedBox(height: 14),
              TextField(controller: pw, obscureText: true, decoration: const InputDecoration(labelText: 'Digital ID password', border: OutlineInputBorder(), isDense: true)),
              const SizedBox(height: 10),
              TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (optional)', border: OutlineInputBorder(), isDense: true)),
              const SizedBox(height: 10),
              TextField(controller: location, decoration: const InputDecoration(labelText: 'Location (optional)', border: OutlineInputBorder(), isDense: true)),
              if (widget.hasVisible)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: visible,
                  onChanged: (v) => setState(() => visible = v ?? true),
                  title: const Text('Attach it to the selected signature on the page'),
                  subtitle: const Text('Otherwise the signature is invisible (shown in the reader’s signature panel)'),
                ),
              if (chosen!.selfSigned)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                      'Self-signed: readers will show the signature as valid and unchanged, but “identity not verified” until they trust your certificate.',
                      style: TextStyle(fontSize: 12)),
                ),
            ],
            if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: Colors.red))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton.icon(
          onPressed: chosen == null || busy ? null : _sign,
          style: FilledButton.styleFrom(backgroundColor: widget.accent),
          icon: const Icon(Icons.verified_outlined),
          label: const Text('Sign & save…'),
        ),
      ],
    );
  }
}

Future<String?> _askPassword(BuildContext context, String title) {
  final c = TextEditingController();
  return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
            title: Text(title),
            content: TextField(controller: c, obscureText: true, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
            ],
          ));
}

class _NewIdDialog extends StatefulWidget {
  const _NewIdDialog();
  @override
  State<_NewIdDialog> createState() => _NewIdDialogState();
}

class _NewIdDialogState extends State<_NewIdDialog> {
  final name = TextEditingController(), org = TextEditingController(), pw = TextEditingController(), pw2 = TextEditingController();
  int years = 5;
  String? err;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create a Digital ID'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Your name', border: OutlineInputBorder(), isDense: true)),
          const SizedBox(height: 10),
          TextField(controller: org, decoration: const InputDecoration(labelText: 'Organisation (optional)', border: OutlineInputBorder(), isDense: true)),
          const SizedBox(height: 10),
          TextField(controller: pw, obscureText: true, decoration: const InputDecoration(labelText: 'Password (min. 6 characters)', border: OutlineInputBorder(), isDense: true)),
          const SizedBox(height: 10),
          TextField(controller: pw2, obscureText: true, decoration: const InputDecoration(labelText: 'Repeat password', border: OutlineInputBorder(), isDense: true)),
          const SizedBox(height: 10),
          Row(children: [
            const Text('Valid for'),
            const SizedBox(width: 10),
            DropdownButton<int>(
                value: years, items: [for (final y in [1, 3, 5, 10]) DropdownMenuItem(value: y, child: Text('$y year${y > 1 ? 's' : ''}'))], onChanged: (v) => setState(() => years = v!)),
          ]),
          const Text('Stays on this device. The password protects it; it’s needed each time you sign.', style: TextStyle(fontSize: 12)),
          if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: const TextStyle(color: Colors.red))),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (name.text.trim().isEmpty) return setState(() => err = 'Enter your name');
            if (pw.text.length < 6) return setState(() => err = 'Use at least 6 characters');
            if (pw.text != pw2.text) return setState(() => err = 'The passwords don’t match');
            Navigator.pop(context, {'name': name.text.trim(), 'org': org.text.trim(), 'password': pw.text, 'days': '${years * 365}'});
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}
