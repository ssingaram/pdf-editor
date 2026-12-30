import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'cloud_accounts.dart';
import 'files.dart';

String _message(Object e) => e is FileProblem ? e.message : 'Something went wrong: $e';

/// Sign in to a service, setting the app up for it first if needed. Null: cancelled.
Future<CloudAccount?> connectCloud(BuildContext context, CloudKind k) async {
  if (!await CloudSetup.ready(k) || await CloudSetup.check(k) != null) {
    if (!context.mounted || !await cloudSetupDialog(context, k)) return null;
  }
  if (!context.mounted) return null;
  final stop = Completer<void>();
  Uri? page;
  final nav = Navigator.of(context, rootNavigator: true), bar = ScaffoldMessenger.maybeOf(context);
  var open = true, fix = false;
  unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
            title: Text('Connect ${k.label}'),
            content: const Row(children: [
              SizedBox(width: 28, height: 28, child: CircularProgressIndicator()),
              SizedBox(width: 18),
              Flexible(child: Text('Sign in on the page that opened in your browser, then come back here.')),
            ]),
            actions: [
              TextButton(
                  onPressed: () {
                    fix = true;
                    Navigator.pop(c);
                  },
                  child: const Text('It shows “invalid client”')),
              TextButton(
                  onPressed: () {
                    if (page != null) CloudAccounts.openBrowser(page!);
                  },
                  child: const Text('Open the page again')),
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            ],
          )).whenComplete(() {
    open = false;
    if (!stop.isCompleted) stop.complete();
  }));
  try {
    final a = await CloudAccounts.instance.signIn(k, cancel: stop.future, onAddress: (u) => page = u);
    bar?.showSnackBar(SnackBar(content: Text('${a.label} is connected'), behavior: SnackBarBehavior.floating));
    return a;
  } on CloudCancelled {
    if (fix && context.mounted && await cloudSetupDialog(context, k) && context.mounted) return connectCloud(context, k);
    return null;
  } catch (e) {
    bar?.showSnackBar(SnackBar(content: Text(_message(e)), behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 8)));
    return null;
  } finally {
    if (open) nav.pop();
  }
}

/// The app's own registration with Microsoft or Google. True: complete.
Future<bool> cloudSetupDialog(BuildContext context, CloudKind k) async {
  final ms = k == CloudKind.onedrive;
  final id = TextEditingController(text: await CloudSetup.get('${k.name}.id'));
  final secret = TextEditingController(text: ms ? '' : await CloudSetup.get('gdrive.secret'));
  if (!context.mounted) return false;
  var wrong = id.text.isEmpty ? null : CloudSetup.problem(k, id.text, secret.text);
  final portal = Uri.parse(ms ? 'https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade' : 'https://console.cloud.google.com/auth/clients');
  final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
          builder: (c, set) => AlertDialog(
            title: Text('App registration: ${k.label}'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(ms
                      ? 'Microsoft wants to know which app is asking. Register it once (free):\n\n'
                          '1.  Open the page below and choose New registration.\n'
                          '2.  Name: PDF Editor. Accounts: personal Microsoft accounts only.\n'
                          '3.  Redirect URI: Public client/native (mobile & desktop), http://localhost\n'
                          '4.  Copy the Application (client) ID into the box here.'
                      : 'Google wants to know which app is asking. Register it once (free):\n\n'
                          '1.  Open the page below and create a project.\n'
                          '2.  Turn on the Google Drive API for it.\n'
                          '3.  Audience: External. Add your own Google address as a test user.\n'
                          '4.  Clients: create one of type Desktop app.\n'
                          '5.  Copy its client ID (it ends in .apps.googleusercontent.com) and client secret into the boxes here. '
                              'A new client can take a few minutes to start working.'),
                  const SizedBox(height: 8),
                  TextButton.icon(onPressed: () => CloudAccounts.openBrowser(portal), icon: const Icon(Icons.open_in_new, size: 18), label: Text(ms ? 'Open Microsoft Entra' : 'Open Google Cloud console')),
                  const SizedBox(height: 8),
                  TextField(controller: id, autocorrect: false, decoration: InputDecoration(labelText: ms ? 'Application (client) ID' : 'Client ID', border: const OutlineInputBorder())),
                  if (!ms) ...[
                    const SizedBox(height: 12),
                    TextField(controller: secret, autocorrect: false, decoration: const InputDecoration(labelText: 'Client secret', border: OutlineInputBorder())),
                  ],
                  if (wrong != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(wrong!, style: TextStyle(color: Theme.of(c).colorScheme.error))),
                ]),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              FilledButton(
                  onPressed: () {
                    final w = CloudSetup.problem(k, id.text, secret.text);
                    if (w == null) return Navigator.pop(c, true);
                    set(() => wrong = w);
                  },
                  child: const Text('Save')),
            ],
          )));
  if (ok != true) return false;
  await CloudSetup.set('${k.name}.id', id.text);
  if (!ms) await CloudSetup.set('gdrive.secret', secret.text);
  return CloudSetup.ready(k);
}

