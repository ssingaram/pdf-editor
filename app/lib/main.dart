import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'book.dart';
import 'cloud.dart';
import 'cloud_accounts.dart';
import 'docs.dart';
import 'files.dart';
import 'home.dart';
import 'state.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  runApp(PdfEditorApp(args: args));
}

class PdfEditorApp extends StatefulWidget {
  const PdfEditorApp({super.key, this.args = const []});
  final List<String> args;
  @override
  State<PdfEditorApp> createState() => _PdfEditorAppState();
}

/// The window: a strip of document tabs, each with its own editor.
class _PdfEditorAppState extends State<PdfEditorApp> implements TabHost {
  final List<EditorState> tabs = [EditorState()];
  int cur = 0;
  final Recents _recents = Recents();
  final GlobalKey<NavigatorState> _nav = GlobalKey<NavigatorState>();

  @override
  Recents get recents => _recents;

  @override
  void initState() {
    super.initState();
    LicenseRegistry.addLicense(() async* {
      yield LicenseEntryWithLineBreaks(['bookcore (DjVu, RAR, 7z and KFX)'], await rootBundle.loadString('assets/licenses/bookcore.txt'));
      yield LicenseEntryWithLineBreaks(['Liberation fonts'], await rootBundle.loadString('assets/fonts/OFL-liberation.txt'));
    });
    _recents.load();
    Cloud.warm();
    CloudAccounts.instance.load();
    final paths = widget.args.where(isReadable).toList();
    for (var i = 0; i < paths.length; i++) {
      final s = i == 0 ? tabs.first : EditorState();
      s.pending = (path: paths[i], bytes: null, name: null, uri: null);
      if (i > 0) tabs.add(s);
    }
    openChannel.setMethodCallHandler(_onPlatform);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        fileProgress.value = isAndroid ? 'Getting the file…' : null;
        final file = await openChannel.invokeMethod<dynamic>('getPending').whenComplete(() => fileProgress.value = null);
        await _incoming(file);
      } on MissingPluginException {
        // not available on this platform
      } catch (e) {
        debugPrint('getPending: $e');
      }
    });
  }

  Future<dynamic> _onPlatform(MethodCall call) async {
    if (call.method == 'progress') onTransferProgress(call.arguments);
    if (call.method == 'openFile' || call.method == 'openPaths') _incoming(call.arguments);
    return null;
  }

  /// Files handed to the app (double-click, "Open with", share): each in its own tab.
  Future<void> _incoming(dynamic data) async {
    if (data == null) return;
    if (data is List) {
      for (final p in data) {
        openInNewTab(path: p.toString());
      }
    } else if (data is Map && data['error'] != null) {
      _say(data['error']);
    } else {
      try {
        final f = await fromAndroid(data);
        if (f != null) await openInNewTab(bytes: f.bytes, name: f.name, uri: f.uri);
      } catch (e) {
        _say(e);
      }
    }
  }

  void _say(Object message) {
    debugPrint('$message');
    final ctx = _nav.currentContext;
    if (ctx == null || !ctx.mounted) return;
    ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(message is FileProblem || message is String ? '$message' : 'The file couldn’t be opened: $message'), behavior: SnackBarBehavior.floating));
  }

  @override
  Future<void> openInNewTab({String? path, Uint8List? bytes, String? name, String? uri}) async {
    if (path == null && bytes == null) {
      try {
        final f = await pickPdf(dir: _recents.lastDir);
        if (f == null) return;
        (path, bytes, name, uri) = (f.path, f.bytes, f.name, f.uri);
      } catch (e) {
        return _say(e);
      }
    }
    // reuse the current tab if it has nothing open
    final here = tabs[cur];
    final reuse = !here.hasDoc && here.pending == null;
    final s = reuse ? here : EditorState();
    if (!reuse) s.editorMode = here.editorMode;
    s.pending = (path: path, bytes: bytes, name: name ?? (path == null ? null : File(path).uri.pathSegments.last), uri: uri);
    setState(() {
      if (!reuse) {
        tabs.add(s);
        cur = tabs.length - 1;
      }
    });
    if (reuse) s.touch();
  }

  @override
  void closeTab(EditorState s) => _closeAt(tabs.indexOf(s));

  Future<void> _closeAt(int i) async {
    if (i < 0 || i >= tabs.length) return;
    final s = tabs[i];
    if (s.changed && s.hasDoc) {
      final ctx = _nav.currentContext;
      if (ctx == null) return;
      final ok = await showDialog<bool>(
          context: ctx,
          builder: (c) => AlertDialog(
                title: const Text('Discard changes?'),
                content: Text('“${s.title}” has unsaved changes.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
                ],
              ));
      if (ok != true) return;
    }
    await s.clear();
    if (tabs.length == 1) {
      s.title = 'PDF Editor';
      s.scrollOffset = 0;
      s.touch(); // the last tab shows the start page
      setState(() {});
      return;
    }
    setState(() {
      tabs.removeAt(i);
      if (cur >= tabs.length || cur > i) cur = (cur - (cur > i ? 1 : 0)).clamp(0, tabs.length - 1);
    });
    s.dispose();
  }

  @override
  void nextTab(int step) {
    if (tabs.length < 2) return;
    setState(() => cur = (cur + step) % tabs.length);
  }

  @override
  void tabsChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: b),
          visualDensity: VisualDensity.standard,
        );
    final s = tabs[cur];
    return MaterialApp(
      title: 'PDF Editor $appVersion',
      navigatorKey: _nav,
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: Material(
        child: Column(children: [
          SafeArea(
            bottom: false,
            child: ListenableBuilder(
              listenable: Listenable.merge(tabs),
              builder: (_, __) => TabStrip(
                tabs: tabs,
                current: cur,
                onSelect: (i) => setState(() => cur = i),
                onClose: _closeAt,
                onNew: () => openInNewTab(),
              ),
            ),
          ),
          Expanded(child: Builder(builder: (ctx) => MediaQuery.removePadding(context: ctx, removeTop: true, child: Home(key: ObjectKey(s), s: s, host: this)))),
        ]),
      ),
    );
  }
}
