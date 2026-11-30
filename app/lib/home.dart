import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'export.dart';
import 'page_view.dart';
import 'state.dart';

const accent = Color(0xFFD6342C);
const openChannel = MethodChannel('pdf_editor/open');

class Home extends StatefulWidget {
  const Home({super.key, required this.s, this.initialPaths = const []});
  final EditorState s;
  final List<String> initialPaths;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  EditorState get s => widget.s;
  final ScrollController _scroll = ScrollController();
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();
  bool _sideOpen = true;
  bool _busy = false;
  String _busyText = '';

  @override
  void initState() {
    super.initState();
    s.addListener(_onState);
    _scroll.addListener(_trackPage);
    openChannel.setMethodCallHandler(_onPlatform);
    WidgetsBinding.instance.addPostFrameCallback((_) => _launch());
  }

  @override
  void dispose() {
    s.removeListener(_onState);
    super.dispose();
  }

  void _onState() => setState(() {});

  // ---------- opening ----------
  Future<void> _launch() async {
    final paths = widget.initialPaths.where((p) => p.toLowerCase().endsWith('.pdf')).toList();
    if (paths.isNotEmpty) {
      await _openPath(paths.first);
      return;
    }
    try {
      final pending = await openChannel.invokeMethod<dynamic>('getPending');
      await _handleIncoming(pending);
    } on MissingPluginException {
      // not implemented on this platform
    } catch (e) {
      debugPrint('getPending: $e');
    }
  }

  Future<dynamic> _onPlatform(MethodCall call) async {
    if (call.method == 'openFile' || call.method == 'openPaths') await _handleIncoming(call.arguments);
    return null;
  }

  Future<void> _handleIncoming(dynamic data) async {
    if (data == null) return;
    if (data is List && data.isNotEmpty) {
      if (!await _confirmDiscard()) return;
      await _openPath(data.first.toString());
    } else if (data is Map) {
      final bytes = data['bytes'];
      if (bytes is! Uint8List) return;
      if (!await _confirmDiscard()) return;
      await _run('Opening…', () async {
        await s.openBytes(bytes, (data['name'] ?? 'document.pdf').toString(), uri: data['uri']?.toString());
        _afterOpen();
      });
    }
  }

  Future<void> _openPath(String path) => _run('Opening…', () async {
        await s.openPath(path);
        _afterOpen();
      });

  void _afterOpen() {
    PageRenderer.clear();
    _fitWidth();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _pickOpen() async {
    if (!await _confirmDiscard()) return;
    final f = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['pdf']);
    if (f == null) return;
    await _run('Opening…', () async {
      final bytes = await f.readAsBytes();
      await s.openBytes(bytes, f.name, path: kIsWeb || Platform.isAndroid ? null : f.path);
      _afterOpen();
    });
  }