/// Connected accounts: add, sign in again, disconnect.
Future<void> cloudAccountsDialog(BuildContext context) => showDialog<void>(
    context: context,
    builder: (c) => ListenableBuilder(
        listenable: CloudAccounts.instance,
        builder: (c, _) => AlertDialog(
              title: const Text('Cloud accounts'),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (final a in [...CloudAccounts.instance.accounts])
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(a.kind.provider.icon, color: a.kind.provider.color),
                        title: Text(a.email),
                        subtitle: Text(a.refresh.isEmpty ? '${a.kind.label} · sign in again' : a.kind.label),
                        onTap: a.refresh.isEmpty ? () => connectCloud(c, a.kind) : null,
                        trailing: TextButton(onPressed: () => CloudAccounts.instance.remove(a), child: const Text('Disconnect')),
                      ),
                    for (final k in CloudKind.values)
                      Row(children: [
                        Expanded(child: Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => connectCloud(c, k), icon: Icon(k.provider.icon, color: k.provider.color), label: Text('Connect ${k.label}')))),
                        TextButton(onPressed: () => cloudSetupDialog(c, k), child: const Text('App registration')),
                      ]),
                    const SizedBox(height: 10),
                    const Text('Sign-ins are kept on this device only. iCloud Drive can’t be connected here: Apple only offers it through its own folder on a Mac or Windows PC.', style: TextStyle(fontSize: 12)),
                  ]),
                ),
              ),
              actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
            )));

/// Where to save: a new name in a folder, or an existing file to replace.
typedef CloudTarget = ({String? folder, String name, CloudItem? replace});

/// Browse an account for a PDF to open. Null: cancelled.
Future<CloudItem?> pickFromCloud(BuildContext context, CloudAccount a) async =>
    (await showDialog<Object>(context: context, builder: (_) => CloudBrowser(account: a))) as CloudItem?;

/// Choose where in an account to save. Null: cancelled.
Future<CloudTarget?> pickCloudTarget(BuildContext context, CloudAccount a, String name) async =>
    (await showDialog<Object>(context: context, builder: (_) => CloudBrowser(account: a, saveName: name))) as CloudTarget?;

class CloudBrowser extends StatefulWidget {
  const CloudBrowser({super.key, required this.account, this.saveName});
  final CloudAccount account;
  final String? saveName; // set: choose where to save
  @override
  State<CloudBrowser> createState() => _CloudBrowserState();
}

class _CloudBrowserState extends State<CloudBrowser> {
  late CloudAccount a = widget.account;
  final List<CloudItem> _path = [];
  bool _shared = false;
  String _search = '';
  List<CloudItem>? _items;
  Object? _error;
  int _turn = 0;
  late final TextEditingController _name = TextEditingController(text: widget.saveName);
  final TextEditingController _find = TextEditingController();
  Timer? _typing;

