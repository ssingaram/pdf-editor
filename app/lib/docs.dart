import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud.dart';
import 'cloud_accounts.dart';
import 'state.dart';

/// The release this build came from (set by the build, e.g. "0.1.39").
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');

void showAbout(BuildContext context) => showAboutDialog(
      context: context,
      applicationName: 'PDF Editor',
      applicationVersion: 'Version $appVersion',
      applicationIcon: const Icon(Icons.picture_as_pdf_outlined, size: 40),
      children: [
        Text('${kIsWeb ? 'Web' : Platform.operatingSystem[0].toUpperCase() + Platform.operatingSystem.substring(1)} app'),
        const SizedBox(height: 6),
        const Text('Releases: github.com/ssingaram/pdf-editor/releases'),
      ],
    );

// ---------------------------------------------------------------------------
// Password protection
// ---------------------------------------------------------------------------

/// How a PDF was protected when it was opened.
class Protection {
  const Protection({this.encrypted = false, this.openPassword = false, this.method = '', this.perms});
  static const none = Protection();

  final bool encrypted;

  /// A password was needed to open it (user password). Otherwise only an owner
  /// password restricting printing, copying or changes.
  final bool openPassword;

  /// Encryption method, e.g. "AES-256".
  final String method;
  final px.PdfPermissions? perms;

  String get label => !encrypted
      ? 'Not password protected'
      : openPassword
          ? 'Password protected (password to open)'
          : 'Protected (restrictions, no password to open)';

  /// What the protection blocked.
  List<String> get restrictions {
    final p = perms;
    if (!encrypted || p == null) return const [];
    return [
      if (!p.allowsPrinting) 'printing',
      if (!p.allowsCopying) 'copying text',
      if (!p.allowsModifyAnnotations) 'comments & form filling',
      if (!p.allowsDocumentAssembly) 'adding, removing or rotating pages',
    ];
  }

  /// The encryption method named in the file's /Encrypt dictionary.
  static String methodOf(Uint8List bytes) {
    try {
      final t = latin1.decode(bytes, allowInvalid: true);
      String? dict;
      final ref = RegExp(r'/Encrypt\s+(\d+)\s+(\d+)\s+R').allMatches(t).toList();
      if (ref.isNotEmpty) {
        final n = ref.last.group(1);
        final m = RegExp('(?:^|\\s)$n\\s+0\\s+obj([\\s\\S]*?)endobj').firstMatch(t);
        dict = m?.group(1);
      }
      dict ??= RegExp(r'/Encrypt\s*<<([\s\S]*?)>>').firstMatch(t)?.group(1);
      if (dict == null) return '';
      int? num(String k) => int.tryParse(RegExp('/$k\\s+(\\d+)').firstMatch(dict!)?.group(1) ?? '');
      final r = num('R') ?? 0, v = num('V') ?? 0, len = num('Length') ?? 40;
      if (r >= 5 || v >= 5 || dict.contains('/AESV3')) return 'AES-256';
      if (dict.contains('/AESV2')) return 'AES-128';
      if (r == 2) return 'RC4 40-bit';
      return 'RC4 ${len >= 128 || v == 4 ? 128 : len}-bit';
    } catch (_) {
      return '';
    }
  }
}

// ---------------------------------------------------------------------------
// Recently opened documents
// ---------------------------------------------------------------------------

class RecentDoc {
  RecentDoc({required this.name, this.path, this.copy, this.uri, required this.time, this.pages = 0, this.size = 0, this.locked = false, this.thumb});
  final String name;
  final String? path; // the file on disk (desktop)
  final String? uri; // Android: the document in its app (e.g. Google Drive), reopened and saved in place
  final String? copy; // the app's own copy (Android, where files have no stable path)
  final DateTime time;
  final int pages, size;
  final bool locked;
  final String? thumb;

  String? get openable => path ?? copy;
  String get folder => path == null ? '' : File(path!).parent.path;
  bool missing = false; // set by [Recents.check]
  bool get exists => uri != null || (openable != null && !missing);
  CloudPlace? get cloud => Cloud.placeOf(path: path, uri: uri);

  Map<String, dynamic> toJson() => {'name': name, 'path': path, 'copy': copy, 'uri': uri, 'time': time.millisecondsSinceEpoch, 'pages': pages, 'size': size, 'locked': locked, 'thumb': thumb};
  static RecentDoc fromJson(Map<String, dynamic> j) => RecentDoc(
      name: j['name'] as String? ?? 'document.pdf',
      path: j['path'] as String?,
      copy: j['copy'] as String?,
      uri: j['uri'] as String?,
      time: DateTime.fromMillisecondsSinceEpoch(j['time'] as int? ?? 0),
      pages: j['pages'] as int? ?? 0,
      size: j['size'] as int? ?? 0,
      locked: j['locked'] as bool? ?? false,
      thumb: j['thumb'] as String?);
}