  Future<bool> _confirmDiscard() async {
    if (!s.changed || !s.hasDoc) return true;
    final r = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Discard changes?'),
              content: const Text('The current document has unsaved changes.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
              ],
            ));
    return r == true;
  }

  // ---------- saving ----------
  Future<void> _save({bool saveAs = false, List<PageItem>? only, String suffix = '-edited'}) async {
    final list = only ?? s.pages;
    if (list.isEmpty) return;
    final hasForms = s.sources.any((x) => x.fields.isNotEmpty);
    var flatten = false;
    if (hasForms && only == null) {
      final r = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: const Text('Form fields'),
                content: const Text('Keep the form fields editable, or flatten them so the filled-in values become permanent?'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep editable')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Flatten')),
                ],
              ));
      if (r == null) return;
      flatten = r;
    }
    Uint8List? bytes;
    await _run('Building PDF…', () async => bytes = await buildPdf(s, list, flatten: flatten));
    if (bytes == null) return;
    final target = s.saveTarget;
    if (!saveAs && only == null && target != null) {
      if (target.path != null) {
        await File(target.path!).writeAsBytes(bytes!, flush: true);
        s.changed = false;
        _toast('Saved ${target.name}');
        return;
      }
      if (target.uri != null) {
        try {
          final ok = await openChannel.invokeMethod<bool>('saveToUri', {'uri': target.uri, 'bytes': bytes});
          if (ok == true) {
            s.changed = false;
            _toast('Saved ${target.name}');
            return;
          }
        } catch (_) {}
        _toast('This file can’t be overwritten — choose where to save a copy');
      }
    }
    final base = s.title.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    final uri = await FilePicker.saveFile(
        dialogTitle: 'Save PDF', fileName: '$base$suffix.pdf', bytes: bytes!, mimeType: 'application/pdf', type: FileType.custom, allowedExtensions: ['pdf']);
    if (uri == null) return;
    if (uri.scheme == 'file') {
      final f = File(uri.toFilePath());
      if (!await f.exists() || await f.length() == 0) await f.writeAsBytes(bytes!, flush: true);
    }
    if (only == null) s.changed = false;
    _toast('Saved');
  }

  Future<void> _split() async {
    final n = s.pages.length;
    if (n < 2) return _toast('Need at least two pages to split');
    final c = TextEditingController();
    final r = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Split into several PDFs'),
              content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('The document has $n pages. Leave empty to save every page as its own PDF, or enter ranges:'),
                const SizedBox(height: 12),
                TextField(controller: c, decoration: const InputDecoration(hintText: 'e.g. 1-3, 4-6, 7', border: OutlineInputBorder())),
                const SizedBox(height: 8),
                const Text('You’ll get one .zip file containing the parts.', style: TextStyle(fontSize: 12)),
              ]),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Split')),
              ],
            ));
    if (r == null) return;
    final groups = <List<int>>[];
    if (r.trim().isEmpty) {
      for (var i = 0; i < n; i++) {
        groups.add([i]);
      }
    } else {
      for (final part in r.split(RegExp(r'[,;]'))) {
        final m = RegExp(r'^\s*(\d+)\s*(?:-\s*(\d+))?\s*$').firstMatch(part);
        if (m == null) {
          if (part.trim().isNotEmpty) return _toast('Couldn’t read “${part.trim()}”');
          continue;
        }
        final a = int.parse(m.group(1)!), b = m.group(2) == null ? a : int.parse(m.group(2)!);
        if (a < 1 || b > n || a > b) return _toast('Range ${part.trim()} is outside 1–$n');
        groups.add([for (var i = a - 1; i < b; i++) i]);
      }
    }
    final files = <(String, Uint8List)>[];
    final base = s.title.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    await _run('Splitting…', () async {
      for (final g in groups) {
        final bytes = await buildPdf(s, [for (final i in g) s.pages[i]], flatten: true);
        final label = g.length == 1 ? 'p${g.first + 1}' : 'p${g.first + 1}-${g.last + 1}';
        files.add(('$base-$label.pdf', bytes));
      }
    });
    if (files.isEmpty) return;
    final zip = makeZip(files);
    final uri = await FilePicker.saveFile(dialogTitle: 'Save split PDFs', fileName: '$base-split.zip', bytes: zip, mimeType: 'application/zip', type: FileType.custom, allowedExtensions: ['zip']);
    if (uri != null && uri.scheme == 'file') {
      final f = File(uri.toFilePath());
      if (!await f.exists() || await f.length() == 0) await f.writeAsBytes(zip, flush: true);
    }
    if (uri != null) _toast('Saved ${files.length} files');
  }

  // ---------- helpers ----------
  Future<void> _run(String text, Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _busyText = text;
    });
    try {
      await job();
    } catch (e, st) {
      debugPrint('$e\n$st');
      _toast('Something went wrong: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 4)));
  }

  static const _gap = 18.0;

  double _pageTop(int i) {
    var y = _gap;
    for (var k = 0; k < i; k++) {
      y += s.viewSize(s.pages[k]).height * s.zoom + _gap;
    }
    return y;
  }

  void _trackPage() {
    if (!s.hasDoc || !_scroll.hasClients) return;
    final mid = _scroll.offset + _scroll.position.viewportDimension * .35;
    var y = _gap, cur = 0;
    for (var k = 0; k < s.pages.length; k++) {
      if (y <= mid) cur = k;
      y += s.viewSize(s.pages[k]).height * s.zoom + _gap;
    }
    if (cur != s.currentPage) {
      s.currentPage = cur;
      setState(() {});
    }
  }

  void _goTo(int i) {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(math.max(0, _pageTop(i) - 8), duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  void _fitWidth() {
    if (!s.hasDoc) return;
    final w = MediaQuery.of(context).size.width - (_wide && _sideOpen ? 190 : 0) - 40;
    final pw = s.pages.take(20).map((p) => s.viewSize(p).width).reduce(math.max);
    s.zoom = (w / pw).clamp(.25, 1.8);
    s.touch();
  }

  void _setZoom(double z) {
    final cur = s.currentPage;
    final top = _pageTop(cur);
    final off = _scroll.hasClients ? (_scroll.offset - top) / s.zoom : 0.0;
    s.zoom = z.clamp(.25, 5.0);
    s.touch();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(math.max(0, _pageTop(cur) + off * s.zoom));
    });
  }

  bool get _wide => MediaQuery.of(context).size.width > 760;

  List<int> _selIndexes() {
    if (s.pageSel.isNotEmpty) return [for (var i = 0; i < s.pages.length; i++) if (s.pageSel.contains(s.pages[i].id)) i];
    return s.hasDoc ? [s.currentPage] : [];
  }

  // ---------- page tools ----------
  Future<void> _pageAction(String k) async {
    if (k == 'merge') {
      final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
      if (files.isEmpty) return;
      await _run('Adding pages…', () async {
        for (final f in files) {
          final bytes = await f.readAsBytes();
          if (!s.hasDoc) {
            await s.openBytes(bytes, f.name, path: Platform.isAndroid ? null : f.path);
            _afterOpen();
          } else {
            await s.appendBytes(bytes, f.name, at: s.pageSel.isEmpty ? null : _selIndexes().last + 1);
          }
        }
      });
      return;
    }
    final idx = _selIndexes();
    if (idx.isEmpty) return;
    final set = idx.toSet();
    switch (k) {
      case 'rotl':
      case 'rotr':
        for (final i in idx) {
          s.pages[i].rot = (s.pages[i].rot + (k == 'rotr' ? 1 : 3)) % 4;
        }
      case 'del':
        if (idx.length == s.pages.length) return _toast('A document needs at least one page');
        s.pages = [for (var i = 0; i < s.pages.length; i++) if (!set.contains(i)) s.pages[i]];
        s.pageSel.clear();
        s.currentPage = math.min(s.currentPage, s.pages.length - 1);
        _toast('${idx.length} page${idx.length > 1 ? 's' : ''} deleted — undo to restore');
      case 'up':
        for (var i = 1; i < s.pages.length; i++) {
          if (set.contains(i) && !set.contains(i - 1)) {
            final t = s.pages[i - 1];
            s.pages[i - 1] = s.pages[i];
            s.pages[i] = t;
            set
              ..remove(i)
              ..add(i - 1);
          }
        }
      case 'down':
        for (var i = s.pages.length - 2; i >= 0; i--) {
          if (set.contains(i) && !set.contains(i + 1)) {
            final t = s.pages[i + 1];
            s.pages[i + 1] = s.pages[i];
            s.pages[i] = t;
            set
              ..remove(i)
              ..add(i + 1);
          }
        }
      case 'dup':
        final at = idx.last + 1;
        s.pages.insertAll(at, [for (final i in idx) s.pages[i].copy(newId: s.nextId(), nextAnnotId: s.nextId)]);
      case 'blank':
        final ref = s.pages[idx.last];
        final vs = s.viewSize(ref);
        s.pages.insert(idx.last + 1, PageItem(id: s.nextId(), src: -1, index: 0, blank: vs));
      case 'extract':
        return _save(only: [for (final i in idx) s.pages[i]], suffix: '-pages');
      case 'split':
        return _split();
    }
    s.commit();
  }

  // ---------- dialogs ----------
  Future<void> _textDialog(PageItem p, {Offset? at, Annot? edit}) async {
    final c = TextEditingController(text: edit?.text ?? '');
    var size = edit?.size ?? s.fontSize;
    var font = edit?.font ?? s.font;
    var bold = edit?.bold ?? s.bold, italic = edit?.italic ?? s.italic;
    var color = edit?.color ?? s.color;
    final r = await showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, set) => AlertDialog(
                  title: Text(edit == null ? 'Add text' : 'Edit text'),
                  content: SizedBox(
                    width: 420,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(controller: c, autofocus: true, maxLines: 5, minLines: 2, decoration: const InputDecoration(border: OutlineInputBorder())),
                      const SizedBox(height: 12),
                      Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        DropdownButton<String>(
                            value: font,
                            items: const [
                              DropdownMenuItem(value: 'sans', child: Text('Helvetica')),
                              DropdownMenuItem(value: 'serif', child: Text('Times')),
                              DropdownMenuItem(value: 'mono', child: Text('Courier')),
                            ],
                            onChanged: (v) => set(() => font = v ?? font)),
                        SizedBox(
                            width: 70,
                            child: TextFormField(
                                initialValue: size.round().toString(),
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Size', isDense: true),
                                onChanged: (v) => size = (double.tryParse(v) ?? size).clamp(4, 144))),
                        FilterChip(label: const Text('Bold', style: TextStyle(fontWeight: FontWeight.bold)), selected: bold, onSelected: (v) => set(() => bold = v)),
                        FilterChip(label: const Text('Italic', style: TextStyle(fontStyle: FontStyle.italic)), selected: italic, onSelected: (v) => set(() => italic = v)),
                        ..._swatches(color, (v) => set(() => color = v)),
                      ]),
                    ]),
                  ),
                  actions: [
                    if (edit != null)
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, '\u0000delete'),
                          child: const Text('Delete', style: TextStyle(color: accent))),
                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
                  ],
                )));
    if (r == null) return;
    if (r == '\u0000delete' && edit != null) {
      p.annots.removeWhere((x) => x.id == edit.id);
      s.sel = null;
      s.commit();
      return;
    }
    if (r.trim().isEmpty) return;
    s
      ..fontSize = size
      ..font = font
      ..bold = bold
      ..italic = italic
      ..color = color;
    if (edit != null) {
      edit
        ..text = r
        ..size = size
        ..font = font
        ..bold = bold
        ..italic = italic
        ..color = color;
    } else {
      final a = Annot(id: s.nextId(), type: AType.text, a: at! - Offset(0, size * .6), text: r, size: size, font: font, bold: bold, italic: italic, color: color);
      p.annots.add(a);
      s.sel = (page: p.id, annot: a.id);
    }
    s.commit();
  }

  List<Widget> _swatches(Color cur, void Function(Color) onPick, {List<Color>? colors}) => [
        for (final c in colors ?? const [Color(0xFF17161A), accent, Color(0xFF1F5FD6), Color(0xFF14894A), Colors.white])
          InkWell(
            onTap: () => onPick(c),
            customBorder: const CircleBorder(),
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                  color: c, shape: BoxShape.circle, border: Border.all(color: c.toARGB32() == cur.toARGB32() ? accent : Colors.black26, width: c.toARGB32() == cur.toARGB32() ? 3 : 1)),
            ),
          )
      ];

  Future<void> _signature() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList('signatures') ?? [];
    final strokes = <List<Offset>>[];
    var keep = true;
    final result = await showDialog<Object>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, set) => AlertDialog(
                  title: const Text('Your signature'),
                  content: SizedBox(
                    width: 480,
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (saved.isNotEmpty) ...[
                        const Text('Saved — tap one to use it'),
                        const SizedBox(height: 6),
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          for (final b in saved)
                            InkWell(
                                onTap: () => Navigator.pop(ctx, base64Decode(b)),
                                child: Container(
                                    height: 56,
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(8)),
                                    child: Image.memory(base64Decode(b)))),
                        ]),
                        const SizedBox(height: 12),
                      ],
                      const Text('Draw with your mouse, finger or pen'),
                      const SizedBox(height: 6),
                      Container(
                        height: 200,
                        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(10)),
                        child: ClipRect(
                          child: GestureDetector(
                            onPanStart: (d) => set(() => strokes.add([d.localPosition])),
                            onPanUpdate: (d) => set(() => strokes.last.add(d.localPosition)),
                            child: CustomPaint(painter: _SigPainter(strokes), size: Size.infinite),
                          ),
                        ),
                      ),
                      Row(children: [
                        TextButton(onPressed: () => set(strokes.clear), child: const Text('Clear')),
                        const Spacer(),
                        Checkbox(value: keep, onChanged: (v) => set(() => keep = v ?? true)),
                        const Text('Remember on this device'),
                      ]),
                    ]),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, 'draw'), child: const Text('Use signature')),
                  ],
                )));
    if (result == null) return;
    Uint8List png;
    if (result is Uint8List) {
      png = result;
    } else {
      if (strokes.isEmpty) return _toast('Nothing drawn');
      png = await _strokesToPng(strokes);
      if (keep) {
        saved.insert(0, base64Encode(png));
        await prefs.setStringList('signatures', saved.take(4).toList());
      }
    }
    await _setPendingImage(png, 150);
    s.setTool(Tool.signature);
    _toast('Tap the page where you want to sign');
  }

  Future<Uint8List> _strokesToPng(List<List<Offset>> strokes) async {
    final all = strokes.expand((e) => e).toList();
    var r = Rect.fromPoints(all.first, all.first);
    for (final p in all) {
      r = r.expandToInclude(Rect.fromPoints(p, p));
    }
    r = r.inflate(6);
    const k = 3.0;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.scale(k);
    c.translate(-r.left, -r.top);
    _SigPainter(strokes).paint(c, r.size);
    final im = await rec.endRecording().toImage((r.width * k).ceil(), (r.height * k).ceil());
    final bd = await im.toByteData(format: ui.ImageByteFormat.png);
    return bd!.buffer.asUint8List();
  }

  Future<void> _setPendingImage(Uint8List bytes, double width) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final key = 'img${s.nextId()}';
    s.images[key] = ImgData(bytes, frame.image);
    s.pendingImage = key;
    s.pendingWidth = width;
  }

  Future<void> _pickImage() async {
    final f = await FilePicker.pickFile(type: FileType.image);
    if (f == null) return;
    var bytes = await f.readAsBytes();
    final isPng = bytes.length > 4 && bytes[0] == 0x89 && bytes[1] == 0x50;
    final isJpg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8;
    if (!isPng && !isJpg) {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return _toast('Unsupported image');
      bytes = Uint8List.fromList(img.encodePng(decoded));
    }
    await _setPendingImage(bytes, 200);
    s.setTool(Tool.image);
    _toast('Tap the page to place the image');
  }

  void _pickTool(Tool t) {
    if (t == Tool.signature) {
      _signature();
    } else if (t == Tool.image) {
      _pickImage();
    } else {
      s.setTool(t);
    }
  }

  // ---------- UI ----------
  static const _tools = [
    (Tool.select, Icons.near_me_outlined, 'Select, move & fill forms (V)'),
    (Tool.text, Icons.title, 'Add text (T)'),
    (Tool.highlight, Icons.highlight, 'Highlight (H)'),
    (Tool.pen, Icons.gesture, 'Draw (D)'),
    (Tool.rect, Icons.crop_square, 'Rectangle (R)'),
    (Tool.line, Icons.horizontal_rule, 'Line (L)'),
    (Tool.whiteout, Icons.format_color_reset_outlined, 'Whiteout (W)'),
    (Tool.signature, Icons.draw_outlined, 'Signature (S)'),
    (Tool.image, Icons.image_outlined, 'Image (I)'),
  ];

  Widget _toolbar() {
    final has = s.hasDoc;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 1,
      child: SizedBox(
        height: 52,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(children: [
            IconButton(tooltip: 'Pages panel', icon: const Icon(Icons.view_sidebar_outlined), onPressed: () => _wide ? setState(() => _sideOpen = !_sideOpen) : _scaffold.currentState?.openDrawer()),
            TextButton.icon(onPressed: _pickOpen, icon: const Icon(Icons.folder_open_outlined), label: const Text('Open')),
            const SizedBox(width: 4),
            FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: accent),
                onPressed: has ? () => _save() : null,
                icon: const Icon(Icons.save_outlined),
                label: const Text('Save')),
            IconButton(tooltip: 'Save as…', onPressed: has ? () => _save(saveAs: true) : null, icon: const Icon(Icons.save_as_outlined)),
            const VerticalDivider(width: 18, indent: 12, endIndent: 12),
            for (final (t, icon, tip) in _tools)
              IconButton(
                tooltip: tip,
                isSelected: s.tool == t,
                style: IconButton.styleFrom(backgroundColor: s.tool == t ? accent.withValues(alpha: .12) : null, foregroundColor: s.tool == t ? accent : null),
                onPressed: has ? () => _pickTool(t) : null,
                icon: Icon(icon),
              ),
            const VerticalDivider(width: 18, indent: 12, endIndent: 12),
            IconButton(tooltip: 'Undo (Ctrl+Z)', onPressed: s.canUndo ? s.undo : null, icon: const Icon(Icons.undo)),
            IconButton(tooltip: 'Redo (Ctrl+Y)', onPressed: s.canRedo ? s.redo : null, icon: const Icon(Icons.redo)),
            const VerticalDivider(width: 18, indent: 12, endIndent: 12),
            IconButton(tooltip: 'Zoom out', onPressed: has ? () => _setZoom(s.zoom / 1.2) : null, icon: const Icon(Icons.remove)),
            SizedBox(width: 48, child: Text('${(s.zoom * 100).round()}%', textAlign: TextAlign.center)),
            IconButton(tooltip: 'Zoom in', onPressed: has ? () => _setZoom(s.zoom * 1.2) : null, icon: const Icon(Icons.add)),
            IconButton(tooltip: 'Fit width', onPressed: has ? _fitWidth : null, icon: const Icon(Icons.fit_screen_outlined)),
          ]),
        ),
      ),
    );
  }

  Widget _propsBar() {
    final a = s.selected;
    final kind = a?.type;
    final t = s.tool;
    final showColor = kind != null ? kind != AType.image : const [Tool.text, Tool.highlight, Tool.pen, Tool.rect, Tool.line].contains(t);
    final showWidth = kind != null ? const [AType.pen, AType.rect, AType.line].contains(kind) : const [Tool.pen, Tool.rect, Tool.line].contains(t);
    final isHl = kind == AType.highlight || (kind == null && t == Tool.highlight);
    final cur = a?.color ?? (isHl ? s.hlColor : s.color);
    void setColor(Color c) {
      if (a != null) {
        a.color = c;
        s.commit();
      } else if (isHl) {
        s.hlColor = c;
        s.touch();
      } else {
        s.color = c;
        s.touch();
      }
    }

    final hint = a != null
        ? (a.type == AType.text ? 'Drag to move · double-click to edit' : a.type == AType.image ? 'Drag to move · drag the dot to resize' : 'Drag to move')
        : const {
            Tool.select: 'Tap an item to select it, or type into form fields',
            Tool.text: 'Tap where the text should go',
            Tool.highlight: 'Drag over the area to highlight',
            Tool.pen: 'Draw freely on the page',
            Tool.rect: 'Drag to draw a box',
            Tool.line: 'Drag to draw a line',
            Tool.whiteout: 'Drag to cover content with white',
            Tool.signature: 'Tap the page to place your signature',
            Tool.image: 'Tap the page to place the image',
          }[t]!;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SizedBox(
        height: 48,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            if (s.hasDoc && showColor) ...[
              ..._swatches(cur, setColor, colors: isHl ? const [Color(0xFFFFD400), Color(0xFF7EE07E), Color(0xFF7CC8FF), Color(0xFFFF9ECF)] : null).expand((w) => [w, const SizedBox(width: 6)]),
            ],
            if (s.hasDoc && showWidth) ...[
              const SizedBox(width: 8),
              const Text('Width'),
              SizedBox(
                  width: 140,
                  child: Slider(
                      value: (a?.width ?? s.strokeWidth).clamp(.5, 12),
                      min: .5,
                      max: 12,
                      activeColor: accent,
                      onChanged: (v) {
                        if (a != null) {
                          a.width = v;
                        } else {
                          s.strokeWidth = v;
                        }
                        s.touch();
                      },
                      onChangeEnd: (_) {
                        if (a != null) s.commit();
                      })),
            ],
            if (a != null && a.type == AType.text)
              TextButton.icon(
                  onPressed: () => _textDialog(s.pageById(s.sel!.page)!, edit: a), icon: const Icon(Icons.edit_outlined), label: const Text('Edit')),
            if (a != null) TextButton.icon(onPressed: s.deleteSelected, icon: const Icon(Icons.delete_outline), label: const Text('Delete')),
            if (t == Tool.signature) TextButton(onPressed: _signature, child: const Text('Change signature')),
            if (t == Tool.image) TextButton(onPressed: _pickImage, child: const Text('Choose another image')),
            const SizedBox(width: 16),
            if (s.hasDoc) Text(hint, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }

  Widget _sidebar() {
    Widget btn(String k, IconData i, String tip) => IconButton(tooltip: tip, onPressed: s.hasDoc || k == 'merge' ? () => _pageAction(k) : null, icon: Icon(i, size: 20));
    return Container(
      width: 190,
      color: Theme.of(context).colorScheme.surface,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.all(6),
          child: Wrap(children: [
            btn('rotl', Icons.rotate_left, 'Rotate left'),
            btn('rotr', Icons.rotate_right, 'Rotate right'),
            btn('up', Icons.arrow_upward, 'Move up'),
            btn('down', Icons.arrow_downward, 'Move down'),
            btn('del', Icons.delete_outline, 'Delete pages'),
            btn('dup', Icons.copy_outlined, 'Duplicate pages'),
            btn('blank', Icons.note_add_outlined, 'Insert blank page'),
            btn('merge', Icons.merge_type, 'Add pages from another PDF'),
            btn('extract', Icons.file_download_outlined, 'Extract selected pages'),
            btn('split', Icons.call_split, 'Split into several PDFs'),
          ]),
        ),
        const Divider(height: 1),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.symmetric(vertical: 10),
            itemCount: s.pages.length,
            onReorder: (from, to) {
              if (to > from) to--;
              final p = s.pages.removeAt(from);
              s.pages.insert(to, p);
              s.commit();
            },
            itemBuilder: (c, i) {
              final p = s.pages[i];
              final on = s.pageSel.contains(p.id);
              return ReorderableDelayedDragStartListener(
                key: ValueKey(p.id),
                index: i,
                child: InkWell(
                  onTap: () {
                    final multi = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
                    final range = HardwareKeyboard.instance.isShiftPressed;
                    setState(() {
                      if (range && s.pageSel.isNotEmpty) {
                        final last = s.pages.indexWhere((x) => s.pageSel.contains(x.id));
                        for (var k = math.min(last, i); k <= math.max(last, i); k++) {
                          s.pageSel.add(s.pages[k].id);
                        }
                      } else if (multi) {
                        on ? s.pageSel.remove(p.id) : s.pageSel.add(p.id);
                      } else {
                        s.pageSel
                          ..clear()
                          ..add(p.id);
                        _goTo(i);
                        if (!_wide) Navigator.of(context).maybePop();
                      }
                    });
                  },
                  onLongPress: () => setState(() => on ? s.pageSel.remove(p.id) : s.pageSel.add(p.id)),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(color: on ? accent.withValues(alpha: .12) : null, borderRadius: BorderRadius.circular(6)),
                    child: Column(children: [
                      _Thumb(s: s, page: p),
                      const SizedBox(height: 4),
                      Text('${i + 1}', style: TextStyle(fontSize: 12, color: i == s.currentPage ? accent : null, fontWeight: i == s.currentPage ? FontWeight.w600 : null)),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }

  Widget _viewer() {
    if (!s.hasDoc) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.picture_as_pdf_outlined, size: 72, color: accent.withValues(alpha: .85)),
            const SizedBox(height: 16),
            Text('Open a PDF to start editing', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Your files stay on this device.', textAlign: TextAlign.center),
            const SizedBox(height: 20),
            FilledButton.icon(style: FilledButton.styleFrom(backgroundColor: accent), onPressed: _pickOpen, icon: const Icon(Icons.folder_open), label: const Text('Open PDF')),
          ]),
        ),
      );
    }
    final maxW = s.pages.map((p) => s.viewSize(p).width).reduce(math.max) * s.zoom;
    return Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent && (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed)) {
          _setZoom(s.zoom * (e.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1));
        }
      },
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: s.scrollLocked ? const NeverScrollableScrollPhysics() : null,
          child: SizedBox(
            width: math.max(maxW + 40, MediaQuery.of(context).size.width - (_wide && _sideOpen ? 190 : 0)),
            child: ListView.builder(
              controller: _scroll,
              physics: s.scrollLocked ? const NeverScrollableScrollPhysics() : null,
              padding: const EdgeInsets.only(top: _gap, bottom: 80),
              itemCount: s.pages.length,
              itemBuilder: (c, i) => Padding(
                padding: const EdgeInsets.only(bottom: _gap),
                child: Center(
                  child: PageWidget(
                    key: ValueKey(s.pages[i].id),
                    s: s,
                    page: s.pages[i],
                    onTextTap: (p, at) => _textDialog(p, at: at),
                    onEditText: (p, a) => _textDialog(p, edit: a),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = _wide;
    final body = Column(children: [
      _toolbar(),
      _propsBar(),
      Expanded(
        child: Row(children: [
          if (wide && _sideOpen && s.hasDoc) ...[_sidebar(), const VerticalDivider(width: 1)],
          Expanded(
            child: Stack(children: [
              Positioned.fill(child: ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .5), child: _viewer())),
              if (s.hasDoc)
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: Material(
                    elevation: 2,
                    borderRadius: BorderRadius.circular(20),
                    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6), child: Text('Page ${s.currentPage + 1} of ${s.pages.length}')),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    ]);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => s.hasDoc ? _save() : null,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () => s.hasDoc ? _save() : null,
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): _pickOpen,
        const SingleActivator(LogicalKeyboardKey.keyO, meta: true): _pickOpen,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): s.undo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): s.undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.delete): s.deleteSelected,
        const SingleActivator(LogicalKeyboardKey.backspace): s.deleteSelected,
        const SingleActivator(LogicalKeyboardKey.escape): () => s.setTool(Tool.select),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffold,
          drawer: !wide && s.hasDoc ? Drawer(width: 200, child: SafeArea(child: _sidebar())) : null,
          body: SafeArea(
            child: Stack(children: [
              body,
              if (_busy)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black26,
                    child: Center(child: Card(child: Padding(padding: const EdgeInsets.all(20), child: Row(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(width: 16), Text(_busyText)])))),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _SigPainter extends CustomPainter {
  _SigPainter(this.strokes);
  final List<List<Offset>> strokes;
  @override
  void paint(Canvas c, Size size) {
    final p = Paint()
      ..color = const Color(0xFF0B1A5C)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final s in strokes) {
      if (s.length == 1) {
        c.drawCircle(s.first, 1.2, p..style = PaintingStyle.fill);
        p.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()..moveTo(s.first.dx, s.first.dy);
      for (final q in s.skip(1)) {
        path.lineTo(q.dx, q.dy);
      }
      c.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(covariant _SigPainter old) => true;
}

class _Thumb extends StatefulWidget {
  const _Thumb({required this.s, required this.page});
  final EditorState s;
  final PageItem page;
  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  ui.Image? _img;
  String _key = '';
  @override
  Widget build(BuildContext context) {
    final s = widget.s, p = widget.page;
    final view = s.viewSize(p);
    const w = 130.0;
    final h = w * view.height / view.width;
    if (p.src >= 0) {
      final key = '${p.src}:${p.index}';
      if (key != _key) {
        _key = key;
        PageRenderer.render(s, p, 260).then((im) {
          if (mounted && _key == key) setState(() => _img = im);
        });
      }
    }
    return Container(
      width: w,
      height: h,
      decoration: const BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 3)]),
      child: _img == null ? null : RotatedBox(quarterTurns: s.totalRot(p), child: RawImage(image: _img, fit: BoxFit.fill)),
    );
  }
}