  bool get _saving => widget.saveName != null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _name.dispose();
    _find.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final turn = ++_turn;
    setState(() {
      _items = null;
      _error = null;
    });
    try {
      final l = await CloudAccounts.instance.list(a, folder: _path.isEmpty ? null : _path.last.id, search: _search.isEmpty ? null : _search, shared: _shared && _path.isEmpty);
      if (_saving) l.removeWhere((i) => !i.folder && !i.name.toLowerCase().endsWith('.pdf'));
      if (mounted && turn == _turn) setState(() => _items = l);
    } catch (e) {
      if (mounted && turn == _turn) setState(() => _error = e);
    }
  }

  void _go(int depth) {
    _path.removeRange(depth, _path.length);
    _clearSearch();
    _load();
  }

  void _clearSearch() {
    _typing?.cancel();
    _find.clear();
    _search = '';
  }

  void _tap(CloudItem i) {
    if (i.folder) {
      _clearSearch();
      _path.add(i);
      _load();
    } else if (_saving) {
      _name.text = i.name;
    } else {
      Navigator.pop(context, i);
    }
  }

  Future<void> _save() async {
    var n = _name.text.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
    if (n.isEmpty || _items == null) return;
    if (!n.toLowerCase().endsWith('.pdf')) n += '.pdf';
    final same = _items!.where((x) => !x.folder && x.name.toLowerCase() == n.toLowerCase()).firstOrNull;
    if (same != null) {
      final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(title: const Text('Replace the file?'), content: Text('“${same.name}” is already in this folder.'), actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Replace')),
              ]));
      if (ok != true) return;
    }
    if (!mounted) return;
    final CloudTarget t = (folder: _path.isEmpty ? null : _path.last.id, name: n, replace: same);
    Navigator.pop(context, t);
  }

  static String _size(int b) => b < 1 << 20 ? '${(b / 1024).ceil()} KB' : '${(b / (1 << 20)).toStringAsFixed(1)} MB';

  Widget _list() {
    if (_error != null) {
      final again = _error is CloudSignInNeeded;
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_message(_error!), textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(
                    onPressed: () async {
                      if (again) {
                        final n = await connectCloud(context, a.kind);
                        if (n == null || !mounted) return;
                        if (n.id != a.id) _path.clear();
                        a = n;
                      }
                      _load();
                    },
                    child: Text(again ? 'Sign in again' : 'Try again')),
              ])));
    }
    final l = _items;
    if (l == null) return const Center(child: CircularProgressIndicator());
    if (l.isEmpty) return Center(child: Text(_search.isEmpty ? 'No folders, PDFs or e-books here' : 'Nothing with that name'));
    return ListView.builder(
        itemCount: l.length,
        itemBuilder: (_, k) {
          final i = l[k], d = i.modified?.toLocal();
          return ListTile(
            dense: true,
            leading: Icon(i.folder ? Icons.folder : Icons.picture_as_pdf_outlined, color: i.folder ? Colors.amber.shade700 : const Color(0xFFD6342C)),
            title: Text(i.name, overflow: TextOverflow.ellipsis),
            subtitle: i.folder ? null : Text([if (i.size > 0) _size(i.size), if (d != null) MaterialLocalizations.of(context).formatMediumDate(d)].join('  ·  ')),
            onTap: () => _tap(i),
          );
        });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size, narrow = size.width < 640;
    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 6, 0),
        child: Row(children: [
          Icon(a.kind.provider.icon, color: a.kind.provider.color),
          const SizedBox(width: 10),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_saving ? 'Save to ${a.kind.label}' : 'Open from ${a.kind.label}', style: Theme.of(context).textTheme.titleMedium),
            Text(a.email, style: Theme.of(context).textTheme.bodySmall, overflow: TextOverflow.ellipsis),
          ])),
          IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh)),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
        ]),
      ),
      if (!_saving)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            controller: _find,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find by name', isDense: true, border: OutlineInputBorder()),
            onChanged: (v) {
              _typing?.cancel();
              _typing = Timer(const Duration(milliseconds: 500), () {
                _search = v.trim();
                _load();
              });
            },
          ),
        ),
      if (_search.isEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [
            TextButton(
                onPressed: () {
                  _shared = false;
                  _go(0);
                },
                child: Text('My files', style: TextStyle(fontWeight: !_shared && _path.isEmpty ? FontWeight.bold : null))),
            if (!_saving && a.kind == CloudKind.gdrive)
              TextButton(
                  onPressed: () {
                    _shared = true;
                    _go(0);
                  },
                  child: Text('Shared with me', style: TextStyle(fontWeight: _shared && _path.isEmpty ? FontWeight.bold : null))),
            for (var i = 0; i < _path.length; i++) ...[const Icon(Icons.chevron_right, size: 16), TextButton(onPressed: () => _go(i + 1), child: Text(_path[i].name))],
          ]),
        ),
      const Divider(height: 1),
      Expanded(child: Material(type: MaterialType.transparency, child: _list())),
      if (_saving)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(
                child: TextField(
                    controller: _name,
                    inputFormatters: [LengthLimitingTextInputFormatter(200)],
                    onSubmitted: (_) => _save(),
                    decoration: const InputDecoration(labelText: 'File name', isDense: true, border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            FilledButton(onPressed: _items == null ? null : _save, child: const Text('Save here')),
          ]),
        ),
    ]);
    return narrow ? Dialog.fullscreen(child: SafeArea(child: body)) : Dialog(child: SizedBox(width: 600, height: size.height * .8, child: body));
  }
}
