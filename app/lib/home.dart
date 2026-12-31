import 'dart:async';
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
import 'package:pdfrx/pdfrx.dart' as px;

import 'docs.dart';
import 'book.dart';
import 'book_pdf.dart';
import 'cloud.dart';
import 'cloud_accounts.dart';
import 'cloud_ui.dart';
import 'convert.dart';
import 'edit_text.dart';
import 'export.dart';
import 'signatures.dart';
import 'files.dart';
import 'fonts.dart';
import 'image_edit.dart';
import 'ocr.dart';
import 'page_view.dart';
import 'pdfium_text.dart';
import 'state.dart';

const accent = Color(0xFFD6342C);

class Home extends StatefulWidget {
  const Home({super.key, required this.s, this.initialPaths = const [], this.host});
  final EditorState s;
  /// The window's tabs (null when used on its own, e.g. in tests).
  final TabHost? host;
  final List<String> initialPaths;
  @override
  State<Home> createState() => _HomeState();
}

typedef _Anchor = ({int page, double x, double y, double before, double all, double widest});

class _HomeState extends State<Home> {
  EditorState get s => widget.s;
  late final ScrollController _scroll = ScrollController(initialScrollOffset: s.scrollOffset);
  TabHost? get host => widget.host;
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();
  bool _sideOpen = true;
  bool _busy = false;
  String _busyText = '';

  @override
  void initState() {
    super.initState();
    s.addListener(_onState);
    fileProgress.addListener(_redraw);
    Cloud.found.addListener(_redraw);
    CloudAccounts.instance.addListener(_redraw);
    _scroll.addListener(_trackPage);
    _scroll.addListener(() => s.scrollOffset = _scroll.offset);
    s.askPassword = _askPassword;
    SystemFonts.prewarm();
    if (host == null) openChannel.setMethodCallHandler(_onPlatform);
    AiSettings.load().then((a) => s.ai = a);
    s.loadMode();
    WidgetsBinding.instance.addPostFrameCallback((_) => _launch());
  }