class Recents extends ChangeNotifier {
  static const max = 40;
  List<RecentDoc> items = [];

  /// Folder the last file was opened from: the open dialog starts there.
  String? lastDir;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final saved = [for (final s in p.getStringList('recents') ?? const <String>[]) RecentDoc.fromJson(jsonDecode(s) as Map<String, dynamic>)];
      // a file may already have been opened while this was loading
      items = [...items, ...saved.where((r) => !items.any((x) => x.path != null && x.path == r.path))];
      lastDir ??= p.getString('lastDir');
      notifyListeners();
      check();
    } catch (e) {
      debugPrint('recents: $e');
    }
  }

  /// See which files are still there (in the background: cloud folders can be slow to answer).
  Future<void> check() async {
    await Future.wait([
      for (final r in [...items])
        if (r.uri == null && r.openable != null)
          File(r.openable!).exists().then((ok) {
            if (r.missing == !ok) return;
            r.missing = !ok;
            notifyListeners();
          }, onError: (_) {})
    ]);
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList('recents', [for (final r in items) jsonEncode(r.toJson())]);
      if (lastDir != null) await p.setString('lastDir', lastDir!);
    } catch (_) {}
  }

  Future<Directory?> _dir(String sub) async {
    try {
      final d = Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}$sub');
      if (!d.existsSync()) d.createSync(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  /// Remember the document just opened in [s].
  Future<void> add(EditorState s) async {
    if (kIsWeb || s.sources.isEmpty) return;
    final src = s.sources.first, count = s.pages.length;
    final path = src.path;
    if (path != null) {
      lastDir = File(path).parent.path;
    }
    final key = (path ?? '${src.name}:${src.original.length}').hashCode.toUnsigned(32).toRadixString(16);
    String? copy;
    if (path == null && src.uri == null) {
      // no lasting path or address: keep a copy so it can be reopened from the list
      final d = await _dir('recent');
      if (d != null) {
        copy = '${d.path}${Platform.pathSeparator}$key-${src.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}';
        try {
          await File(copy).writeAsBytes(src.original);
        } catch (_) {
          copy = null;
        }
      }
    }
    String? thumb;
    try {
      final d = await _dir('thumbs');
      final page = src.doc.pages.first;
      const w = 150;
      final h = (w * page.height / page.width).round();
      final im = await page.render(width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF);
      if (im != null && d != null) {
        final c = Completer<ui.Image>();
        ui.decodeImageFromPixels(im.pixels, im.width, im.height, ui.PixelFormat.bgra8888, c.complete);
        final img = await c.future;
        im.dispose();
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        if (png != null) {
          thumb = '${d.path}${Platform.pathSeparator}$key.png';
          await File(thumb).writeAsBytes(png.buffer.asUint8List());
        }
      }
    } catch (e) {
      debugPrint('thumbnail: $e');
    }
    items.removeWhere((r) =>
        (path != null && r.path == path) || (src.uri != null && r.uri == src.uri) || (path == null && src.uri == null && r.name == src.name && r.size == src.original.length));
    items.insert(
        0,
        RecentDoc(
            name: src.name,
            path: path,
            copy: copy,
            uri: src.uri,
            time: DateTime.now(),
            pages: count,
            size: src.original.length,
            locked: src.protection.encrypted,
            thumb: thumb));
    while (items.length > max) {
      _deleteFiles(items.removeLast());
    }
    notifyListeners();
    await _save();
  }

  void _deleteFiles(RecentDoc r) {
    for (final f in [r.copy, r.thumb]) {
      if (f == null) continue;
      try {
        File(f).deleteSync();
      } catch (_) {}
    }
  }

  Future<void> remove(RecentDoc r) async {
    items.remove(r);
    _deleteFiles(r);
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    for (final r in items) {
      _deleteFiles(r);
    }
    items = [];
    notifyListeners();
    await _save();
  }

  /// A saved file's folder becomes the starting folder too.
  Future<void> noteFolder(String? filePath) async {
    if (filePath == null) return;
    lastDir = File(filePath).parent.path;
    await _save();
  }
}

// ---------------------------------------------------------------------------
// Tabs
// ---------------------------------------------------------------------------

/// What a document tab can ask of the window that holds the tabs.
abstract class TabHost {
  Recents get recents;

  /// Open a file (a picker when [path] and [bytes] are null) in a new tab.
  Future<void> openInNewTab({String? path, Uint8List? bytes, String? name, String? uri});

  /// Close a tab (the last tab just goes back to the start page).
  void closeTab(EditorState s);
  void nextTab(int step);
  void tabsChanged();
}

class TabStrip extends StatelessWidget {
  const TabStrip({super.key, required this.tabs, required this.current, required this.onSelect, required this.onClose, required this.onNew});
  final List<EditorState> tabs;
  final int current;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onClose;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHighest,
      child: SizedBox(
        height: 36,
        child: Row(children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: tabs.length,
              itemBuilder: (_, i) {
                final s = tabs[i], sel = i == current;
                final locked = s.sources.isNotEmpty && s.sources.first.protection.encrypted;
                return Padding(
                  padding: const EdgeInsets.only(left: 4, top: 4),
                  child: Material(
                    color: sel ? cs.surface : Colors.transparent,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                    child: InkWell(
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                      onTap: () => onSelect(i),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 120, maxWidth: 220),
                        child: Padding(
                          padding: const EdgeInsets.only(left: 10, right: 2),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(s.hasDoc ? (locked ? Icons.lock_outline : Icons.picture_as_pdf_outlined) : Icons.home_outlined, size: 15, color: locked ? Colors.amber.shade800 : null),
                            if (s.sources.isNotEmpty && Cloud.placeOf(path: s.sources.first.path, uri: s.sources.first.uri) != null)
                              Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: CloudBadge(Cloud.placeOf(path: s.sources.first.path, uri: s.sources.first.uri)!, compact: true)),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '${s.changed ? '• ' : ''}${s.hasDoc ? s.title : 'Start'}',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 13, fontWeight: sel ? FontWeight.w600 : FontWeight.normal),
                              ),
                            ),
                            IconButton(
                              tooltip: s.hasDoc ? 'Close document (Ctrl+W)' : 'Close tab',
                              visualDensity: VisualDensity.compact,
                              iconSize: 15,
                              onPressed: () => onClose(i),
                              icon: const Icon(Icons.close),
                            ),
                          ]),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(tooltip: 'Open a PDF or e-book in a new tab (Ctrl+T)', iconSize: 18, onPressed: onNew, icon: const Icon(Icons.add)),
          const SizedBox(width: 8),
          Tooltip(
            message: 'About PDF Editor',
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => showAbout(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.info_outline, size: 15, color: cs.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Text('v$appVersion', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
          const SizedBox(width: 6),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Start page: everything opened before
// ---------------------------------------------------------------------------

class StartPage extends StatefulWidget {
  const StartPage({super.key, required this.recents, required this.onOpen, required this.onPick, required this.onOpenNewTab, this.accent, this.onOpenFrom, this.onOpenAccount, this.onConnect});
  final Recents recents;
  /// Open a file from a cloud service (a folder on computers; null = the system picker on Android).
  final void Function(CloudPlace? place)? onOpenFrom;
  final void Function(CloudAccount account)? onOpenAccount;
  final void Function(CloudKind kind)? onConnect;
  final Future<void> Function(RecentDoc r) onOpen;
  final Future<void> Function(RecentDoc r) onOpenNewTab;
  final VoidCallback onPick;
  final Color? accent;

  @override
  State<StartPage> createState() => _StartPageState();
}

class _StartPageState extends State<StartPage> {
  String _q = '';

  @override
  void initState() {
    super.initState();
    widget.recents.addListener(_changed);
    Cloud.found.addListener(_changed);
    CloudAccounts.instance.addListener(_changed);
    widget.recents.check();
  }

  @override
  void dispose() {
    widget.recents.removeListener(_changed);
    Cloud.found.removeListener(_changed);
    CloudAccounts.instance.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  String _when(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    if (d.inDays < 7) return '${d.inDays} d ago';
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }

  Widget _cloudRow(BuildContext context) {
    final places = Cloud.places();
    final android = !kIsWeb && Platform.isAndroid;
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text('Cloud storage:', style: Theme.of(context).textTheme.titleSmall),
      for (final a in CloudAccounts.instance.accounts)
        ActionChip(
          avatar: Icon(a.kind.provider.icon, size: 18, color: a.kind.provider.color),
          label: Text(a.label),
          tooltip: 'Open a PDF from ${a.label}',
          onPressed: () => widget.onOpenAccount?.call(a),
        ),
      for (final k in CloudKind.values)
        if (!CloudAccounts.instance.accounts.any((a) => a.kind == k))
          ActionChip(
            avatar: Icon(k.provider.icon, size: 18, color: k.provider.color),
            label: Text('Connect ${k.label}'),
            tooltip: 'Sign in to ${k.label} to open and save PDFs there',
            onPressed: () => widget.onConnect?.call(k),
          ),
      if (android)
        ActionChip(
          avatar: const Icon(Icons.cloud_outlined, size: 18),
          label: const Text('Other cloud apps…'),
          tooltip: 'Open a PDF from any cloud app; saving puts it straight back',
          onPressed: () => widget.onOpenFrom!(null),
        ),
      for (final p in places)
        ActionChip(
          avatar: Icon(p.provider.icon, size: 18, color: p.provider.color),
          label: Text('${p.label} folder'),
          tooltip: 'Open a PDF from ${p.label}\n${p.path}',
          onPressed: () => widget.onOpenFrom!(p),
        ),
      IconButton(
        tooltip: 'Add a cloud service',
        icon: const Icon(Icons.help_outline, size: 18),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Cloud storage'),
            content: Text(
                '${Cloud.setupHelp()}\n\nDocuments opened from a cloud service are saved straight back to it; the service syncs the change to your other devices.'),
            actions: [
              if (!android)
                TextButton(
                    onPressed: () {
                      Cloud.warm();
                      widget.recents.check();
                      Navigator.pop(c);
                    },
                    child: const Text('Look again')),
              FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK')),
            ],
          ),
        ),
      ),
    ]);
  }

  String _size(int b) => b > 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).ceil()} KB';

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent ?? Theme.of(context).colorScheme.primary;
    final q = _q.toLowerCase();
    final list = widget.recents.items.where((r) => q.isEmpty || r.name.toLowerCase().contains(q) || r.folder.toLowerCase().contains(q)).toList();
    return Material(
      type: MaterialType.transparency,
      child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.picture_as_pdf_outlined, size: 40, color: accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Recent documents', style: Theme.of(context).textTheme.headlineSmall),
                  Text('PDF Editor · version $appVersion', style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              FilledButton.icon(style: FilledButton.styleFrom(backgroundColor: accent), onPressed: widget.onPick, icon: const Icon(Icons.folder_open), label: const Text('Open PDF…')),
            ]),
            if (widget.recents.lastDir != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 52),
                child: Text('Opens in: ${widget.recents.lastDir}', style: Theme.of(context).textTheme.bodySmall, overflow: TextOverflow.ellipsis),
              ),
            if (widget.onOpenFrom != null) ...[
              const SizedBox(height: 14),
              _cloudRow(context),
            ],
            const SizedBox(height: 14),
            if (widget.recents.items.isNotEmpty)
              Row(children: [
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a document', isDense: true, border: OutlineInputBorder()),
                    onChanged: (v) => setState(() => _q = v),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: widget.recents.clear, child: const Text('Clear list')),
              ]),
            const SizedBox(height: 10),
            Expanded(
              child: widget.recents.items.isEmpty
                  ? const Center(child: Text('Documents and e-books you open will be listed here.\nYour files stay on this device.', textAlign: TextAlign.center))
                  : ListView.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final r = list[i];
                        final ok = r.exists;
                        final thumb = r.thumb != null && File(r.thumb!).existsSync() ? r.thumb : null;
                        return ListTile(
                          enabled: ok,
                          onTap: ok ? () => widget.onOpen(r) : null,
                          leading: SizedBox(
                            width: 44,
                            height: 56,
                            child: DecoratedBox(
                              decoration: BoxDecoration(border: Border.all(color: Colors.black12), color: Colors.white),
                              child: thumb != null ? Image.file(File(thumb), fit: BoxFit.contain) : const Icon(Icons.picture_as_pdf_outlined, color: Colors.black38),
                            ),
                          ),
                          title: Row(children: [
                            if (r.locked) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(Icons.lock_outline, size: 16, color: Colors.amber.shade800)),
                            Flexible(child: Text(r.name, overflow: TextOverflow.ellipsis)),
                            if (r.cloud != null) Padding(padding: const EdgeInsets.only(left: 6), child: CloudBadge(r.cloud!)),
                          ]),
                          subtitle: Text(
                            [
                              if (!ok) 'File not found',
                              if (r.folder.isNotEmpty) r.folder,
                              if (r.pages > 0) '${r.pages} page${r.pages == 1 ? '' : 's'}',
                              if (r.size > 0) _size(r.size),
                              'opened ${_when(r.time)}',
                            ].join('  ·  '),
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (ok) IconButton(tooltip: 'Open in a new tab', onPressed: () => widget.onOpenNewTab(r), icon: const Icon(Icons.open_in_new)),
                            IconButton(tooltip: 'Remove from the list', onPressed: () => widget.recents.remove(r), icon: const Icon(Icons.close)),
                          ]),
                        );
                      },
                    ),
            ),
          ]),
        ),
      ),
      ),
    );
  }
}