  @override
  void dispose() {
    s.removeListener(_onState);
    fileProgress.removeListener(_redraw);
    Cloud.found.removeListener(_redraw);
    CloudAccounts.instance.removeListener(_redraw);
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _onState() {
    setState(() {});
    if (s.pending != null) WidgetsBinding.instance.addPostFrameCallback((_) => _openPending());
  }

  bool _openingPending = false;

  /// Open the file the tab was created for.
  Future<void> _openPending() async {
    final p = s.pending;
    if (p == null || _openingPending) return;
    _openingPending = true;
    s.pending = null;
    try {
      if (p.bytes != null) {
        await _run('Opening…', () async {
          await s.openBytes(p.bytes!, p.name ?? 'document.pdf', path: p.path, uri: p.uri);
          _afterOpen();
        });
      } else if (p.path != null) {
        await _openPath(p.path!);
      }
    } finally {
      _openingPending = false;
    }
  }

  Future<String?> _askPassword(String name, bool retry) async {
    if (!mounted) return null;
    final c = TextEditingController();
    var hide = true;
    setState(() => _busy = false);
    final r = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
              builder: (ctx, set) => AlertDialog(
                icon: const Icon(Icons.lock_outline),
                title: const Text('Password-protected PDF'),
                content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('“$name” needs a password to open.'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: c,
                    autofocus: true,
                    obscureText: hide,
                    onSubmitted: (v) => Navigator.pop(ctx, v),
                    decoration: InputDecoration(
                      labelText: 'Password',
                      border: const OutlineInputBorder(),
                      errorText: retry ? 'That password isn’t right — try again' : null,
                      suffixIcon: IconButton(onPressed: () => set(() => hide = !hide), icon: Icon(hide ? Icons.visibility : Icons.visibility_off)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text('Once open, you can save a copy without the password.', style: TextStyle(fontSize: 12)),
                ]),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Open')),
                ],
              ),
            ));
    if (mounted) setState(() => _busy = true);
    return r;
  }

  Protection get _protection {
    for (final x in s.sources) {
      if (x.protection.encrypted) return x.protection;
    }
    return Protection.none;
  }

  /// Text size of an e-book.
  Widget _bookSizeButton() => PopupMenuButton<double>(
        tooltip: 'Text size of this e-book',
        icon: const Icon(Icons.format_size),
        initialValue: EditorState.bookSize,
        onSelected: (z) async {
          if (z == EditorState.bookSize || !await _confirmDiscard()) return;
          await _endEdit();
          await _run('Laying out the book…', () => s.resizeBook(z));
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scroll.hasClients) _scroll.jumpTo(math.min(_pageTop(s.currentPage), _scroll.position.maxScrollExtent));
          });
        },
        itemBuilder: (_) => [for (final e in bookSizes.entries) CheckedPopupMenuItem(value: e.value, checked: e.value == EditorState.bookSize, child: Text(e.key))],
      );

  /// The document's table of contents.
  Future<void> _contentsDialog() async {
    final at = [for (var i = 0; i < s.sources.length; i++) i].where((i) => s.pages.any((p) => p.src == i)).firstOrNull;
    if (at == null) return;
    final list = <(int, String, int)>[];
    void add(List<px.PdfOutlineNode> l, int level) {
      for (final n in l) {
        final page = n.dest?.pageNumber;
        final i = page == null ? -1 : s.pages.indexWhere((p) => p.src == at && p.index == page - 1);
        if (n.title.trim().isNotEmpty) list.add((level, n.title.trim(), i));
        add(n.children, level + 1);
      }
    }

    try {
      add(await s.sources[at].doc.loadOutline(), 0);
    } catch (e) {
      debugPrint('contents: $e');
    }
    if (!mounted) return;
    if (list.isEmpty) return _toast('This document has no table of contents');
    final go = await showDialog<int>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Contents'),
              contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
              content: SizedBox(
                width: 460,
                height: 520,
                child: ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, k) {
                      final (level, title, i) = list[k];
                      return ListTile(
                          dense: true,
                          enabled: i >= 0,
                          contentPadding: EdgeInsets.only(left: 14.0 + 18 * math.min(level, 5), right: 14),
                          title: Text(title),
                          trailing: i < 0 ? null : Text('${i + 1}'),
                          onTap: () => Navigator.pop(c, i));
                    }),
              ),
              actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
            ));
    if (go != null) _goTo(go);
  }

  Widget _protectionButton() {
    final pr = _protection;
    final on = pr.encrypted;
    return Tooltip(
      message: on ? '${pr.label}${pr.method.isEmpty ? '' : ' · ${pr.method}'}\nClick for details or to remove the password' : 'Not password protected',
      child: TextButton.icon(
        onPressed: _showProtection,
        style: TextButton.styleFrom(foregroundColor: on ? Colors.amber.shade900 : Colors.green.shade700, visualDensity: VisualDensity.compact),
        icon: Icon(on ? Icons.lock_outline : Icons.lock_open_outlined, size: 18),
        label: Text(on ? 'Protected' : 'No password'),
      ),
    );
  }

  Future<void> _showProtection() async {
    final pr = _protection;
    final src = s.sources.firstWhere((x) => x.protection.encrypted, orElse: () => s.sources.first);
    final go = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
              icon: Icon(pr.encrypted ? Icons.lock_outline : Icons.lock_open_outlined, color: pr.encrypted ? Colors.amber.shade900 : Colors.green.shade700),
              title: Text(pr.encrypted ? 'This PDF is password protected' : 'This PDF is not password protected'),
              content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (pr.encrypted) ...[
                  Text(pr.openPassword ? '• Needs a password to open' : '• Opens without a password, but has an owner password'),
                  if (pr.method.isNotEmpty) Text('• Encryption: ${pr.method}'),
                  Text(pr.restrictions.isEmpty ? '• No restrictions on printing, copying or changes' : '• Blocks: ${pr.restrictions.join(', ')}'),
                  const SizedBox(height: 12),
                  const Text('It’s unlocked here for viewing and editing. “Remove password” saves a copy of the original without any password or restrictions. Saving your edits also writes a PDF without the password.'),
                ] else
                  const Text('Anyone can open, print and copy from this file.'),
              ]),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
                if (pr.encrypted) FilledButton.icon(onPressed: () => Navigator.pop(ctx, 'remove'), icon: const Icon(Icons.lock_open), label: const Text('Remove password…')),
              ],
            ));
    if (go != 'remove') return;
    final base = src.name.replaceAll(docEnding, '');
    final uri = await _saveAs(
        dialogTitle: 'Save without password', fileName: '$base-unlocked.pdf', bytes: src.bytes, mimeType: 'application/pdf', dir: _startDir);
    if (uri == null) return;
    _toast('Saved a copy without the password');
  }

  /// Folder the file dialogs start in: where the last file was opened from.
  String? get _startDir => host?.recents.lastDir;

  /// Close this tab's document; the tab shows the list of recent documents.
  Future<void> _closeDoc() async {
    await _endEdit();
    if (!await _confirmDiscard()) return;
    await s.clear();
    s.title = 'PDF Editor';
    s.scrollOffset = 0;
    PageRenderer.clear();
    s.touch();
    host?.tabsChanged();
  }

  Future<void> _openRecent(RecentDoc r) async {
    if (!await _confirmDiscard()) return;
    await _run('Opening…', () async {
      final (bytes, uri) = await _readRecent(r);
      await s.openBytes(bytes, r.name, path: r.path, uri: uri);
      _afterOpen();
    });
  }

  /// A recent document's bytes (from its cloud app on Android when it has an address).
  Future<(Uint8List, String?)> _readRecent(RecentDoc r) async {
    if (CloudAccounts.isCloud(r.uri)) return ((await CloudAccounts.instance.open(r.uri!)).bytes!, r.uri);
    if (r.uri != null && isAndroid) {
      final f = await androidOpen(r.uri);
      if (f?.bytes == null) throw const FileProblem('Opening was cancelled');
      return (f!.bytes!, r.uri);
    }
    final p = r.openable;
    if (p == null) throw const FileProblem('That file can’t be opened any more');
    return (await readPdfFile(p), null);
  }

  /// Open a PDF from a cloud service: its folder on a computer, the system
  /// picker (Google Drive, OneDrive, Dropbox…) on Android.
  Future<void> _openFromCloud(CloudPlace? place) => _pickOpen(dir: place?.path);

  /// Save a copy into a cloud service (its folder, or the system picker on Android).
  Future<void> _saveToCloud(CloudPlace? place) async {
    await _endEdit();
    if (s.pages.isEmpty) return;
    Uint8List? bytes;
    await _run('Building PDF…', () async => bytes = await buildPdf(s, s.pages));
    if (bytes == null) return;
    final base = s.title.replaceAll(docEnding, '');
    await _run('Saving…', () async {
      final uri = await _saveAs(
          dialogTitle: place == null ? 'Save PDF' : 'Save to ${place.label}', fileName: '$base.pdf', bytes: bytes!, mimeType: 'application/pdf', dir: place?.path ?? _startDir);
      if (uri == null) return;
      final where = uri.scheme == 'file' ? Cloud.placeOf(path: uri.toFilePath()) : Cloud.placeOf(uri: '$uri');
      _toast('Saved${where == null ? '' : ' to ${where.label}'}${where != null && uri.scheme == 'file' ? ' — it will sync to your other devices' : ''}');
    });
  }

  /// Sign in to a cloud service, then show its files.
  Future<void> _connect(CloudKind k) async {
    final a = await connectCloud(context, k);
    if (a != null && mounted) await _openFromAccount(a);
  }

  Future<void> _openFromAccount(CloudAccount a) async {
    final i = await pickFromCloud(context, a);
    if (i == null || !mounted) return;
    if (!await _confirmDiscard()) return;
    // the account may have been signed in to again while browsing: its address stays the same
    await _run('Opening…', () async {
      final f = await CloudAccounts.instance.open(CloudAccounts.uriOf(a, i.id));
      await s.openBytes(f.bytes!, f.name, uri: f.uri);
      _afterOpen();
    });
  }

  /// Save a copy into a connected account.
  Future<bool> _saveToAccount(CloudAccount a, {Uint8List? ready}) async {
    await _endEdit();
    if (s.pages.isEmpty) return false;
    var bytes = ready;
    if (bytes == null) {
      await _run('Building PDF…', () async => bytes = await buildPdf(s, s.pages));
      if (bytes == null) return false;
    }
    if (!mounted) return false;
    final t = await pickCloudTarget(context, a, '${s.title.replaceAll(docEnding, '')}.pdf');
    if (t == null) return false;
    var ok = false;
    await _run('Saving…', () async {
      final r = t.replace;
      if (r == null) {
        await CloudAccounts.instance.create(a, t.folder, t.name, bytes!);
      } else {
        await CloudAccounts.instance.save(CloudAccounts.uriOf(a, r.id), bytes!, rev: r.rev);
      }
      ok = true;
      _toast('Saved ${t.name} to ${a.kind.label}');
    });
    return ok;
  }

  /// Save over the cloud document this one was opened from.
  Future<bool> _saveBack(SourceDoc d, Uint8List bytes) async {
    var ok = false, conflict = false;
    Future<void> put(String rev) => _run('Saving…', () async {
          try {
            await CloudAccounts.instance.save(d.uri!, bytes, rev: rev);
            d.cloudRev = CloudAccounts.instance.revOf(d.uri);
            ok = true;
          } on CloudConflict {
            conflict = true;
          }
        });
    await put(d.cloudRev);
    if (conflict && mounted) {
      final r = await showDialog<String>(
          context: context,
          builder: (c) => AlertDialog(
                title: const Text('Changed in the cloud'),
                content: Text('“${d.name}” was changed somewhere else after you opened it. Replacing it overwrites that change.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                  TextButton(onPressed: () => Navigator.pop(c, 'replace'), child: const Text('Replace')),
                  FilledButton(onPressed: () => Navigator.pop(c, 'copy'), child: const Text('Save a copy')),
                ],
              ));
      if (r == 'replace') await put('');
      if (r == 'copy') {
        final u = Uri.parse(d.uri!);
        final a = CloudAccounts.instance.accounts.where((x) => x.kind.name == u.host && x.id == u.pathSegments.first).firstOrNull;
        if (a != null) await _saveToAccount(a, ready: bytes);
        return false;
      }
    }
    if (ok) _toast('Saved ${d.name} to ${Cloud.placeOf(uri: d.uri)?.provider.label ?? 'the cloud'}');
    return ok;
  }

  Widget _cloudMenu() {
    final accounts = CloudAccounts.instance.accounts;
    final places = Cloud.places();
    final android = !kIsWeb && Platform.isAndroid;
    return PopupMenuButton<int>(
      tooltip: 'Cloud storage: open from or save to OneDrive, Google Drive, iCloud Drive, Dropbox…',
      icon: const Icon(Icons.cloud_outlined),
      onSelected: (i) {
        if (i >= 3000) _saveToAccount(accounts[i - 3000]);
        if (i >= 2000 && i < 3000) _openFromAccount(accounts[i - 2000]);
        if (i <= -10) _connect(CloudKind.values[-10 - i]);
        if (i == -4) cloudAccountsDialog(context);
        if (i == -1) _openFromCloud(null);
        if (i == -2) _saveToCloud(null);
        if (i >= 1000 && i < 2000) _saveToCloud(places[i - 1000]);
        if (i >= 0 && i < 1000) _openFromCloud(places[i]);
        if (i == -3) {
          showDialog<void>(
              context: context,
              builder: (c) => AlertDialog(
                  title: const Text('Cloud storage'),
                  content: Text(Cloud.setupHelp()),
                  actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))]));
        }
      },
      itemBuilder: (_) => [
        for (var i = 0; i < accounts.length; i++) ...[
          PopupMenuItem(value: 2000 + i, child: ListTile(dense: true, leading: Icon(accounts[i].kind.provider.icon, color: accounts[i].kind.provider.color), title: Text('Open from ${accounts[i].label}'))),
          if (s.hasDoc) PopupMenuItem(value: 3000 + i, child: ListTile(dense: true, leading: Icon(Icons.cloud_upload_outlined, color: accounts[i].kind.provider.color), title: Text('Save a copy to ${accounts[i].label}'))),
        ],
        for (final k in CloudKind.values)
          if (!accounts.any((a) => a.kind == k)) PopupMenuItem(value: -10 - k.index, child: ListTile(dense: true, leading: Icon(k.provider.icon, color: k.provider.color), title: Text('Connect ${k.label}…'))),
        const PopupMenuItem(value: -4, child: ListTile(dense: true, leading: Icon(Icons.manage_accounts_outlined), title: Text('Cloud accounts…'))),
        if (android || places.isNotEmpty) const PopupMenuDivider(),
        if (android) ...[
          const PopupMenuItem(value: -1, child: ListTile(dense: true, leading: Icon(Icons.folder_open), title: Text('Open from another cloud app…'))),
          if (s.hasDoc) const PopupMenuItem(value: -2, child: ListTile(dense: true, leading: Icon(Icons.cloud_upload_outlined), title: Text('Save a copy to another cloud app…'))),
        ] else ...[
          for (var i = 0; i < places.length; i++)
            PopupMenuItem(value: i, child: ListTile(dense: true, leading: Icon(places[i].provider.icon, color: places[i].provider.color), title: Text('Open from ${places[i].label} folder'))),
          if (s.hasDoc) ...[
            if (places.isNotEmpty) const PopupMenuDivider(),
            for (var i = 0; i < places.length; i++)
              PopupMenuItem(
                  value: 1000 + i,
                  child: ListTile(dense: true, leading: Icon(Icons.cloud_upload_outlined, color: places[i].provider.color), title: Text('Save a copy to ${places[i].label} folder'))),
          ],
        ],
        const PopupMenuDivider(),
        const PopupMenuItem(value: -3, child: ListTile(dense: true, leading: Icon(Icons.help_outline), title: Text('Help with cloud storage'))),
      ],
    );
  }

  // ---------- opening ----------
  Future<void> _launch() async {
    if (s.pending != null) return _openPending();
    if (host != null) return;
    final paths = widget.initialPaths.where(isReadable).toList();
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
      if (!await _confirmDiscard()) return;
      await _run('Opening…', () async {
        final f = await fromAndroid(data);
        if (f == null) return;
        await s.openBytes(f.bytes!, f.name, uri: f.uri);
        _afterOpen();
      });
    }
  }

  Future<void> _openPath(String path) => _run('Opening…', () async {
        await s.openPath(path);
        _afterOpen();
      });

  void _afterOpen() {
    _fitWidth();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    host?.recents.add(s);
    host?.tabsChanged();
    if (s.missingChars.isNotEmpty) _toast('Some characters in this book can’t be shown on this device (${s.missingChars.runes.take(5).map(String.fromCharCode).join(' ')}…)');
    final pr = _protection;
    if (pr.encrypted) {
      _toast('${pr.label}${pr.method.isEmpty ? '' : ' (${pr.method})'} — unlocked for editing. Use the lock button to save a copy without the password.');
    }
  }

  Future<void> _pickOpen({String? dir}) async {
    if (!await _confirmDiscard()) return;
    // on Android the system picker reaches Google Drive, OneDrive, Dropbox and the phone
    // itself; documents opened this way are saved straight back where they came from
    PickedPdf? f;
    try {
      f = await pickPdf(dir: dir ?? _startDir);
    } catch (e) {
      return _toast(e is FileProblem ? e.message : 'The file couldn’t be opened: $e');
    }
    if (f == null) return;
    final p = f;
    await _run('Opening…', () async {
      await s.openBytes(p.bytes ?? await readPdfFile(p.path!), p.name, path: p.path, uri: p.uri);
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
    await _endEdit();
    final list = only ?? s.pages;
    if (list.isEmpty) return;
    if (!s.isReady) await _run('Loading the rest of the document…', s.ready);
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
        var ok = false;
        await _run('Saving…', () async {
          await writeFile(target.path!, bytes!);
          ok = true;
        });
        if (!ok) return;
        s.changed = false;
        final where = Cloud.placeOf(path: target.path);
        _toast('Saved ${target.name}${where == null ? '' : ' to ${where.label} — it will sync to your other devices'}');
        return;
      }
      if (CloudAccounts.isCloud(target.uri)) {
        if (await _saveBack(target, bytes!)) s.changed = false;
        return;
      }
      if (target.uri != null) {
        try {
          var ok = false;
          await _run('Saving…', () async => ok = await androidSave(target.uri!, bytes!));
          if (ok) {
            s.changed = false;
            final where = Cloud.placeOf(uri: target.uri);
            _toast('Saved ${target.name}${where == null ? '' : ' to ${where.provider.label}'}');
            return;
          }
        } catch (_) {}
        _toast('This file can’t be overwritten — choose where to save a copy');
      }
    }
    final base = s.title.replaceAll(docEnding, '');
    final uri = await _saveAs(dialogTitle: 'Save PDF', fileName: '$base${s.book != null && only == null ? '' : suffix}.pdf', bytes: bytes!, mimeType: 'application/pdf', dir: _startDir);
    if (uri == null) return;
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
    final base = s.title.replaceAll(docEnding, '');
    await _run('Splitting…', () async {
      for (final g in groups) {
        final bytes = await buildPdf(s, [for (final i in g) s.pages[i]], flatten: true);
        final label = g.length == 1 ? 'p${g.first + 1}' : 'p${g.first + 1}-${g.last + 1}';
        files.add(('$base-$label.pdf', bytes));
      }
    });
    if (files.isEmpty) return;
    final zip = makeZip(files);
    final uri = await _saveAs(dialogTitle: 'Save split PDFs', fileName: '$base-split.zip', bytes: zip, mimeType: 'application/zip');
    if (uri != null) _toast('Saved ${files.length} files');
  }

  // ---------- helpers ----------
  /// Ask where to save; problems are shown and count as not saved.
  Future<Uri?> _saveAs({String? dialogTitle, required String fileName, required Uint8List bytes, required String mimeType, String? dir}) async {
    try {
      return await saveAs(dialogTitle: dialogTitle, fileName: fileName, bytes: bytes, mimeType: mimeType, dir: dir);
    } catch (e) {
      _toast(e is FileProblem ? e.message : 'The file couldn’t be saved: $e');
      return null;
    }
  }

  Future<void> _run(String text, Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _busyText = text;
    });
    try {
      await job();
    } on CloudCancelled {
      _toast('Cancelled');
    } catch (e, st) {
      debugPrint('$e\n$st');
      _toast(e is FileProblem ? e.message : 'Something went wrong: $e');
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

  static const _gap = 18.0, _endGap = 80.0;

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

  final ScrollController _hscroll = ScrollController();
  Size _viewport = Size.zero;

  /// Zoom around the centre of the view (buttons, keys).
  void _setZoom(double z) => _zoomAt(z, Offset(_viewport.width / 2, _viewport.height / 2));

  /// Zoom keeping the content under [focal] (viewport coordinates) in place. Works while editing.
  void _zoomAt(double z, Offset focal) {
    if (!s.hasDoc || s.pinching) return;
    final nz = z.clamp(.25, 5.0);
    if ((nz - s.zoom).abs() < 1e-4) return;
    final to = _place(_anchorAt(focal), nz, focal);
    _applyZoom(nz, to.v, to.h);
  }

  /// The spot of the document at a point of the view: page, points from the
  /// page's centre line and top; with the page heights before it and in all.
  _Anchor _anchorAt(Offset at) {
    final z = s.zoom;
    final y = (_scroll.hasClients ? _scroll.offset : 0.0) + at.dy, x = (_hscroll.hasClients ? _hscroll.offset : 0.0) + at.dx;
    var before = 0.0, all = 0.0, widest = 0.0, page = -1, py = 0.0;
    for (var i = 0; i < s.pages.length; i++) {
      final v = s.viewSize(s.pages[i]);
      final top = _gap * (i + 1) + all * z;
      if (page < 0 && (y < top + v.height * z + _gap || i == s.pages.length - 1)) {
        page = i;
        before = all;
        py = (y - top) / z;
      }
      all += v.height;
      widest = math.max(widest, v.width);
    }
    return (page: page, x: (x - _contentWidth(widest, z) / 2) / z, y: py, before: before, all: all, widest: widest);
  }

  double _contentWidth(double widest, double z) => math.max(widest * z + 40, _viewport.width);

  /// Scroll offsets that put [a] at [focal] at zoom [z], as far as the document
  /// reaches, and where on the view [a] really ends up.
  ({double v, double h, Offset at}) _place(_Anchor a, double z, Offset focal) {
    final w = _contentWidth(a.widest, z), total = _gap * (s.pages.length + 1) + a.all * z + _endGap;
    final x = w / 2 + a.x * z, y = _gap * (a.page + 1) + (a.before + a.y) * z;
    final h = (x - focal.dx).clamp(0.0, math.max<double>(0.0, w - _viewport.width));
    final v = (y - focal.dy).clamp(0.0, math.max<double>(0.0, total - _viewport.height));
    return (v: v, h: h, at: Offset(x - h, y - v));
  }

  /// New zoom and scroll position in the same frame (one after the other makes the page jump).
  void _applyZoom(double z, double v, double h) {
    s.zoom = z;
    if (_scroll.hasClients) {
      _scroll.jumpTo(_scroll.offset); // stop any scrolling still going on
      _scroll.position.correctPixels(v);
    }
    if (_hscroll.hasClients) {
      _hscroll.jumpTo(_hscroll.offset);
      _hscroll.position.correctPixels(h);
    }
    s.touch();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      s.scrollOffset = _scroll.offset;
      _trackPage();
    });
  }

  // Two-finger pinch (touch screens). While the fingers move, the pages already
  // on screen are only scaled and moved as a picture, which the graphics chip
  // does without rebuilding anything; the real zoom is set when they lift.
  final Map<int, Offset> _touches = {};
  double _pinchDist = 0, _pinchZoom = 1, _panZoom = 1;
  _Anchor? _pinch;
  Offset _pinchFrom = Offset.zero; // where the anchor was on the view at zoom s.zoom
  ({double z, double v, double h})? _pinchTo;
  final ValueNotifier<({double k, Offset d})> _live = ValueNotifier((k: 1, d: Offset.zero));

  void _pinchDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch && e.kind != PointerDeviceKind.stylus) return;
    _touches[e.pointer] = e.localPosition;
    if (_touches.length == 2 && s.hasDoc) _pinchBegin();
  }

  void _pinchBegin() {
    final p = _touches.values.toList();
    _pinchDist = (p[0] - p[1]).distance;
    _pinchZoom = s.zoom;
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.offset); // the first finger may have started scrolling
    if (_hscroll.hasClients) _hscroll.jumpTo(_hscroll.offset);
    _pinchFrom = (p[0] + p[1]) / 2;
    _pinch = _anchorAt(_pinchFrom);
    _pinchTo = null;
    s.pinching = true;
    s.scrollLocked = true;
    s.touch();
  }

  void _pinchMove(PointerMoveEvent e) {
    if (!_touches.containsKey(e.pointer)) return;
    _touches[e.pointer] = e.localPosition;
    final a = _pinch;
    if (!s.pinching || a == null || _touches.length < 2 || _pinchDist < 10) return;
    final p = _touches.values.toList();
    final z = (_pinchZoom * (p[0] - p[1]).distance / _pinchDist).clamp(.25, 5.0);
    final to = _place(a, z, (p[0] + p[1]) / 2);
    final k = z / s.zoom, d = to.at - _pinchFrom * k;
    _pinchTo = (z: z, v: to.v, h: to.h);
    // zooming out or moving far uncovers parts that aren't drawn yet: lay the pages out now
    final vw = _viewport.width, vh = _viewport.height;
    final bare = [
      if (to.v > 0) d.dy / vh,
      (vh - d.dy - vh * k) / vh,
      if (to.h > 0) d.dx / vw,
      if (_contentWidth(a.widest, z) > vw) (vw - d.dx - vw * k) / vw,
    ].reduce(math.max);
    if (bare > .15) {
      _pinchCommit();
      _pinchFrom = to.at;
    } else {
      _live.value = (k: k, d: d);
    }
  }

  void _pinchCommit() {
    final to = _pinchTo;
    _pinchTo = null;
    _live.value = (k: 1, d: Offset.zero);
    if (to != null) _applyZoom(to.z, to.v, to.h);
  }

  void _pinchUp(int pointer) {
    if (_touches.remove(pointer) == null || !s.pinching) return;
    _pinchCommit();
    if (_touches.length >= 2) return _pinchBegin(); // a third finger was down
    _pinch = null;
    s.pinching = false;
    s.scrollLocked = false;
    s.touch(); // re-render pages sharply at the new zoom
  }

  bool get _wide => MediaQuery.of(context).size.width > 760;

  List<int> _selIndexes() {
    if (s.pageSel.isNotEmpty) return [for (var i = 0; i < s.pages.length; i++) if (s.pageSel.contains(s.pages[i].id)) i];
    return s.hasDoc ? [s.currentPage] : [];
  }

  // ---------- page tools ----------
  Future<void> _pageAction(String k) async {
    if (k == 'merge') {
      final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: openExtensions);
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
  /// Add or edit a text annotation. Returns true when a change was made.
  Future<bool> _textDialog(PageItem p, {Offset? at, Annot? edit}) async {
    final c = TextEditingController(text: edit?.text ?? '');
    var size = edit?.size ?? s.fontSize;
    var font = edit?.font ?? s.font;
    var bold = edit?.bold ?? s.bold, italic = edit?.italic ?? s.italic;
    var color = edit?.color ?? s.color;
    final docF = s.docFontByKey(edit?.docFont);
    if (font == 'doc' && docF == null) font = edit?.fam ?? 'sans';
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
                            items: [
                              if (docF != null) DropdownMenuItem(value: 'doc', child: Text('${docF.name} (from PDF)')),
                              const DropdownMenuItem(value: 'sans', child: Text('Helvetica')),
                              const DropdownMenuItem(value: 'serif', child: Text('Times')),
                              const DropdownMenuItem(value: 'mono', child: Text('Courier')),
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
    if (r == null) return false;
    if (r == '\u0000delete' && edit != null) {
      p.annots.removeWhere((x) => x.id == edit.id);
      s.sel = null;
      s.commit();
      return true;
    }
    if (r.trim().isEmpty) return false;
    s
      ..fontSize = size
      ..font = font
      ..bold = bold
      ..italic = italic
      ..color = color;
    if (edit != null) {
      if (font != edit.font && font != 'doc') {
        edit.lsStd = 0; // spacing was measured for the original font
      }
      edit
        ..text = r
        ..size = size
        ..font = font
        ..bold = bold
        ..italic = italic
        ..color = color;
      if (font == 'doc' && docF != null) await _keepDocFont(p, edit);
    } else {
      final a = Annot(id: s.nextId(), type: AType.text, a: at! - Offset(0, size * .6), text: r, size: size, font: font, bold: bold, italic: italic, color: color);
      p.annots.add(a);
      s.sel = (page: p.id, annot: a.id);
    }
    s.commit();
    return true;
  }

  /// Background behind text: none (transparent, the default) or a colour.
  Widget _textBgMenu(Color? cur, Annot? a, void Function(Color?) onPick) {
    final cover = a?.link == null ? null : s.pageById(s.sel?.page ?? -1)?.annots.where((x) => x.id == a!.link).firstOrNull;
    const opts = <(String, Color)>[
      ('White', Colors.white),
      ('Light yellow', Color(0xFFFFF59D)),
      ('Light grey', Color(0xFFEEEEEE)),
      ('Light blue', Color(0xFFDCEBFF)),
      ('Light green', Color(0xFFDFF5E1)),
      ('Black', Colors.black),
    ];
    Widget chip(Color? c) => Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(color: c ?? Colors.transparent, borderRadius: BorderRadius.circular(4), border: Border.all(color: Colors.black38)),
          child: c == null ? const Icon(Icons.block, size: 16, color: Colors.black45) : null,
        );
    return PopupMenuButton<int>(
      constraints: const BoxConstraints(minWidth: 280),
      tooltip: 'Text background: ${cur == null ? 'none (transparent)' : 'colour'}',
      onSelected: (i) => onPick(i < 0 ? null : (i == 99 ? cover!.color : opts[i].$2)),
      itemBuilder: (_) => [
        PopupMenuItem(value: -1, child: Row(children: [chip(null), const SizedBox(width: 10), const Flexible(child: Text('None — transparent (default)'))])),
        const PopupMenuDivider(),
        for (var i = 0; i < opts.length; i++) PopupMenuItem(value: i, child: Row(children: [chip(opts[i].$2), const SizedBox(width: 10), Flexible(child: Text(opts[i].$1))])),
        if (cover != null) PopupMenuItem(value: 99, child: Row(children: [chip(cover.color), const SizedBox(width: 10), const Flexible(child: Text('Page colour'))])),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.format_color_fill, size: 20),
          const SizedBox(width: 4),
          chip(cur),
          const Icon(Icons.arrow_drop_down, size: 18),
        ]),
      ),
    );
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

  /// Place your saved signature (or initials); the first time, create one.
  Future<void> _signature({String kind = 'sig', bool choose = false, bool importImage = false}) async {
    await _endEdit();
    SavedSig? sig = importImage
        ? await createSignatureDialog(context, kind: kind, accent: accent, importImage: true)
        : choose
            ? await manageSignaturesDialog(context, accent: accent)
            : await SignatureStore.preferred(kind);
    if (!choose && !importImage && sig == null && mounted) sig = await createSignatureDialog(context, kind: kind, accent: accent);
    if (sig == null) return;
    await _setPendingImage(sig.png, sig.kind == 'init' ? 60 : 150);
    s.setTool(Tool.signature);
    _toast(sig.kind == 'init' ? 'Click where your initials go' : 'Click where you want to sign');
  }

  /// Sign with a Digital ID (certificate) and save a signed copy.
  Future<void> _signDigitally() async {
    await _endEdit();
    if (!s.hasDoc) return;
    final selA = s.selected;
    final selP = s.sel == null ? null : s.pageById(s.sel!.page);
    final canShow = selA != null && selA.type == AType.image && selP != null;
    final req = await digitalSignDialog(context, hasVisible: canShow, accent: accent);
    if (req == null) return;
    final visible = req.visible && canShow;
    Rect? bounds;
    Uint8List? png;
    var pageIndex = 0;
    if (visible) {
      if (s.totalRot(selP!) != 0) return _toast('Turn the page upright to place a visible digital signature');
      bounds = annotBounds(s, selP, selA!);
      png = s.images[selA.imageKey]?.bytes;
      pageIndex = s.pages.indexOf(selP);
    }
    Uint8List? bytes;
    // the picture becomes the signature's own appearance, so leave it out of the page content
    if (visible) selP!.annots.remove(selA);
    try {
      await _run('Signing…', () async {
        final b = await buildPdf(s, s.pages);
        bytes = await signPdf(b,
            pfx: req.id.pfx,
            password: req.password,
            pageIndex: pageIndex,
            bounds: bounds,
            appearance: png,
            name: req.id.name,
            reason: req.reason,
            location: req.location);
      });
    } finally {
      if (visible) selP!.annots.add(selA!);
    }
    if (bytes == null) return;
    final base = s.title.replaceAll(docEnding, '');
    final uri = await _saveAs(dialogTitle: 'Save signed PDF', fileName: '$base-signed.pdf', bytes: bytes!, mimeType: 'application/pdf', dir: _startDir);
    if (uri == null) return;
    _toast('Signed by ${req.id.name} and saved. Any later change to that file will show the signature as invalid.');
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

  Future<void> _pickTool(Tool t) async {
    await _endEdit();
    if ((t == Tool.edittext || t == Tool.imgarea) && !s.editorMode) {
      s.setEditorMode(true);
      _toast('Editor mode on: you can now change the PDF’s own text and pictures');
    }
    if (t == Tool.signature) {
      _signature();
    } else if (t == Tool.image) {
      _pickImage();
    } else {
      s.setTool(t);
    }
  }

  // ---------- edit existing text ----------
  /// Turn a line of the PDF into an editable text item (covering the original).
  /// With [type] it opens for typing; otherwise it is just selected (to move it).
  Future<Annot?> _editExisting(PageItem p, TLine l, Color bg, Color fg, {bool type = true, Uint8List? patch}) async {
    final fam = RegExp(r'courier|mono|consol', caseSensitive: false).hasMatch(l.font)
        ? 'mono'
        : (RegExp(r'times|roman|serif|georgia|garamond|cambria|minion|book|palatino', caseSensitive: false).hasMatch(l.font) &&
                !RegExp(r'sans', caseSensitive: false).hasMatch(l.font))
            ? 'serif'
            : 'sans';
    // the document's own font: installed copy if there is one, else the embedded one
    final df = l.ocr ? null : await s.bestFontFor(p.src, l.font, bold: l.bold, italic: l.italic, text: l.text);
    // how the line is set in the page: read, not estimated
    ExactLine? ex;
    if (!l.ocr && s.intrinsicRot(p) == 0) {
      try {
        ex = await exactLine(s.sources[p.src].doc, p.index, l).timeout(const Duration(seconds: 5), onTimeout: () => null);
      } catch (e) {
        debugPrint('line settings: $e');
      }
    }
    var size = (l.size * 100 + 1e-6).floor() / 100; // rounded down, never up
    final text = l.text;
    final n = text.runes.length;
    final h = l.bounds.height;
    final t = Annot(id: s.nextId(), type: AType.text, a: l.bounds.topLeft, text: text, size: size, color: fg, bold: l.bold, italic: l.italic, fam: fam, font: fam);
    // Size and spacing that make the replacement as wide as the original line.
    // Large mismatches mean the size is off, so correct the size (within what the
    // line height allows) and only use letter spacing for the small remainder.
    // never larger than the original text: a bigger line would push the layout apart
    final maxSize = size;
    double fit(double Function(double sz) widthAt) {
      var sz = size;
      try {
        var w = widthAt(sz);
        if (w > 0 && n > 3) {
          final r = l.bounds.width / w;
          if (r < .85 || r > 1.15) {
            sz = math.min(maxSize, (sz * r).clamp(h > 0 ? h * .5 : 1.0, h > 0 ? h * 1.6 : 500.0));
            w = widthAt(sz);
          }
        }
        size = sz;
        if (w > 0 && n > 1 && (l.bounds.width / w - 1).abs() > .02) return ((l.bounds.width - w) / n).clamp(-sz * .12, sz * .5);
      } catch (_) {}
      return 0;
    }

    // bold/italic kept: from the text itself or the font it is set in
    if (df != null && df.isBold) t.bold = true;
    t.lsStd = fit((sz) => pdfFont(t..size = sz).measureString(text).width);
    t.size = (size * 100).floor() / 100;
    if (df != null && df.family != null && df.pdfFont(size) != null) {
      t
        ..font = 'doc'
        ..docFont = '${p.src}|${_fontKey(p.src, df)}';
      t.lsDoc = df.covers(text) ? fit((sz) => df.pdfFont(sz)?.measureString(text).width ?? 0) : 0;
      t.size = (size * 100).floor() / 100;
    }
    // on the original's baseline (extracted lines reach a quarter of the size below it)
    if (!l.ocr && h > 0 && (h / l.size - 1).abs() < .12) t.a = Offset(t.a.dx, l.bounds.bottom - h * .25 - textBaseline(t, s));
    if (ex != null) {
      // the stored size, spacing and baseline; nothing is resized to fit
      t
        ..size = (ex.size - l.size).abs() < .01 ? math.min(l.size, ex.size) : (ex.size * 100 + .05).floor() / 100
        ..lsStd = 0
        ..lsDoc = 0;
      final base = textBaseline(t, s), x0 = ex.x.first;
      final sp = spacingOf(t, s, text, ex.x, ex.hs);
      t.a = Offset(x0, ex.base - base);
      // a space starts where its word ends, letter spacing included
      final at = [...ex.x];
      for (var i = 1; i < text.length - 1; i++) {
        if (text[i].trim().isEmpty) at[i] = math.min(at[i + 1], at[i - 1] + advanceOf(t, s, text[i - 1]) * sp.hs + sp.ls);
      }
      t.orig = LineOrigin(
          text: text,
          x: [for (final v in at) v - x0, at.last + advanceOf(t, s, text[text.length - 1]) * sp.hs - x0],
          base: base,
          at: t.a,
          size: t.size,
          font: fontKeyOf(t, s),
          bold: t.bold,
          italic: t.italic,
          color: t.color,
          hs: sp.hs,
          ls: sp.ls,
          ws: sp.ws);
    }
    // stretched text is reported too small: cover its real height (the background sampled around it holds ink)
    if (ex != null && ex.size > l.size * 1.03) patch = null;
    final covers = ex == null || patch != null ? l.bounds : l.bounds.expandToInclude(Rect.fromLTRB(l.bounds.left, ex.base - ex.size * .75, l.bounds.right, ex.base + ex.size * .25));
    final wo = Annot(id: s.nextId(), type: AType.whiteout, a: covers.topLeft - const Offset(1, 1), b: covers.bottomRight + const Offset(1, 1), color: bg);
    if (patch != null) {
      // not a box: the page's own background, so the edited text sits on it transparently
      try {
        final fr = await (await ui.instantiateImageCodec(patch)).getNextFrame();
        final key = 'bg${wo.id}';
        s.images[key] = ImgData(patch, fr.image);
        wo.imageKey = key;
      } catch (_) {}
    }
    t.link = wo.id;
    p.annots.addAll([wo, t]);
    s.sel = (page: p.id, annot: t.id);
    if (type) {
      _editOrig[t.id] = text;
      _editPos[t.id] = t.a;
      s.editingText = t.id;
      s.selAll = true;
      s.touch();
    } else {
      s.commit();
    }
    return t;
  }

  final Map<int, Offset> _editPos = {}; // where a line being edited started (moving it counts as a change)

  final Map<int, String> _editOrig = {}; // original text of lines being edited in place

  /// Finish typing into the inline text field (click elsewhere, Esc, tool change, save).
  Future<void> _endEdit() async {
    final id = s.editingText;
    if (id == null) return;
    s.editingText = null;
    s.selAll = false;
    PageItem? pg;
    Annot? a;
    for (final p in s.pages) {
      for (final x in p.annots) {
        if (x.id == id) {
          pg = p;
          a = x;
        }
      }
    }
    if (pg == null || a == null) return s.touch();
    final orig = _editOrig.remove(id);
    final pos = _editPos.remove(id);
    final moved = pos != null && (pos - a.a).distance > .5;
    final link = a.link;
    if (a.text.trim().isEmpty || (orig != null && orig == a.text && !moved && !_styleChanged.remove(id))) {
      // nothing typed / unchanged existing text: remove the cover again
      pg.annots.removeWhere((x) => x.id == id || (link != null && x.id == link && (orig != null || a!.text.trim().isEmpty)));
      if (s.sel?.annot == id) s.sel = null;
      if (orig == null && a.text.trim().isEmpty) {
        s.touch();
      } else {
        s.touch();
      }
      return;
    }
    _styleChanged.remove(id);
    if (a.font == 'doc') await _keepDocFont(pg, a);
    s.commit();
  }

  final Set<int> _styleChanged = {};

  /// Text in a document font stays in that font. When the PDF's embedded copy
  /// lacks a typed character, switch to the same font installed on this device;
  /// only characters no copy has are shown in the closest standard font.
  Future<void> _keepDocFont(PageItem p, Annot a) async {
    final df = s.docFontByKey(a.docFont);
    if (df == null) return;
    a.fallback = !df.usable || df.family == null;
    final miss = df.missing(a.text);
    if (miss.isEmpty || p.src < 0) return;
    final sys = await s.bestFontFor(p.src, df.name, bold: a.bold, italic: a.italic);
    if (sys != null && !identical(sys, df) && sys.missing(a.text).length < miss.length) {
      final same = a.orig != null && fontKeyOf(a, s) == a.orig!.font;
      a.docFont = '${p.src}|${_fontKey(p.src, sys)}';
      a.lsDoc = 0;
      if (same) a.orig = a.orig!.withFont(fontKeyOf(a, s)); // the same font, still set like the original
      a.fallback = false;
      s.touch();
      return;
    }
    if (_warnedMissing.add(a.id)) {
      _toast('“${df.name}” in this PDF has no ${miss.take(6).join(' ')} — ${miss.length == 1 ? 'it is' : 'they are'} shown in a similar font; the rest stays in the document’s font');
    }
  }

  final Set<int> _warnedMissing = {};

  /// Fonts of the current document that text can be written in: (key for Annot.docFont, font).
  List<(String, DocFont)> _documentFonts(Annot? a) {
    final pid = s.sel?.page;
    final p = pid == null ? null : s.pageById(pid);
    final src = p?.src ?? (s.sources.isEmpty ? -1 : 0);
    final fonts = s.docFonts[src];
    if (fonts == null) return const [];
    final seen = <String>{};
    final out = <(String, DocFont)>[];
    // the item's own font first
    final own = s.docFontByKey(a?.docFont);
    if (own != null && a?.docFont != null) {
      out.add((a!.docFont!, own));
      seen.add(own.name);
    }
    for (final e in fonts.entries) {
      final f = e.value;
      if (!f.usable || f.family == null || seen.contains(f.name)) continue;
      seen.add(f.name);
      out.add(('$src|${e.key}', f));
    }
    return out.take(24).toList();
  }

  /// New text takes the font (and size and style) of the document text nearest to it.
  Future<void> _matchNewText(PageItem p, Annot a) async {
    if (!s.matchFont || p.src < 0 || s.intrinsicRot(p) != 0) return;
    await s.ensureLines(p);
    final lines = s.linesOf(p).where((l) => !l.ocr && l.font.isNotEmpty && !s.coveredByWhiteout(p, l.bounds)).toList();
    if (lines.isEmpty) return;
    final at = a.a + Offset(0, a.size * .6);
    TLine? best;
    var bestD = double.infinity;
    for (final l in lines) {
      final b = l.bounds;
      final dy = at.dy < b.top ? b.top - at.dy : (at.dy > b.bottom ? at.dy - b.bottom : 0.0);
      final dx = at.dx < b.left ? b.left - at.dx : (at.dx > b.right ? at.dx - b.right : 0.0);
      final d = dy + dx * .3;
      if (d < bestD) {
        bestD = d;
        best = l;
      }
    }
    // far from everything: the font used most on the page
    if (best == null || bestD > best.size * 6) {
      final weight = <String, int>{};
      for (final l in lines) {
        weight[l.font] = (weight[l.font] ?? 0) + l.text.length;
      }
      final top = weight.entries.reduce((x, y) => x.value >= y.value ? x : y).key;
      best = lines.where((l) => l.font == top).reduce((x, y) => x.text.length >= y.text.length ? x : y);
    }
    final l = best;
    final df = await s.bestFontFor(p.src, l.font, bold: l.bold, italic: l.italic);
    if (!p.annots.contains(a)) return;
    final oldSize = a.size;
    a
      ..size = (l.size * 2).floor() / 2 // the nearest text's size, never rounded up
      ..bold = l.bold
      ..italic = l.italic
      ..fam = RegExp(r'courier|mono|consol', caseSensitive: false).hasMatch(l.font)
          ? 'mono'
          : (RegExp(r'times|roman|serif|georgia|garamond|cambria|minion|book|palatino', caseSensitive: false).hasMatch(l.font) &&
                  !RegExp(r'sans', caseSensitive: false).hasMatch(l.font))
              ? 'serif'
              : 'sans';
    a.a = a.a + Offset(0, (oldSize - a.size) * .6);
    if (df != null) {
      a
        ..font = 'doc'
        ..docFont = '${p.src}|${_fontKey(p.src, df)}'
        ..fallback = false;
    } else {
      a.font = a.fam;
    }
    s.touch();
  }

  String _fontKey(int src, DocFont f) {
    final fonts = s.docFonts[src] ?? const {};
    for (final e in fonts.entries) {
      if (identical(e.value, f)) return e.key;
    }
    return normFontName(f.name);
  }

  // ---------- OCR ----------
  Future<void> _aiDialog() async {
    final ai = s.ai;
    final c = {
      'gk': TextEditingController(text: ai.geminiKey),
      'gm': TextEditingController(text: ai.geminiModel),
      'ok': TextEditingController(text: ai.openaiKey),
      'om': TextEditingController(text: ai.openaiModel),
      'ak': TextEditingController(text: ai.anthropicKey),
      'am': TextEditingController(text: ai.anthropicModel),
    };
    Widget prov(String title, String k, String m, String link, String note) => Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(border: Border.all(color: Colors.black12), borderRadius: BorderRadius.circular(10)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(note, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            TextField(controller: c[k], obscureText: true, decoration: const InputDecoration(labelText: 'API key', isDense: true, border: OutlineInputBorder())),
            const SizedBox(height: 8),
            TextField(controller: c[m], decoration: const InputDecoration(labelText: 'Model', isDense: true, border: OutlineInputBorder())),
            const SizedBox(height: 6),
            SelectableText(link, style: const TextStyle(fontSize: 12, color: accent)),
          ]),
        );
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('AI accounts for OCR'),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Use an AI engine for handwriting, tables and poor scans. Keys are stored only on this device and sent only to the service they belong to.',
                        style: TextStyle(fontSize: 13)),
                    const SizedBox(height: 12),
                    prov('Gemini', 'gk', 'gm', 'https://aistudio.google.com/apikey', 'Get a key in Google AI Studio (free tier available). A Gemini app subscription doesn’t include API access.'),
                    prov('ChatGPT / OpenAI', 'ok', 'om', 'https://platform.openai.com/api-keys', 'API usage is billed separately from a ChatGPT subscription.'),
                    prov('Claude API', 'ak', 'am', 'https://console.anthropic.com/settings/keys', 'Billed per use, separately from a Claude plan.'),
                  ]),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () {
                      for (final k in ['gk', 'ok', 'ak']) {
                        c[k]!.clear();
                      }
                    },
                    child: const Text('Forget all keys')),
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
              ],
            ));
    if (ok != true) return;
    ai
      ..geminiKey = c['gk']!.text.trim()
      ..geminiModel = c['gm']!.text.trim().isEmpty ? ai.geminiModel : c['gm']!.text.trim()
      ..openaiKey = c['ok']!.text.trim()
      ..openaiModel = c['om']!.text.trim().isEmpty ? ai.openaiModel : c['om']!.text.trim()
      ..anthropicKey = c['ak']!.text.trim()
      ..anthropicModel = c['am']!.text.trim().isEmpty ? ai.anthropicModel : c['am']!.text.trim();
    if (!ai.available(ai.engine)) ai.engine = Engine.device;
    await ai.save();
    _toast('AI accounts saved');
  }

  Future<void> _ocrDialog() async {
    final ai = s.ai;
    var engine = ai.available(ai.engine) ? ai.engine : Engine.device;
    var scope = s.pageSel.isNotEmpty ? 'sel' : 'cur';
    var mode = ai.mode;
    var searchable = true;
    final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, set) => AlertDialog(
                  title: const Text('Recognise text (OCR)'),
                  content: SizedBox(
                    width: 460,
                    child: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        DropdownButtonFormField<String>(
                          initialValue: scope,
                          decoration: const InputDecoration(labelText: 'Pages'),
                          items: [
                            const DropdownMenuItem(value: 'cur', child: Text('Current page')),
                            if (s.pageSel.isNotEmpty) DropdownMenuItem(value: 'sel', child: Text('Selected pages (${s.pageSel.length})')),
                            DropdownMenuItem(value: 'all', child: Text('All pages (${s.pages.length})')),
                          ],
                          onChanged: (v) => set(() => scope = v ?? scope),
                        ),
                        const SizedBox(height: 14),
                        const Text('Engine', style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final e in Engine.values)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            enabled: ai.available(e),
                            leading: Icon(engine == e ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: ai.available(e) ? accent : null),
                            title: Text(AiSettings.label(e)),
                            subtitle: Text(e == Engine.device
                                ? (ai.available(e) ? 'Free, private, offline. Can make the PDF searchable.' : 'Not available on this platform')
                                : ai.available(e)
                                    ? 'Best for handwriting, tables and poor scans'
                                    : 'Add a key under AI accounts'),
                            onTap: ai.available(e) ? () => set(() => engine = e) : null,
                          ),
                        TextButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx, false);
                              _aiDialog();
                            },
                            icon: const Icon(Icons.key_outlined),
                            label: const Text('Set up AI accounts…')),
                        if (engine != Engine.device)
                          DropdownButtonFormField<String>(
                            initialValue: mode,
                            decoration: const InputDecoration(labelText: 'Output'),
                            items: const [
                              DropdownMenuItem(value: 'text', child: Text('Plain text')),
                              DropdownMenuItem(value: 'markdown', child: Text('Text with tables (Markdown)')),
                              DropdownMenuItem(value: 'csv', child: Text('Tables only (CSV)')),
                            ],
                            onChanged: (v) => set(() => mode = v ?? mode),
                          ),
                        if (engine == Engine.device)
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            value: searchable,
                            onChanged: (v) => set(() => searchable = v ?? true),
                            title: const Text('Make the saved PDF searchable'),
                            subtitle: const Text('Adds an invisible text layer and lets “Edit text” work on scanned pages'),
                          ),
                      ]),
                    ),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Recognise')),
                  ],
                )));
    if (go != true) return;
    ai
      ..engine = engine
      ..mode = mode;
    await ai.save();
    final targets = (scope == 'all'
            ? s.pages
            : scope == 'sel'
                ? s.pages.where((p) => s.pageSel.contains(p.id)).toList()
                : [s.pages[s.currentPage]])
        .where((p) => p.src >= 0)
        .toList();
    if (targets.isEmpty) return _toast('Nothing to read on blank pages');
    final out = <String>[];
    Object? err;
    var done = 0;
    await _run('Recognising text…', () async {
      for (final p in targets) {
        final n = s.pages.indexOf(p) + 1;
        setState(() => _busyText = 'Reading page $n (${done + 1} of ${targets.length})…');
        try {
          String text;
          if (engine == Engine.device) {
            final (png, k) = await renderPagePng(s, p, longSide: 2600);
            final lines = await deviceOcr(png);
            final page = OcrPage([for (final l in lines) l.scaled(1 / k)], searchable: searchable);
            s.ocr[EditorState.key(p)] = page;
            text = page.text;
          } else {
            final (png, _) = await renderPagePng(s, p, longSide: 2000);
            text = await aiOcr(ai, engine, png, prompts[mode]!);
          }
          out.add(targets.length > 1 ? '--- Page $n ---\n$text' : text);
          done++;
        } catch (e) {
          err = e;
          break;
        }
      }
    });
    s.touch();
    if (err != null && out.isEmpty) return _toast(err.toString().replaceFirst('Exception: ', ''));
    if (err != null) _toast('${err.toString().replaceFirst('Exception: ', '')} — showing what was read so far');
    final ext = engine != Engine.device && mode == 'csv' ? 'csv' : engine != Engine.device && mode == 'markdown' ? 'md' : 'txt';
    await _showText('Recognised text — $done page${done == 1 ? '' : 's'}', out.join('\n\n'), ext,
        note: engine == Engine.device && searchable ? 'A searchable text layer will be included when you save. “Edit text” now works on these pages.' : null);
  }

  /// Recognise the text in a dragged area and put it back on the page, where it
  /// was, as editable text (no pop-up). Real PDF text there is used as is;
  /// otherwise the area is read with OCR.
  Future<void> _ocrArea(PageItem p, Rect area) async {
    if (p.src < 0) return;
    if (s.totalRot(p) != 0) return _toast('Turn the page upright to recognise text in it');
    final ai = s.ai;
    final engine = ai.available(ai.engine) ? ai.engine : Engine.device;
    await s.ensureLines(p);
    final pdfLines = s.intrinsicRot(p) == 0
        ? s.linesOf(p).where((l) => !l.ocr && area.inflate(2).contains(l.bounds.center) && !s.coveredByWhiteout(p, l.bounds)).toList()
        : <TLine>[];
    var ocrLines = <OcrLine>[];
    String aiText = '';
    img.Image? page;
    double k = 1;
    await _run('Recognising text…', () async {
      final (png, kk) = await renderPagePng(s, p, longSide: 3000);
      k = kk;
      page = await compute(img.decodePng, png);
      if (pdfLines.isNotEmpty) return;
      final crop = await cropPng(png, Rect.fromLTRB(area.left * k, area.top * k, area.right * k, area.bottom * k));
      if (deviceOcrSupported) {
        try {
          ocrLines = [for (final l in await deviceOcr(crop)) if (l.text.trim().isNotEmpty) l.scaled(1 / k, area.topLeft)];
        } catch (_) {}
      }
      if (engine != Engine.device) aiText = (await aiOcr(ai, engine, crop, prompts['region']!)).trim();
    });
    if (!mounted) return;
    final created = <Annot>[];
    (Color, Color) colors(Rect r) => page == null ? (Colors.white, Colors.black) : colorsIn(page!, Rect.fromLTRB(r.left * k, r.top * k, r.right * k, r.bottom * k));
    if (pdfLines.isNotEmpty) {
      for (final l in pdfLines) {
        final (bg, fg) = colors(l.bounds.inflate(1));
        final t = await _editExisting(p, l, bg, fg, type: false);
        if (t != null) created.add(t);
      }
    } else {
      // an AI engine's wording, laid over the positions found on the device when they agree
      final aiRows = aiText.isEmpty ? <String>[] : aiText.split('\n').map((x) => x.trim()).where((x) => x.isNotEmpty).toList();
      if (aiRows.isNotEmpty && aiRows.length == ocrLines.length) {
        ocrLines = [for (var i = 0; i < ocrLines.length; i++) OcrLine(aiRows[i], ocrLines[i].box, ocrLines[i].words)];
      }
      if (ocrLines.isEmpty && aiRows.isNotEmpty) {
        final h = area.height / (aiRows.length * 1.25);
        ocrLines = [for (var i = 0; i < aiRows.length; i++) OcrLine(aiRows[i], Rect.fromLTWH(area.left + 1, area.top + i * h * 1.25, area.width - 2, h), const [])];
      }
      for (final l in ocrLines) {
        final box = l.box;
        final (bg, fg) = colors(box.inflate(1));
        final size = double.parse((box.height * .78).clamp(4.0, 200.0).toStringAsFixed(1));
        final t = Annot(id: s.nextId(), type: AType.text, a: Offset(box.left, box.top + (box.height - size * 1.2) / 2), text: l.text.trim(), size: size, color: fg, fam: 'sans', font: 'sans');
        try {
          final w = pdfFont(t).measureString(t.text).width, n = t.text.runes.length;
          if (w > 0 && n > 1) {
            final r = box.width / w;
            if (r < .8 || r > 1.25) {
              // only ever smaller than the size the recognised line suggests
              t.size = double.parse(math.min(size, (t.size * r).clamp(box.height * .5, box.height * 1.1)).toStringAsFixed(1));
            }
            final w2 = pdfFont(t).measureString(t.text).width;
            if ((box.width / w2 - 1).abs() > .02) t.lsStd = ((box.width - w2) / n).clamp(-t.size * .12, t.size * .5);
          }
        } catch (_) {}
        final wo = Annot(id: s.nextId(), type: AType.whiteout, a: box.topLeft - const Offset(1, 1), b: box.bottomRight + const Offset(1, 1), color: bg);
        t.link = wo.id;
        p.annots.addAll([wo, t]);
        created.add(t);
      }
    }
    if (created.isEmpty) return _toast('No text found in that area');
    s.multi
      ..clear()
      ..addAll(created.map((a) => a.id));
    s.sel = (page: p.id, annot: created.first.id);
    s.tool = Tool.select;
    if (!s.editorMode) s.setEditorMode(true);
    s.commit();
    final text = created.map((a) => a.text).join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    _toast('${created.length} line${created.length == 1 ? '' : 's'} recognised — now editable on the page (also copied)');
  }

  /// Export the document (with your edits) to Word, PowerPoint, Excel, text, HTML or images.
  Future<void> _export() async {
    await _endEdit();
    if (!s.hasDoc) return;
    var fmt = ExportFormat.word;
    var scope = 'all';
    final o = ExportOptions();
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
              builder: (ctx, set) => AlertDialog(
                icon: const Icon(Icons.ios_share),
                title: const Text('Export'),
                content: SizedBox(
                  width: 460,
                  child: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      for (final f in ExportFormat.values)
                        RadioListTile<ExportFormat>(
                          dense: true,
                          value: f,
                          groupValue: fmt,
                          onChanged: (v) => set(() => fmt = v!),
                          secondary: Icon(f.icon),
                          title: Text(f.label),
                          subtitle: Text('.${f.ext}'),
                        ),
                      const Divider(),
                      Row(children: [
                        const Text('Pages: '),
                        DropdownButton<String>(
                          value: scope,
                          items: [
                            DropdownMenuItem(value: 'all', child: Text('All ${s.pages.length}')),
                            DropdownMenuItem(value: 'current', child: Text('Current page (${s.currentPage + 1})')),
                          ],
                          onChanged: (v) => set(() => scope = v!),
                        ),
                      ]),
                      if (fmt == ExportFormat.powerpoint)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: o.slidesAsPictures,
                          onChanged: (v) => set(() => o.slidesAsPictures = v),
                          title: const Text('Each page as a picture'),
                          subtitle: const Text('Exact look, not editable. Off: editable text boxes and pictures.'),
                        ),
                      if (fmt != ExportFormat.png && fmt != ExportFormat.jpeg && !(fmt == ExportFormat.powerpoint && o.slidesAsPictures) && deviceOcrSupported)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: o.ocr,
                          onChanged: (v) => set(() => o.ocr = v ?? true),
                          title: const Text('Recognise text in scanned pages'),
                        ),
                      if (fmt == ExportFormat.png || fmt == ExportFormat.jpeg)
                        Row(children: [
                          const Text('Resolution: '),
                          DropdownButton<double>(
                            value: o.dpi,
                            items: const [
                              DropdownMenuItem(value: 96, child: Text('96 dpi (screen)')),
                              DropdownMenuItem(value: 150, child: Text('150 dpi')),
                              DropdownMenuItem(value: 300, child: Text('300 dpi (print)')),
                            ],
                            onChanged: (v) => set(() => o.dpi = v!),
                          ),
                        ]),
                    ]),
                  ),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Export…')),
                ],
              ),
            ));
    if (ok != true || !mounted) return;
    final list = scope == 'current' ? [s.pages[s.currentPage.clamp(0, s.pages.length - 1)]] : s.pages;
    final base = s.title.replaceAll(docEnding, '');
    Uint8List? out;
    var ext = fmt.ext;
    await _run('Exporting to ${fmt.label}…', () async {
      final pdf = await buildPdf(s, list, flatten: true);
      final (b, e) = await exportPdf(pdf, fmt, o, base);
      out = b;
      ext = e;
    });
    if (out == null || !mounted) return;
    final uri = await _saveAs(
        dialogTitle: 'Export ${fmt.label}', fileName: '$base.$ext', bytes: out!, mimeType: ext == 'zip' ? 'application/zip' : fmt.mime, dir: _startDir);
    if (uri == null) return;
    _toast('Exported ${list.length} page${list.length == 1 ? '' : 's'} to ${fmt.label}');
  }

  /// Shows recognised text with Copy / Save (and optionally Replace on page). Returns the text if Replace was chosen.
  Future<String?> _showText(String title, String text, String ext, {String? note, bool canReplace = false}) async {
    final c = TextEditingController(text: text.isEmpty ? '' : text);
    return showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: 560,
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (note != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(note, style: const TextStyle(fontSize: 13))),
                  if (text.isEmpty) const Text('No text was found.'),
                  TextField(
                      controller: c,
                      maxLines: 14,
                      minLines: 6,
                      style: const TextStyle(fontFamily: 'Consolas', fontFamilyFallback: ['Menlo', 'monospace'], fontSize: 13),
                      decoration: const InputDecoration(border: OutlineInputBorder())),
                ]),
              ),
              actions: [
                TextButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: c.text));
                      _toast('Copied');
                    },
                    child: const Text('Copy')),
                TextButton(
                    onPressed: () async {
                      final base = s.title.replaceAll(docEnding, '');
                      final bytes = Uint8List.fromList(utf8.encode(c.text));
                      final uri = await _saveAs(dialogTitle: 'Save text', fileName: '$base-ocr.$ext', bytes: bytes, mimeType: ext == 'csv' ? 'text/csv' : 'text/plain');
                      if (uri != null) _toast('Saved');
                    },
                    child: Text('Save as .$ext')),
                if (canReplace && text.isNotEmpty) TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Replace on page')),
                FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
              ],
            ));
  }

  // ---------- image editing ----------
  Future<String> _addImage(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final key = 'img${s.nextId()}';
    s.images[key] = ImgData(bytes, frame.image);
    return key;
  }

  Future<Annot?> _imageArea(PageItem p, Rect area) async {
    if (p.src < 0) return null;
    if (s.totalRot(p) != 0) {
      _toast('Rotate the page back to upright to edit its pictures');
      return null;
    }
    Annot? a;
    await _run('Capturing picture…', () async {
      final (png, k) = await renderPagePng(s, p, longSide: 3300);
      final crop = await cropPng(png, Rect.fromLTRB(area.left * k, area.top * k, area.right * k, area.bottom * k));
      final key = await _addImage(crop);
      final wo = Annot(id: s.nextId(), type: AType.whiteout, a: area.topLeft, b: area.bottomRight, color: Colors.white);
      final na = Annot(id: s.nextId(), type: AType.image, a: area.topLeft, w: area.width, h: area.height, imageKey: key, origKey: key, link: wo.id);
      p.annots.addAll([wo, na]);
      s.sel = (page: p.id, annot: na.id);
      s.tool = Tool.select;
      s.commit();
      a = na;
    });
    if (a != null) s.clearImageModes();
    return a;
  }

  Future<void> _replaceImage(Annot a) async {
    final f = await FilePicker.pickFile(type: FileType.image);
    if (f == null) return;
    var bytes = await f.readAsBytes();
    final isPng = bytes.length > 4 && bytes[0] == 0x89 && bytes[1] == 0x50, isJpg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8;
    if (!isPng && !isJpg) {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return _toast('Unsupported image');
      bytes = Uint8List.fromList(img.encodePng(decoded));
    }
    final key = await _addImage(bytes);
    final im = s.images[key]!.image;
    a
      ..imageKey = key
      ..origKey = key
      ..ip = null
      ..h = a.w * im.height / im.width;
    s.commit();
  }

  Future<void> _saveImage(Annot a) async {
    final im = s.images[a.imageKey];
    if (im == null) return;
    final jpg = im.bytes.length > 3 && im.bytes[0] == 0xFF && im.bytes[1] == 0xD8;
    final base = s.title.replaceAll(docEnding, '');
    final uri = await _saveAs(dialogTitle: 'Save image', fileName: '$base-image.${jpg ? 'jpg' : 'png'}', bytes: im.bytes, mimeType: jpg ? 'image/jpeg' : 'image/png');
    if (uri != null) _toast('Image saved');
  }

  // ---------- UI ----------
  static const _tools = [
    (Tool.select, Icons.near_me_outlined, 'Select, move & fill forms (V)'),
    (Tool.edittext, Icons.edit_note, 'Edit existing text (E)'),
    (Tool.text, Icons.title, 'Add text (T)'),
    (Tool.highlight, Icons.highlight, 'Highlight (H)'),
    (Tool.pen, Icons.gesture, 'Draw (D)'),
    (Tool.rect, Icons.crop_square, 'Rectangle (R)'),
    (Tool.line, Icons.horizontal_rule, 'Line (L)'),
    (Tool.whiteout, Icons.format_color_reset_outlined, 'Whiteout (W)'),
    (Tool.signature, Icons.draw_outlined, 'Signature (S)'),
    (Tool.image, Icons.image_outlined, 'Insert image (I)'),
    (Tool.imgarea, Icons.photo_size_select_large, 'Edit a picture in the PDF (P)'),
    (Tool.ocr, Icons.document_scanner_outlined, 'OCR an area (O)'),
  ];

  Widget _toolbar() {
    final has = s.hasDoc;
    return TextFieldTapRegion(child: Material(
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
            if (host != null) IconButton(tooltip: 'Open in a new tab (Ctrl+T)', onPressed: () => host!.openInNewTab(), icon: const Icon(Icons.tab_outlined)),
            if (has) IconButton(tooltip: 'Close document (Ctrl+W)', onPressed: _closeDoc, icon: const Icon(Icons.close_fullscreen)),
            const SizedBox(width: 4),
            FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: accent),
                onPressed: has ? () => _save() : null,
                icon: const Icon(Icons.save_outlined),
                label: const Text('Save')),
            IconButton(tooltip: 'Save as…', onPressed: has ? () => _save(saveAs: true) : null, icon: const Icon(Icons.save_as_outlined)),
            if (has) IconButton(tooltip: 'Export to Word, PowerPoint, Excel, text, HTML or images…', onPressed: _export, icon: const Icon(Icons.ios_share)),
            if (has) IconButton(tooltip: 'Sign digitally with a Digital ID…', onPressed: _signDigitally, icon: const Icon(Icons.verified_outlined)),
            if (has) IconButton(tooltip: 'Contents', onPressed: _contentsDialog, icon: const Icon(Icons.toc)),
            if (s.book != null && !const {BookKind.comic, BookKind.packedComic, BookKind.djvu}.contains(s.book!.book)) _bookSizeButton(),
            if (has) _protectionButton(),
            _cloudMenu(),
            const VerticalDivider(width: 18, indent: 12, endIndent: 12),
            Tooltip(
              message: 'Normal: read, select & copy text, annotate.\nEditor: also change the PDF’s own text and pictures. (Ctrl+M)',
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact, selectedBackgroundColor: accent.withValues(alpha: .14), selectedForegroundColor: accent),
                segments: const [
                  ButtonSegment(value: false, icon: Icon(Icons.chrome_reader_mode_outlined, size: 18), label: Text('Normal')),
                  ButtonSegment(value: true, icon: Icon(Icons.edit_document, size: 18), label: Text('Editor')),
                ],
                selected: {s.editorMode},
                onSelectionChanged: (v) => _setMode(v.first),
              ),
            ),
            const VerticalDivider(width: 18, indent: 12, endIndent: 12),
            for (final (t, icon, tip) in _tools)
              if (s.editorMode || (t != Tool.edittext && t != Tool.imgarea))
              IconButton(
                tooltip: tip,
                isSelected: s.tool == t,
                style: IconButton.styleFrom(backgroundColor: s.tool == t ? accent.withValues(alpha: .12) : null, foregroundColor: s.tool == t ? accent : null),
                onPressed: has ? () => _pickTool(t) : null,
                icon: Icon(icon),
              ),
            const VerticalDivider(width: 18, indent: 12, endIndent: 12),
            TextButton.icon(onPressed: has ? _ocrDialog : null, icon: const Icon(Icons.text_snippet_outlined), label: const Text('OCR')),
            IconButton(tooltip: 'AI accounts for OCR', onPressed: _aiDialog, icon: const Icon(Icons.key_outlined)),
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
    ));
  }

  Widget _propsBar() {
    final a = s.selected;
    final t = s.tool;
    final kind = a?.type;
    final children = <Widget>[];
    Widget btn(IconData i, String tip, VoidCallback? on, {bool active = false}) => IconButton(
        tooltip: tip,
        isSelected: active,
        style: IconButton.styleFrom(backgroundColor: active ? accent.withValues(alpha: .14) : null, foregroundColor: active ? accent : null),
        onPressed: on,
        icon: Icon(i, size: 21));

    if (kind == AType.image) {
      // ---- in-place image tools ----
      final mode = s.imgMode;
      if (mode == 'crop') {
        children.addAll([
          const Text('Drag the corners to crop'),
          gapW(12),
          FilledButton.icon(style: FilledButton.styleFrom(backgroundColor: accent), onPressed: () => _applyCrop(a!), icon: const Icon(Icons.check), label: const Text('Apply crop')),
          gapW(6),
          TextButton(onPressed: () => setState(() => s.clearImageModes()), child: const Text('Cancel')),
        ]);
      } else {
        children.addAll([
          btn(Icons.crop, 'Crop', () => setState(() {
                s.clearImageModes();
                s.imgMode = 'crop';
              })),
          btn(Icons.rotate_left, 'Rotate left 90°', () => _imgOp(a!, 'rot90', {'turns': 3})),
          btn(Icons.rotate_right, 'Rotate right 90°', () => _imgOp(a!, 'rot90', {'turns': 1})),
          btn(Icons.flip, 'Flip horizontal', () => _imgOp(a!, 'flipH')),
          btn(Icons.flip, 'Flip vertical', () => _imgOp(a!, 'flipV')),
          const VerticalDivider(width: 14, indent: 10, endIndent: 10),
          btn(Icons.tune, 'Adjust colours', () => setState(() => _openPanel('adjust')), active: s.panel == 'adjust'),
          btn(Icons.auto_awesome, 'Effects, background & frame', () => setState(() => _openPanel('effects')), active: s.panel == 'effects'),
          btn(Icons.brush, 'Paint on the image', () => setState(() => s.imgMode = mode == 'paint' ? '' : 'paint'), active: mode == 'paint'),
          btn(Icons.auto_fix_normal, 'Eraser (makes pixels transparent)', () => setState(() => s.imgMode = mode == 'erase' ? '' : 'erase'), active: mode == 'erase'),
        ]);
        if (mode == 'paint' || mode == 'erase') {
          if (mode == 'paint') children.addAll(_swatches(s.brushColor, (c) => setState(() => s.brushColor = c)).expand((w) => [w, const SizedBox(width: 5)]));
          children.addAll([
            const Text('  Size'),
            SizedBox(width: 120, child: Slider(value: s.brushSize.clamp(1, 60), min: 1, max: 60, activeColor: accent, onChanged: (v) => setState(() => s.brushSize = v))),
          ]);
        }
        children.addAll([
          const VerticalDivider(width: 14, indent: 10, endIndent: 10),
          const Text('Opacity'),
          SizedBox(
              width: 110,
              child: Slider(
                  value: a!.opacity.clamp(.05, 1),
                  min: .05,
                  max: 1,
                  activeColor: accent,
                  onChanged: (v) {
                    a.opacity = v;
                    s.touch();
                  },
                  onChangeEnd: (_) => s.commit())),
          btn(Icons.swap_horiz, 'Replace image', () => _replaceImage(a)),
          btn(Icons.download_outlined, 'Save image as file', () => _saveImage(a)),
          btn(Icons.settings_backup_restore, 'Revert to original', a.origKey != null && a.origKey != a.imageKey ? () => _revertImage(a) : null),
          btn(Icons.delete_outline, 'Delete', _deleteSel),
          btn(Icons.verified_outlined, 'Sign digitally with this as the visible signature…', _signDigitally),
          gapW(10),
          Text('Drag to move · corners resize · top dot rotates', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]);
      }
    } else if (kind == AType.text || t == Tool.text) {
      // ---- text style, applied live (also while typing) ----
      final docF = s.docFontByKey(a?.docFont);
      var font = a?.font ?? s.font;
      if (font == 'doc' && docF == null) font = a?.fam ?? 'sans';
      void setT(void Function(Annot x) f, void Function() def) {
        if (a != null) {
          f(a);
          _styleChanged.add(a.id);
          if (s.editingText == a.id) {
            s.touch();
          } else {
            s.commit();
          }
        } else {
          def();
          s.touch();
        }
      }

      children.addAll([
        Tooltip(
          message: 'Fonts used in this document come first',
          child: DropdownButton<String>(
            value: font == 'doc' && a?.docFont != null ? 'doc|${a!.docFont}' : font,
            underline: const SizedBox(),
            items: [
              for (final (key, f) in _documentFonts(a))
                DropdownMenuItem(value: 'doc|$key', child: Text('${f.name}  ·  document', overflow: TextOverflow.ellipsis)),
              const DropdownMenuItem(value: 'sans', child: Text('Helvetica')),
              const DropdownMenuItem(value: 'serif', child: Text('Times')),
              const DropdownMenuItem(value: 'mono', child: Text('Courier')),
            ],
            onChanged: (v) => setT((x) {
              if (v == null) return;
              if (v.startsWith('doc|')) {
                final key = v.substring(4);
                if (x.docFont != key) {
                  x.lsDoc = 0;
                  x.wsDoc = 0;
                }
                x
                  ..font = 'doc'
                  ..docFont = key
                  ..fallback = false;
              } else {
                if (x.font != v) x.lsStd = 0;
                x.font = v;
              }
            }, () => s.font = v == null || v.startsWith('doc|') ? s.font : v),
          ),
        ),
        gapW(8),
        SizedBox(
          width: 64,
          child: TextField(
            key: ValueKey('size${a?.id}'),
            controller: TextEditingController(text: (a?.size ?? s.fontSize).toStringAsFixed((a?.size ?? s.fontSize) % 1 == 0 ? 0 : 1)),
            decoration: const InputDecoration(isDense: true, labelText: 'Size', border: OutlineInputBorder()),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onSubmitted: (v) {
              final n = double.tryParse(v);
              if (n == null || n < 4 || n > 300) return;
              setT((x) => x.size = n, () => s.fontSize = n);
            },
          ),
        ),
        gapW(8),
        btn(Icons.format_bold, 'Bold', a != null && a.font == 'doc' && !a.fallback ? null : () => setT((x) => x.bold = !x.bold, () => s.bold = !s.bold),
            active: a?.bold ?? s.bold),
        btn(Icons.format_italic, 'Italic', a != null && a.font == 'doc' && !a.fallback ? null : () => setT((x) => x.italic = !x.italic, () => s.italic = !s.italic),
            active: a?.italic ?? s.italic),
        gapW(8),
        ..._swatches(a?.color ?? s.color, (c) => setT((x) => x.color = c, () => s.color = c)).expand((w) => [w, const SizedBox(width: 5)]),
        gapW(4),
        _textBgMenu(a == null ? s.textBg : a.bg, a, (c) => setT((x) => x.bg = c, () => s.textBg = c)),
        if (a != null) ...[gapW(8), btn(Icons.delete_outline, 'Delete', _deleteSel)],
        gapW(12),
        if (a != null && a.font == 'doc' && docF != null)
          Text('Document font: ${docF.name}', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
        else if (a == null && t == Tool.text)
          FilterChip(
            label: const Text('Match document font'),
            tooltip: 'New text takes the font, size and style of the nearest text in the document',
            selected: s.matchFont,
            onSelected: (v) => setState(() => s.matchFont = v),
          )
        else
          Text(s.editingText != null ? 'Typing on the page · click elsewhere or press Esc to finish' : 'Click on the page to type · double-click text to edit it',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]);
    } else {
      // ---- shapes / other tools ----
      final showColor = kind != null ? true : const [Tool.highlight, Tool.pen, Tool.rect, Tool.line].contains(t);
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

      if (s.hasDoc && showColor) {
        children.addAll(_swatches(cur, setColor, colors: isHl ? const [Color(0xFFFFD400), Color(0xFF7EE07E), Color(0xFF7CC8FF), Color(0xFFFF9ECF)] : null)
            .expand((w) => [w, const SizedBox(width: 6)]));
      }
      if (s.hasDoc && showWidth) {
        children.addAll([
          gapW(8),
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
        ]);
      }
      if (a != null) children.add(TextButton.icon(onPressed: _deleteSel, icon: const Icon(Icons.delete_outline), label: const Text('Delete')));
      if (t == Tool.signature) {
        children.addAll([
          TextButton.icon(onPressed: () => _signature(kind: 'sig'), icon: const Icon(Icons.draw_outlined, size: 18), label: const Text('Signature')),
          TextButton.icon(onPressed: () => _signature(kind: 'init'), icon: const Icon(Icons.short_text, size: 18), label: const Text('Initials')),
          TextButton.icon(onPressed: () => _signature(importImage: true), icon: const Icon(Icons.image_outlined, size: 18), label: const Text('Import image…')),
          TextButton.icon(onPressed: () => _signature(choose: true), icon: const Icon(Icons.collections_bookmark_outlined, size: 18), label: const Text('My signatures…')),
          TextButton.icon(onPressed: _signDigitally, icon: const Icon(Icons.verified_outlined, size: 18), label: const Text('Sign digitally…')),
        ]);
      }
      if (t == Tool.image) children.add(TextButton(onPressed: _pickImage, child: const Text('Choose another image')));
      final hint = a != null
          ? 'Drag to move'
          : const {
              Tool.select: 'Click an item to select it · click a picture to edit it in place · type into form fields',
              Tool.edittext: 'Click any line of text in the PDF and type',
              Tool.highlight: 'Drag over the area to highlight',
              Tool.pen: 'Draw freely on the page',
              Tool.rect: 'Drag to draw a box',
              Tool.line: 'Drag to draw a line',
              Tool.whiteout: 'Drag to cover content with white',
              Tool.signature: 'Click the page to place your signature',
              Tool.image: 'Click the page to place the image',
              Tool.ocr: 'Drag around the text you want to recognise',
              Tool.imgarea: 'Drag around a picture in the PDF to edit, replace or save it',
            }[t];
      if (s.hasDoc && hint != null) {
        children.add(gapW(16));
        children.add(Text(hint, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)));
      }
    }
    // ---- selected PDF text (Normal mode) ----
    final selText = _selectedText();
    if (selText != null && a == null) {
      children
        ..clear()
        ..addAll([
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text('${selText.length} characters selected', style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton.icon(onPressed: _copySelectedText, icon: const Icon(Icons.copy, size: 18), label: const Text('Copy')),
          TextButton.icon(onPressed: _deleteSelectedText, icon: const Icon(Icons.delete_outline, size: 18), label: const Text('Delete')),
          TextButton.icon(onPressed: () => _markSelectedText('highlight'), icon: const Icon(Icons.highlight, size: 18), label: const Text('Highlight')),
          TextButton.icon(onPressed: () => _markSelectedText('underline'), icon: const Icon(Icons.format_underline, size: 18), label: const Text('Underline')),
          TextButton.icon(onPressed: () => _markSelectedText('strike'), icon: const Icon(Icons.format_strikethrough, size: 18), label: const Text('Strike out')),
          TextButton(onPressed: () => setState(() => s.textSel = null), child: const Text('Clear')),
        ]);
    }
    // ---- multiple selection and alignment ----
    if (s.hasDoc && (t == Tool.select || a != null) && s.editingText == null) {
      final n = s.selIds.length;
      children.insertAll(0, [
        btn(Icons.library_add_check_outlined, 'Select several (or hold Shift/Ctrl while clicking)', () => setState(() => s.multiMode = !s.multiMode), active: s.multiMode),
        if (a != null)
          PopupMenuButton<String>(
            tooltip: n > 1 ? 'Align the $n selected items' : 'Align to the page',
            icon: const Icon(Icons.align_horizontal_left, size: 21),
            onSelected: _align,
            itemBuilder: (_) => [
              PopupMenuItem(enabled: false, height: 28, child: Text(n > 1 ? 'Align $n items' : 'Align to page', style: const TextStyle(fontSize: 12))),
              const PopupMenuItem(value: 'left', child: ListTile(dense: true, leading: Icon(Icons.align_horizontal_left), title: Text('Left'))),
              const PopupMenuItem(value: 'hcenter', child: ListTile(dense: true, leading: Icon(Icons.align_horizontal_center), title: Text('Centre'))),
              const PopupMenuItem(value: 'right', child: ListTile(dense: true, leading: Icon(Icons.align_horizontal_right), title: Text('Right'))),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'top', child: ListTile(dense: true, leading: Icon(Icons.align_vertical_top), title: Text('Top'))),
              const PopupMenuItem(value: 'vcenter', child: ListTile(dense: true, leading: Icon(Icons.align_vertical_center), title: Text('Middle'))),
              const PopupMenuItem(value: 'bottom', child: ListTile(dense: true, leading: Icon(Icons.align_vertical_bottom), title: Text('Bottom'))),
              if (n > 2) ...[
                const PopupMenuDivider(),
                const PopupMenuItem(value: 'distH', child: ListTile(dense: true, leading: Icon(Icons.horizontal_distribute), title: Text('Space evenly across'))),
                const PopupMenuItem(value: 'distV', child: ListTile(dense: true, leading: Icon(Icons.vertical_distribute), title: Text('Space evenly down'))),
              ],
            ],
          ),
        if (n > 1) Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('$n selected', style: const TextStyle(fontWeight: FontWeight.w600))),
        const VerticalDivider(width: 16, indent: 12, endIndent: 12),
      ]);
    }
    return TextFieldTapRegion(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: SizedBox(
          height: 52,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: children),
          ),
        ),
      ),
    );
  }

  Widget gapW(double w) => SizedBox(width: w);

  /// True while the keyboard focus is in a text field (inline text, form field, dialog).
  bool _typingInField() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  Future<void> _setMode(bool editor) async {
    await _endEdit();
    s.setEditorMode(editor);
    _toast(editor ? 'Editor mode: click the PDF’s text or pictures to move or change them' : 'Normal mode: drag across text to select and copy it');
  }

  String? _selectedText() {
    final ts = s.textSel;
    if (ts == null || ts.isEmpty) return null;
    final p = s.pageById(ts.page);
    if (p == null) return null;
    final t = ts.text(s.linesOf(p));
    return t.isEmpty ? null : t;
  }

  Future<void> _copySelectedText() async {
    final t = _selectedText();
    if (t == null) return;
    await Clipboard.setData(ClipboardData(text: t));
    _toast('Copied ${t.length} characters');
  }

  /// Delete the selected PDF text: it is taken out of the file when saved
  /// (and covered with the page's own background meanwhile).
  Future<void> _deleteSelectedText() async {
    final ts = s.textSel;
    final p = ts == null ? null : s.pageById(ts.page);
    if (ts == null || p == null || p.src < 0) return;
    final rects = ts.rects(s.linesOf(p));
    if (rects.isEmpty) return;
    img.Image? page;
    double k = 1;
    try {
      final (png, kk) = await renderPagePng(s, p, longSide: 2400);
      k = kk;
      page = await compute(img.decodePng, png);
    } catch (_) {}
    for (final r in rects) {
      final rr = r.inflate(.5);
      final pxr = Rect.fromLTRB(rr.left * k, rr.top * k, rr.right * k, rr.bottom * k);
      final (bg, _) = page == null ? (Colors.white, Colors.black) : colorsIn(page, pxr);
      final wo = Annot(id: s.nextId(), type: AType.whiteout, a: rr.topLeft, b: rr.bottomRight, color: bg);
      final patch = page == null ? null : backgroundPatch(page, pxr, bg);
      if (patch != null) {
        try {
          final fr = await (await ui.instantiateImageCodec(patch)).getNextFrame();
          s.images['bg${wo.id}'] = ImgData(patch, fr.image);
          wo.imageKey = 'bg${wo.id}';
        } catch (_) {}
      }
      p.annots.add(wo);
    }
    s.textSel = null;
    s.commit();
    _toast('Deleted — it is removed from the file when you save');
  }

  /// Turn the selected text into highlights (or underline / strike-through marks).
  void _markSelectedText(String how) {
    final ts = s.textSel;
    final p = ts == null ? null : s.pageById(ts.page);
    if (ts == null || p == null) return;
    for (final r in ts.rects(s.linesOf(p))) {
      if (how == 'highlight') {
        p.annots.add(Annot(id: s.nextId(), type: AType.highlight, a: r.topLeft, b: r.bottomRight, color: s.hlColor));
      } else {
        final y = how == 'underline' ? r.bottom - r.height * .06 : r.center.dy + r.height * .08;
        p.annots.add(Annot(id: s.nextId(), type: AType.line, a: Offset(r.left, y), b: Offset(r.right, y), color: s.color, width: math.max(.8, r.height * .07)));
      }
    }
    s.textSel = null;
    s.commit();
  }

  /// Line up the selected items with each other (or one item with the page).
  void _align(String how) {
    final p = _selPage;
    final items = s.selectedAll;
    if (p == null || items.isEmpty) return;
    final rs = {for (final a in items) a.id: annotBounds(s, p, a)};
    final ref = items.length == 1 ? Offset.zero & s.baseSize(p) : rs.values.reduce((x, y) => x.expandToInclude(y));
    if (how == 'distH' || how == 'distV') {
      if (items.length < 3) return;
      final h = how == 'distH';
      final sorted = [...items]..sort((x, y) => h ? rs[x.id]!.left.compareTo(rs[y.id]!.left) : rs[x.id]!.top.compareTo(rs[y.id]!.top));
      final total = sorted.fold<double>(0, (v, a) => v + (h ? rs[a.id]!.width : rs[a.id]!.height));
      final gap = ((h ? ref.width : ref.height) - total) / (sorted.length - 1);
      var at = h ? ref.left : ref.top;
      for (final a in sorted) {
        final r = rs[a.id]!;
        a.shift(h ? Offset(at - r.left, 0) : Offset(0, at - r.top));
        at += (h ? r.width : r.height) + gap;
      }
    } else {
      for (final a in items) {
        final r = rs[a.id]!;
        a.shift(switch (how) {
          'left' => Offset(ref.left - r.left, 0),
          'hcenter' => Offset(ref.center.dx - r.center.dx, 0),
          'right' => Offset(ref.right - r.right, 0),
          'top' => Offset(0, ref.top - r.top),
          'vcenter' => Offset(0, ref.center.dy - r.center.dy),
          _ => Offset(0, ref.bottom - r.bottom),
        });
      }
    }
    s.commit();
  }

  void _deleteSel() {
    if (s.sel == null && (s.textSel?.isEmpty == false)) {
      _deleteSelectedText();
      return;
    }
    final a = s.selected;
    if (a != null) _editOrig.remove(a.id);
    s.editingText = null;
    s.clearImageModes();
    s.deleteSelected();
  }

  // ---------- in-place image editing ----------
  PageItem? get _selPage => s.sel == null ? null : s.pageById(s.sel!.page);

  Offset _uToPage(Offset v, int turns) {
    final t = -turns * math.pi / 2;
    return Offset(v.dx * math.cos(t) - v.dy * math.sin(t), v.dx * math.sin(t) + v.dy * math.cos(t));
  }

  /// Keep the picture's centre where it is while its size changes.
  void _resizeAroundCentre(Annot a, double nw, double nh) {
    final turns = s.totalRot(_selPage!);
    final c = a.a + _uToPage(Offset(a.w / 2, a.h / 2), turns);
    a
      ..w = nw
      ..h = nh
      ..a = c - _uToPage(Offset(nw / 2, nh / 2), turns);
  }

  Future<void> _setImage(Annot a, Uint8List bytes, {bool keepWidth = true}) async {
    final key = await _addImage(bytes);
    final im = s.images[key]!.image;
    a.origKey ??= a.imageKey;
    a.imageKey = key;
    final nh = a.w * im.height / im.width;
    _resizeAroundCentre(a, a.w, nh);
  }

  Future<void> _imgOp(Annot a, String op, [Map<String, dynamic> extra = const {}]) async {
    final im = s.images[a.imageKey];
    if (im == null) return;
    await _run('Working…', () async {
      final bytes = await runOp(im.bytes, op, extra);
      if (op == 'rot90') {
        final key = await _addImage(bytes);
        a.origKey ??= a.imageKey;
        a.imageKey = key;
        _resizeAroundCentre(a, a.h, a.w);
      } else if (op == 'border') {
        final key = await _addImage(bytes);
        final n = s.images[key]!.image;
        a.origKey ??= a.imageKey;
        a.imageKey = key;
        final k = a.w / im.image.width;
        _resizeAroundCentre(a, n.width * k, n.height * k);
      } else {
        await _setImage(a, bytes);
      }
      s.preview = null;
      s.previewFor = null;
      s.commit();
    });
  }

  Future<void> _applyCrop(Annot a) async {
    final c = s.crop, im = s.images[a.imageKey];
    if (im == null) return;
    await _run('Cropping…', () async {
      final bytes = await runOp(im.bytes, 'crop', {'l': c.left, 't': c.top, 'r': c.right, 'b': c.bottom});
      final key = await _addImage(bytes);
      final turns = s.totalRot(_selPage!);
      final nw = (c.right - c.left) * a.w, nh = (c.bottom - c.top) * a.h;
      final off = Offset(((c.left + c.right) / 2 - .5) * a.w, ((c.top + c.bottom) / 2 - .5) * a.h);
      final ca = math.cos(a.angle), sa = math.sin(a.angle);
      final centreU = Offset(a.w / 2, a.h / 2) + Offset(off.dx * ca - off.dy * sa, off.dx * sa + off.dy * ca);
      a
        ..origKey ??= a.imageKey
        ..imageKey = key
        ..a = a.a + _uToPage(centreU - Offset(nw / 2, nh / 2), turns)
        ..w = nw
        ..h = nh;
      s.clearImageModes();
      s.commit();
    });
  }

  Future<void> _bakeStroke(Annot a, Stroke st) async {
    final im = s.images[a.imageKey];
    if (im == null) return;
    final bytes = await bakeStrokes(im.image, [st]);
    final key = await _addImage(bytes);
    a.origKey ??= a.imageKey;
    a.imageKey = key;
    s.commit();
  }

  Future<void> _revertImage(Annot a) async {
    final o = s.images[a.origKey];
    if (o == null) return;
    a
      ..imageKey = a.origKey
      ..angle = 0;
    _resizeAroundCentre(a, a.w, a.w * o.image.height / o.image.width);
    s.clearImageModes();
    s.commit();
  }

  void _openPanel(String p) {
    if (s.panel == p) {
      s.clearImageModes();
      return;
    }
    s.clearImageModes();
    s.panel = p;
  }

  Timer? _previewTimer;
  Uint8List? _previewSrc;
  String? _previewSrcKey;

  void _schedulePreview(Annot a) {
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 220), () async {
      final im = s.images[a.imageKey], fx = s.effect;
      if (im == null || fx == null) return;
      if (_previewSrcKey != a.imageKey) {
        _previewSrc = await previewBytes(im.image);
        _previewSrcKey = a.imageKey;
      }
      try {
        final out = await runOp(_previewSrc!, 'effect', {'name': fx, 'amount': s.effectAmount});
        final codec = await ui.instantiateImageCodec(out);
        final frame = await codec.getNextFrame();
        if (s.effect != fx) return;
        s.preview = frame.image;
        s.previewFor = a.id;
        s.touch();
      } catch (e) {
        _toast('Effect failed: $e');
      }
    });
  }

  Widget _imagePanel() {
    final a = s.selected!;
    final scheme = Theme.of(context).colorScheme;
    Widget slider(String label, double v, double min, double max, void Function(double) on, {String Function(double)? fmt}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            SizedBox(width: 82, child: Text(label, style: const TextStyle(fontSize: 13))),
            Expanded(child: Slider(value: v.clamp(min, max), min: min, max: max, activeColor: accent, onChanged: (x) => setState(() => on(x)))),
            SizedBox(width: 40, child: Text(fmt?.call(v) ?? '${(v * 100).round()}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12))),
          ]),
        );
    final List<Widget> body;
    if (s.panel == 'adjust') {
      final ad = s.adjust;
      void upd(void Function() f) {
        f();
        s.touch();
      }

      body = [
        slider('Brightness', ad.brightness, -.5, .5, (v) => upd(() => ad.brightness = v)),
        slider('Contrast', ad.contrast, -.6, 1, (v) => upd(() => ad.contrast = v)),
        slider('Exposure', ad.exposure, -1, 1, (v) => upd(() => ad.exposure = v)),
        slider('Saturation', ad.saturation, -1, 1, (v) => upd(() => ad.saturation = v)),
        slider('Hue', ad.hue, -180, 180, (v) => upd(() => ad.hue = v), fmt: (v) => '${v.round()}°'),
        slider('Warmth', ad.warmth, -1, 1, (v) => upd(() => ad.warmth = v)),
        slider('Tint', ad.tint, -1, 1, (v) => upd(() => ad.tint = v)),
        const SizedBox(height: 8),
        Row(children: [
          TextButton(onPressed: () => upd(ad.reset), child: const Text('Reset')),
          const Spacer(),
          TextButton(onPressed: () => setState(s.clearImageModes), child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: accent),
              onPressed: ad.neutral
                  ? null
                  : () async {
                      final m = ad.matrix();
                      s.clearImageModes();
                      await _imgOp(a, 'matrix', {'m': m});
                    },
              child: const Text('Apply')),
        ]),
      ];
    } else {
      final fx = s.effect;
      final hasAmount = effects.any((e) => e.$1 == fx && e.$3);
      body = [
        const Text('Effects', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (id, label, _) in effects)
            ChoiceChip(
                label: Text(label),
                selected: fx == id,
                onSelected: (_) {
                  setState(() => s.effect = id);
                  _schedulePreview(a);
                }),
        ]),
        if (hasAmount) slider('Strength', s.effectAmount, .05, 1, (v) {
          s.effectAmount = v;
          _schedulePreview(a);
        }),
        Row(children: [
          const Spacer(),
          TextButton(
              onPressed: () => setState(() {
                    s.effect = null;
                    s.preview = null;
                  }),
              child: const Text('Clear')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: accent),
              onPressed: fx == null ? null : () => _imgOp(a, 'effect', {'name': fx, 'amount': s.effectAmount}).then((_) => setState(() => s.effect = null)),
              child: const Text('Apply effect')),
        ]),
        const Divider(height: 24),
        const Text('Background & frame', style: TextStyle(fontWeight: FontWeight.w600)),
        slider('Tolerance', _bgTol, 5, 120, (v) => _bgTol = v, fmt: (v) => '${v.round()}'),
        Align(alignment: Alignment.centerRight, child: OutlinedButton.icon(onPressed: () => _imgOp(a, 'bgremove', {'tolerance': _bgTol}), icon: const Icon(Icons.layers_clear), label: const Text('Remove background'))),
        slider('Corners', _corner, .02, 1, (v) => _corner = v),
        Align(alignment: Alignment.centerRight, child: OutlinedButton.icon(onPressed: () => _imgOp(a, 'corners', {'amount': _corner}), icon: const Icon(Icons.rounded_corner), label: const Text('Round corners'))),
        slider('Border', _borderW, 1, 60, (v) => _borderW = v, fmt: (v) => '${v.round()} px'),
        Row(children: [
          ..._swatches(_borderC, (c) => setState(() => _borderC = c)).map((w) => Padding(padding: const EdgeInsets.only(right: 4), child: w)),
          const Spacer(),
          OutlinedButton(onPressed: () => _imgOp(a, 'border', {'width': _borderW.round(), 'color': _borderC.toARGB32()}), child: const Text('Add border')),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          const Text('Scale pixels'),
          const Spacer(),
          TextButton(onPressed: () => _imgOp(a, 'resize', {'scale': .5}), child: const Text('50%')),
          TextButton(onPressed: () => _imgOp(a, 'resize', {'scale': 2.0}), child: const Text('200%')),
        ]),
      ];
    }
    return Container(
      color: scheme.surface,
      child: Column(children: [
        ListTile(
          dense: true,
          title: Text(s.panel == 'adjust' ? 'Adjust colours' : 'Effects', style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(s.panel == 'adjust' ? 'Live preview on the page' : 'Pick an effect to preview it on the page'),
          trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(s.clearImageModes)),
        ),
        const Divider(height: 1),
        Expanded(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body))),
      ]),
    );
  }

  double _bgTol = 40, _corner = .15, _borderW = 8;
  Color _borderC = Colors.white;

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
    if (!s.hasDoc && host != null) {
      return StartPage(
        recents: host!.recents,
        accent: accent,
        onPick: () => _pickOpen(),
        onOpen: _openRecent,
        onOpenNewTab: (r) async {
          await _run('Opening…', () async {
            final (bytes, uri) = await _readRecent(r);
            await host!.openInNewTab(bytes: bytes, name: r.name, path: r.path, uri: uri);
          });
        },
        onOpenFrom: _openFromCloud,
        onOpenAccount: _openFromAccount,
        onConnect: _connect,
      );
    }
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
    return LayoutBuilder(builder: (context, box) {
      _viewport = Size(box.maxWidth, box.maxHeight);
      return Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent && (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed)) {
          GestureBinding.instance.pointerSignalResolver.register(e, (ev) {
            _zoomAt(s.zoom * ((ev as PointerScrollEvent).scrollDelta.dy < 0 ? 1.1 : 1 / 1.1), ev.localPosition);
          });
        } else if (e is PointerScaleEvent) {
          _zoomAt(s.zoom * e.scale, e.localPosition);
        }
      },
      onPointerPanZoomStart: (e) => _panZoom = s.zoom,
      onPointerPanZoomUpdate: (e) {
        if ((e.scale - 1).abs() > .01) _zoomAt(_panZoom * e.scale, e.localPosition);
      },
      onPointerDown: _pinchDown,
      onPointerMove: _pinchMove,
      onPointerUp: (e) => _pinchUp(e.pointer),
      onPointerCancel: (e) => _pinchUp(e.pointer),
      child: Scrollbar(
        controller: _scroll,
        child: ClipRect(
          child: ValueListenableBuilder(
          valueListenable: _live,
          builder: (_, t, child) => Transform(
            transform: Matrix4.identity()
              ..setEntry(0, 0, t.k)
              ..setEntry(1, 1, t.k)
              ..setEntry(0, 3, t.d.dx)
              ..setEntry(1, 3, t.d.dy),
            child: child,
          ),
          child: RepaintBoundary(
        child: SingleChildScrollView(
          controller: _hscroll,
          scrollDirection: Axis.horizontal,
          physics: s.scrollLocked ? const NeverScrollableScrollPhysics() : null,
          child: SizedBox(
            width: math.max(maxW + 40, box.maxWidth),
            child: ListView.builder(
              controller: _scroll,
              physics: s.scrollLocked ? const NeverScrollableScrollPhysics() : null,
              padding: const EdgeInsets.only(top: _gap, bottom: _endGap),
              itemCount: s.pages.length,
              // heights are known: jumping far into a long document doesn't build the pages between
              itemExtentBuilder: (i, _) => i < s.pages.length ? s.viewSize(s.pages[i]).height * s.zoom + _gap : null,
              itemBuilder: (c, i) => Padding(
                padding: const EdgeInsets.only(bottom: _gap),
                child: Center(
                  child: PageWidget(
                    key: ValueKey(s.pages[i].id),
                    s: s,
                    page: s.pages[i],
                    onEndEdit: _endEdit,
                    onBakeStroke: _bakeStroke,
                    onImagePlaced: (a) => s.clearImageModes(),
                    onNewText: _matchNewText,
                    onEditExisting: _editExisting,
                    onOcrArea: _ocrArea,
                    onImageArea: _imageArea,
                  ),
                ),
              ),
            ),
          ),
        ),
        ),
        ),
        ),
      ),
    );
    });
  }

  Widget _zoomControl() => TextFieldTapRegion(
        child: Material(
          elevation: 2,
          borderRadius: BorderRadius.circular(22),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(tooltip: 'Zoom out (Ctrl −)', visualDensity: VisualDensity.compact, onPressed: () => _setZoom(s.zoom / 1.2), icon: const Icon(Icons.zoom_out)),
            GestureDetector(
                onTap: _fitWidth,
                child: SizedBox(width: 46, child: ValueListenableBuilder(valueListenable: _live, builder: (_, t, __) => Text('${(s.zoom * t.k * 100).round()}%', textAlign: TextAlign.center, style: const TextStyle(fontSize: 13))))),
            IconButton(tooltip: 'Zoom in (Ctrl +)', visualDensity: VisualDensity.compact, onPressed: () => _setZoom(s.zoom * 1.2), icon: const Icon(Icons.zoom_in)),
          ]),
        ),
      );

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
              if (s.hasDoc) Positioned(left: 16, bottom: 12, child: _zoomControl()),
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
              if (s.panel != null && s.selected?.type == AType.image && !wide)
                Positioned(left: 0, right: 0, bottom: 0, height: 300, child: Material(elevation: 8, child: _imagePanel())),
            ]),
          ),
          if (s.panel != null && s.selected?.type == AType.image && wide) ...[const VerticalDivider(width: 1), SizedBox(width: 300, child: _imagePanel())],
        ]),
      ),
    ]);
    // Keys that also mean something while typing (Backspace, Delete, Ctrl+C, Ctrl+Z,
    // Esc...) go to the text field when one has focus; only the rest act app-wide.
    final bindings = <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => s.hasDoc ? _save() : null,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () => s.hasDoc ? _save() : null,
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): _pickOpen,
        const SingleActivator(LogicalKeyboardKey.keyO, meta: true): _pickOpen,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () => s.editingText == null ? s.undo() : null,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): () => s.editingText == null ? s.undo() : null,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.equal, control: true): () => _setZoom(s.zoom * 1.2),
        const SingleActivator(LogicalKeyboardKey.equal, control: true, shift: true): () => _setZoom(s.zoom * 1.2),
        const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true): () => _setZoom(s.zoom * 1.2),
        const SingleActivator(LogicalKeyboardKey.minus, control: true): () => _setZoom(s.zoom / 1.2),
        const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true): () => _setZoom(s.zoom / 1.2),
        const SingleActivator(LogicalKeyboardKey.digit0, control: true): _fitWidth,
        const SingleActivator(LogicalKeyboardKey.equal, meta: true): () => _setZoom(s.zoom * 1.2),
        const SingleActivator(LogicalKeyboardKey.equal, meta: true, shift: true): () => _setZoom(s.zoom * 1.2),
        const SingleActivator(LogicalKeyboardKey.minus, meta: true): () => _setZoom(s.zoom / 1.2),
        const SingleActivator(LogicalKeyboardKey.digit0, meta: true): _fitWidth,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.delete): () => s.editingText == null ? _deleteSel() : null,
        const SingleActivator(LogicalKeyboardKey.backspace): () => s.editingText == null ? _deleteSel() : null,
        const SingleActivator(LogicalKeyboardKey.keyC, control: true): _copySelectedText,
        const SingleActivator(LogicalKeyboardKey.keyC, meta: true): _copySelectedText,
        const SingleActivator(LogicalKeyboardKey.keyM, control: true): () => _setMode(!s.editorMode),
        const SingleActivator(LogicalKeyboardKey.keyT, control: true): () => host?.openInNewTab(),
        const SingleActivator(LogicalKeyboardKey.keyT, meta: true): () => host?.openInNewTab(),
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => s.hasDoc ? _closeDoc() : host?.closeTab(s),
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () => s.hasDoc ? _closeDoc() : host?.closeTab(s),
        const SingleActivator(LogicalKeyboardKey.tab, control: true): () => host?.nextTab(1),
        const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => host?.nextTab(-1),
        const SingleActivator(LogicalKeyboardKey.keyM, meta: true): () => _setMode(!s.editorMode),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          s.textSel = null;
          s.multi.clear();
          s.multiMode = false;
          s.setTool(Tool.select);
        },
      };
    final whileTyping = <ShortcutActivator>{
      for (final k in bindings.keys)
        if (k is SingleActivator && (k.control || k.meta) && {
          LogicalKeyboardKey.keyS, LogicalKeyboardKey.keyO, LogicalKeyboardKey.equal, LogicalKeyboardKey.minus,
          LogicalKeyboardKey.numpadAdd, LogicalKeyboardKey.numpadSubtract, LogicalKeyboardKey.digit0, LogicalKeyboardKey.keyM,
          LogicalKeyboardKey.keyT, LogicalKeyboardKey.keyW, LogicalKeyboardKey.tab,
        }.contains(k.trigger))
          k,
    };
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, e) {
        if (e is KeyUpEvent) return KeyEventResult.ignored;
        final typing = _typingInField();
        for (final b in bindings.entries) {
          if (!b.key.accepts(e, HardwareKeyboard.instance)) continue;
          if (typing && !whileTyping.contains(b.key)) return KeyEventResult.ignored;
          b.value();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffold,
          drawer: !wide && s.hasDoc ? Drawer(width: 200, child: SafeArea(child: _sidebar())) : null,
          body: SafeArea(
            child: Stack(children: [
              body,
              if (_busy || fileProgress.value != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black26,
                    child: Center(child: Card(child: Padding(padding: const EdgeInsets.all(20), child: Row(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(width: 16), Flexible(child: Text(fileProgress.value ?? _busyText)), if (cancelAction != null) TextButton(onPressed: cancelAction, child: const Text('Cancel'))])))),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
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
  void dispose() {
    _img?.dispose();
    super.dispose();
  }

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
        PageRenderer.render(s, p, 260, wanted: () => mounted && _key == key).then((im) {
          if (im == null) return;
          if (!mounted || _key != key) return im.dispose();
          setState(() {
            _img?.dispose();
            _img = im;
          });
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
