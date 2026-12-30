import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'book.dart';
import 'cloud.dart';
import 'files.dart';

/// OneDrive and Google Drive accounts signed in to from inside the app. Files
/// are read and written over the internet, so no sync app is needed.

enum CloudKind {
  onedrive(CloudProvider.onedrive),
  gdrive(CloudProvider.googleDrive);

  const CloudKind(this.provider);
  final CloudProvider provider;
  String get label => provider.label;
}

/// Where the services are (replaced by a local server in the tests).
class CloudHosts {
  static String msLogin = 'https://login.microsoftonline.com/consumers/oauth2/v2.0';
  static String graph = 'https://graph.microsoft.com/v1.0';
  static String googleAuth = 'https://accounts.google.com/o/oauth2/v2/auth';
  static String googleToken = 'https://oauth2.googleapis.com';
  static String googleApi = 'https://www.googleapis.com';
}

/// The app's registration with Microsoft and Google: built into released
/// versions, or typed in once on this device. These name the app; they give no
/// access to any account.
class CloudSetup {
  static const _builtIn = {
    'onedrive.id': String.fromEnvironment('ONEDRIVE_CLIENT_ID'),
    'gdrive.id': String.fromEnvironment('GOOGLE_CLIENT_ID'),
    'gdrive.secret': String.fromEnvironment('GOOGLE_CLIENT_SECRET'),
  };

  static Future<String> get(String key) async {
    final sp = await SharedPreferences.getInstance();
    return choose(key, (k) => sp.getString('cloud.$k') ?? '', _builtIn);
  }

  /// The registration typed on this device, unless it can't be right and the
  /// app was built with one: then sign-in goes straight to the service's page.
  static String choose(String key, String Function(String) typed, Map<String, String> builtIn) {
    final kind = key.startsWith('gdrive') ? CloudKind.gdrive : CloudKind.onedrive;
    String of(String Function(String) from, String part) => from('${kind.name}.$part');
    bool good(String Function(String) from) => problem(kind, of(from, 'id'), kind == CloudKind.gdrive ? of(from, 'secret') : '') == null;
    String ready(String k) => builtIn[k] ?? '';
    if (good(typed)) return typed(key);
    if (good(ready)) return ready(key);
    final own = typed(key);
    return own.isNotEmpty ? own : ready(key);
  }

  static Future<void> set(String key, String value) async => (await SharedPreferences.getInstance()).setString('cloud.$key', value.trim());

  /// What is wrong with a registration as typed, in words; null: it looks right.
  /// (Microsoft and Google only say "invalid client" on their own page.)
  static String? problem(CloudKind k, String id, [String secret = '']) {
    id = id.trim();
    secret = secret.trim();
    final google = RegExp(r'^\d+(-[A-Za-z0-9_]+)?\.apps\.googleusercontent\.com$'), guid = RegExp(r'^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$');
    if (k == CloudKind.onedrive) {
      if (guid.hasMatch(id)) return null;
      if (google.hasMatch(id)) return 'This is a Google client ID. OneDrive needs the one from Microsoft Entra.';
      return 'This isn’t an Application (client) ID. It looks like 1a2b3c4d-1234-1234-1234-1a2b3c4d5e6f.';
    }
    if (id.startsWith('GOCSPX-')) return 'This is the client secret. The client ID goes in the first box and ends in .apps.googleusercontent.com.';
    if (guid.hasMatch(id)) return 'This is a Microsoft ID. Google Drive needs the client ID from Google Cloud.';
    if (id.contains('@')) return 'This is an e-mail address. The client ID ends in .apps.googleusercontent.com.';
    if (!google.hasMatch(id)) return 'This isn’t a complete client ID. It starts with a number and ends in .apps.googleusercontent.com.';
    if (secret.isEmpty) return 'The client secret is missing.';
    if (secret.contains('.apps.googleusercontent.com')) return 'The second box needs the client secret, not the client ID.';
    return null;
  }

  static Future<String?> check(CloudKind k) async => problem(k, await get('${k.name}.id'), k == CloudKind.gdrive ? await get('gdrive.secret') : '');

  static Future<bool> ready(CloudKind k) async => (await get('${k.name}.id')).isNotEmpty && (k != CloudKind.gdrive || (await get('gdrive.secret')).isNotEmpty);
}

class CloudItem {
  const CloudItem({required this.id, required this.name, this.folder = false, this.size = 0, this.modified, this.rev = ''});
  final String id, name;
  final bool folder;
  final int size;
  final DateTime? modified;

  /// Changes whenever the file's content does.
  final String rev;
}

/// The sign-in has ended: the person has to sign in again.
class CloudSignInNeeded extends FileProblem {
  CloudSignInNeeded(this.account) : super('Your ${account.kind.label} sign-in has ended. Sign in again from the cloud menu');
  final CloudAccount account;
}

/// The file was changed in the cloud since it was opened.
class CloudConflict extends FileProblem {
  const CloudConflict() : super('This file was changed in the cloud after you opened it');
}

class CloudCancelled implements Exception {}

class CloudAccount {
  CloudAccount({required this.kind, required this.id, required this.email, required this.refresh});
  final CloudKind kind;
  final String id, email;
  String refresh; // empty: signed out by the service
  String _access = '';
  DateTime _until = DateTime(2000);
  Future<String>? _renewing;

  String get label => '${kind.label} ($email)';
  CloudPlace get place => CloudPlace(kind.provider, '', account: email);
  Map<String, dynamic> toJson() => {'kind': kind.name, 'id': id, 'email': email, 'refresh': refresh};
}

class _Answer {
  _Answer(this.status, this.headers, this.body);
  final int status;
  final HttpHeaders headers;
  final Uint8List body;
  bool get ok => status >= 200 && status < 300;
  Map<String, dynamic> get json {
    try {
      return jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }
}

class CloudAccounts extends ChangeNotifier {
  CloudAccounts._();
  static final CloudAccounts instance = CloudAccounts._();

  List<CloudAccount> accounts = [];

  static const _store = FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false));
  static const _key = 'cloudAccounts';
  Future<void>? _loading;

  /// Opens the browser (replaced in the tests).
  static Future<bool> Function(Uri) openBrowser = (u) => launchUrl(u, mode: LaunchMode.externalApplication);

  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      final t = await _store.read(key: _key);
      if (t == null) return;
      for (final j in (jsonDecode(t) as List).cast<Map<String, dynamic>>()) {
        final k = CloudKind.values.where((x) => x.name == j['kind']).firstOrNull;
        if (k == null || accounts.any((a) => a.kind == k && a.id == j['id'])) continue;
        accounts.add(CloudAccount(kind: k, id: j['id'] as String, email: j['email'] as String, refresh: j['refresh'] as String));
      }
      notifyListeners();
    } catch (e) {
      debugPrint('cloud accounts: $e');
    }
  }

  /// Kept in the system's protected store (Keychain, Credential Manager/DPAPI, Android Keystore).
  /// If that isn't available the sign-in only lasts until the app closes.
  Future<void> _persist() async {
    try {
      await _store.write(key: _key, value: jsonEncode([for (final a in accounts) a.toJson()]));
    } catch (e) {
      debugPrint('cloud accounts not kept: ${e.runtimeType}');
    }
  }

  // ---------- addresses ----------

  static String uriOf(CloudAccount a, String item) => Uri(scheme: 'pdfcloud', host: a.kind.name, pathSegments: [a.id, item]).toString();
  static bool isCloud(String? uri) => uri != null && uri.startsWith('pdfcloud://');

  (CloudAccount, String) _parse(String uri) {
    final u = Uri.parse(uri);
    final a = accounts.where((x) => x.kind.name == u.host && x.id == u.pathSegments.first).firstOrNull;
    if (a == null) throw const FileProblem('That cloud account isn’t connected on this device. Connect it from the cloud menu');
    return (a, u.pathSegments[1]);
  }

  /// The badge for a document from a connected account.
  CloudPlace? placeOf(String uri) {
    final u = Uri.tryParse(uri);
    final k = CloudKind.values.where((x) => x.name == u?.host).firstOrNull;
    if (u == null || k == null || u.pathSegments.isEmpty) return null;
    return accounts.where((x) => x.kind == k && x.id == u.pathSegments.first).firstOrNull?.place ?? CloudPlace(k.provider, '');
  }

  // the content each open file had when it was last read or written
  final Map<String, String> _revs = {};
  String revOf(String? uri) => _revs[uri] ?? '';

  // ---------- network ----------

  static HttpClient _http() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..autoUncompress = true;

  /// One request. Connection problems become messages; [onBytes] reports a download.
  static Future<_Answer> _once(String method, Uri uri, {Map<String, String> headers = const {}, List<int>? body, bool Function()? cancelled, void Function(int, int)? onBytes}) async {
    final c = _http();
    try {
      final q = await c.openUrl(method, uri);
      q.followRedirects = false; // a redirect must not carry the account's token to another server
      headers.forEach(q.headers.set);
      if (body != null) {
        q.contentLength = body.length;
        q.add(body);
      } else if (method != 'GET') {
        q.contentLength = 0;
      }
      final r = await q.close().timeout(const Duration(seconds: 120));
      final out = BytesBuilder(copy: false);
      await for (final part in r.timeout(const Duration(seconds: 60))) {
        if (cancelled?.call() ?? false) throw CloudCancelled();
        out.add(part);
        onBytes?.call(out.length, r.contentLength);
      }
      return _Answer(r.statusCode, r.headers, out.takeBytes());
    } finally {
      c.close(force: true);
    }
  }

  static bool _isNetwork(Object e) => e is SocketException || e is TimeoutException || e is HttpException || e is HandshakeException;

  static Never _offline() => throw const FileProblem('No connection to the cloud service. Check the internet connection and try again');

  /// A request that may safely be repeated: tried again when the line or the service hiccups.
  static Future<_Answer> _try(String method, Uri uri, {Map<String, String> headers = const {}, List<int>? body, bool Function()? cancelled, void Function(int, int)? onBytes}) async {
    for (var n = 0;; n++) {
      try {
        final r = await _once(method, uri, headers: headers, body: body, cancelled: cancelled, onBytes: onBytes);
        if ((r.status == 429 || r.status >= 500) && n < 2) {
          final wait = int.tryParse(r.headers.value('retry-after') ?? '') ?? n + 1;
          await Future<void>.delayed(Duration(seconds: math.min(wait, 15)));
          continue;
        }
        return r;
      } catch (e) {
        if (!_isNetwork(e)) rethrow;
        if (n >= 2) _offline();
        await Future<void>.delayed(Duration(seconds: n + 1));
      }
    }
  }

  Future<_Answer> _call(CloudAccount a, String method, String url, {Object? json, Map<String, String> headers = const {}, List<int>? body, bool Function()? cancelled, void Function(int, int)? onBytes}) async {
    for (var n = 0;; n++) {
      final r = await _try(method, Uri.parse(url),
          headers: {'authorization': 'Bearer ${await _token(a, renew: n > 0)}', if (json != null) 'content-type': 'application/json; charset=utf-8', ...headers},
          body: json != null ? utf8.encode(jsonEncode(json)) : body,
          cancelled: cancelled,
          onBytes: onBytes);
      if (r.status == 401 && n == 0) continue; // the access expired early
      if (r.status == 401) throw CloudSignInNeeded(a);
      return r;
    }
  }

  static Never _fail(_Answer r) {
    final e = r.json['error'];
    final code = e is Map ? '${e['code']}' : '', text = e is Map ? '${e['message'] ?? ''}' : '';
    final reasons = e is Map && e['errors'] is List ? (e['errors'] as List).map((x) => x is Map ? '${x['reason']}' : '').join(' ') : '';
    final all = '$code $reasons $text';
    if (r.status == 404 || r.status == 410) throw const FileProblem('That file or folder isn’t in the cloud any more');
    if (all.contains('accessNotConfigured') || all.contains('SERVICE_DISABLED') || all.contains('has not been used in project')) {
      throw const FileProblem('The Google Drive API isn’t switched on for your Google project. Turn it on in the Google Cloud console, wait a few minutes and try again');
    }
    if (r.status == 507 || all.contains('quota') && all.toLowerCase().contains('storage')) throw const FileProblem('The cloud storage is full');
    if (r.status == 409 || code == 'nameAlreadyExists') throw const FileProblem('A file with that name is already there. Choose another name');
    if (r.status == 423) throw const FileProblem('The file is locked because it’s open somewhere else. Close it there, or save a copy');
    if (r.status == 403) throw const FileProblem('This account isn’t allowed to change or open that file');
    throw FileProblem('The cloud service reported a problem (${r.status}${text.isEmpty ? '' : ': $text'})');
  }

  Future<Map<String, dynamic>> _get(CloudAccount a, String url) async {
    final r = await _call(a, 'GET', url);
    if (!r.ok) _fail(r);
    return r.json;
  }

  // ---------- signing in ----------

  static String _form(Map<String, String> m) => m.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');
  static const _formType = {'content-type': 'application/x-www-form-urlencoded'};
  static String _random(int n) {
    final r = math.Random.secure();
    return base64Url.encode([for (var i = 0; i < n; i++) r.nextInt(256)]).replaceAll('=', '');
  }

  static String _tokenUrl(CloudKind k) => k == CloudKind.onedrive ? '${CloudHosts.msLogin}/token' : '${CloudHosts.googleToken}/token';

  Future<String> _token(CloudAccount a, {bool renew = false}) async {
    if (!renew && a._access.isNotEmpty && DateTime.now().isBefore(a._until)) return a._access;
    return a._renewing ??= _renew(a).whenComplete(() => a._renewing = null);
  }

  Future<String> _renew(CloudAccount a) async {
    if (a.refresh.isEmpty) throw CloudSignInNeeded(a);
    final r = await _try('POST', Uri.parse(_tokenUrl(a.kind)),
        headers: _formType,
        body: utf8.encode(_form({
          'client_id': await CloudSetup.get('${a.kind.name}.id'),
          if (a.kind == CloudKind.gdrive) 'client_secret': await CloudSetup.get('gdrive.secret'),
          'grant_type': 'refresh_token',
          'refresh_token': a.refresh,
          if (a.kind == CloudKind.onedrive) 'scope': _msScope,
        })));
    if (!r.ok) {
      if (r.json['error'] == 'invalid_grant' || r.json['error'] == 'interaction_required') {
        a.refresh = '';
        await _persist();
        notifyListeners();
        throw CloudSignInNeeded(a);
      }
      _signInProblem(a.kind, r);
    }
    _take(a, r.json);
    await _persist();
    return a._access;
  }

  void _take(CloudAccount a, Map<String, dynamic> j) {
    a._access = '${j['access_token'] ?? ''}';
    a._until = DateTime.now().add(Duration(seconds: ((j['expires_in'] as num?)?.toInt() ?? 3600) - 120));
    if (j['refresh_token'] is String) a.refresh = j['refresh_token'] as String;
  }

  static Never _signInProblem(CloudKind k, _Answer r) {
    final e = '${r.json['error'] ?? r.status}';
    if (e == 'invalid_client' || e == 'unauthorized_client') {
      throw FileProblem('${k == CloudKind.onedrive ? 'Microsoft' : 'Google'} doesn’t recognise this app’s ID. Check it under “App registration” in the cloud menu');
    }
    throw FileProblem('Signing in to ${k.label} didn’t work ($e)');
  }

  static const _msScope = 'offline_access User.Read Files.ReadWrite';
  static const _driveScope = 'https://www.googleapis.com/auth/drive';

  /// Sign in with the device's own browser, which hands the result to a small
  /// server that only this device can reach (the services' method for installed
  /// apps, with PKCE). The app never sees the password.
  /// [cancel] completes when the person gives up; [onAddress] gets the page's address.
  Future<CloudAccount> signIn(CloudKind k, {required Future<void> cancel, void Function(Uri)? onAddress}) async {
    if (!await CloudSetup.ready(k)) throw FileProblem('${k.label} isn’t set up in this app yet');
    final servers = [await HttpServer.bind(InternetAddress.loopbackIPv4, 0)];
    final port = servers.first.port;
    try {
      // “localhost” may lead to either kind of address
      servers.add(await HttpServer.bind(InternetAddress.loopbackIPv6, port));
    } catch (_) {}
    try {
      final verifier = _random(48), state = _random(24);
      final back = k == CloudKind.onedrive ? 'http://localhost:$port' : 'http://127.0.0.1:$port';
      final id = await CloudSetup.get('${k.name}.id');
      final q = {
        'client_id': id,
        'response_type': 'code',
        'redirect_uri': back,
        'state': state,
        'code_challenge': base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', ''),
        'code_challenge_method': 'S256',
        if (k == CloudKind.onedrive) ...{'scope': _msScope, 'response_mode': 'query', 'prompt': 'select_account'} else ...{'scope': _driveScope, 'access_type': 'offline', 'prompt': 'consent select_account'},
      };
      final page = Uri.parse('${k == CloudKind.onedrive ? '${CloudHosts.msLogin}/authorize' : CloudHosts.googleAuth}?${_form(q)}');
      final got = Completer<Map<String, String>>();
      for (final server in servers) {
        server.listen((r) async {
          final p = r.uri.queryParameters;
          final mine = p['state'] == state && (p.containsKey('code') || p.containsKey('error'));
          r.response.statusCode = mine ? 200 : 404;
          r.response.headers.contentType = ContentType.html;
          if (mine) {
            r.response.write('<!doctype html><meta name="viewport" content="width=device-width"><title>PDF Editor</title>'
                '<body style="font:18px system-ui;text-align:center;padding:15vh 20px"><h2>${p.containsKey('code') ? 'You’re signed in' : 'Sign-in cancelled'}</h2><p>Close this page and go back to PDF Editor.</p>');
          }
          await r.response.close();
          if (mine && !got.isCompleted) got.complete(p);
        }, onError: (_) {});
      }
      onAddress?.call(page);
      if (!await openBrowser(page)) throw const FileProblem('The browser couldn’t be opened');
      final p = await Future.any<Map<String, String>?>([got.future, cancel.then((_) => null)]);
      if (p == null) throw CloudCancelled();
      if (p['code'] == null) {
        if (p['error'] == 'access_denied') throw CloudCancelled();
        throw FileProblem('Signing in to ${k.label} didn’t work (${p['error']})');
      }
      final r = await _try('POST', Uri.parse(_tokenUrl(k)),
          headers: _formType,
          body: utf8.encode(_form({
            'client_id': id,
            if (k == CloudKind.gdrive) 'client_secret': await CloudSetup.get('gdrive.secret'),
            'grant_type': 'authorization_code',
            'code': p['code']!,
            'redirect_uri': back,
            'code_verifier': verifier,
            if (k == CloudKind.onedrive) 'scope': _msScope,
          })));
      if (!r.ok) _signInProblem(k, r);
      if (k == CloudKind.gdrive && r.json['scope'] is String && !(r.json['scope'] as String).split(' ').contains(_driveScope)) {
        throw const FileProblem('Google Drive access wasn’t ticked on Google’s page. Sign in again and tick the box for your Drive files');
      }
      final fresh = CloudAccount(kind: k, id: '', email: '', refresh: '');
      _take(fresh, r.json);
      final who = await _who(fresh);
      await load();
      final a = CloudAccount(kind: k, id: who.$1, email: who.$2, refresh: fresh.refresh)
        .._access = fresh._access
        .._until = fresh._until;
      final at = accounts.indexWhere((x) => x.kind == k && x.id == a.id);
      at < 0 ? accounts.add(a) : accounts[at] = a;
      await _persist();
      notifyListeners();
      return a;
    } finally {
      for (final s in servers) {
        // the last page is still on its way to the browser
        unawaited(Future<void>.delayed(const Duration(milliseconds: 500), () => s.close(force: true)));
      }
    }
  }

  Future<(String, String)> _who(CloudAccount a) async {
    if (a.kind == CloudKind.onedrive) {
      final j = await _get(a, '${CloudHosts.graph}/me?\$select=id,mail,userPrincipalName,displayName');
      return ('${j['id']}', '${j['mail'] ?? j['userPrincipalName'] ?? j['displayName'] ?? 'account'}');
    }
    final u = (await _get(a, '${CloudHosts.googleApi}/drive/v3/about?fields=user(permissionId,emailAddress)'))['user'] as Map;
    return ('${u['permissionId']}', '${u['emailAddress']}');
  }

  /// Forget the account on this device.
  Future<void> remove(CloudAccount a) async {
    accounts.remove(a);
    await _persist();
    notifyListeners();
    if (a.kind == CloudKind.gdrive && a.refresh.isNotEmpty) {
      try {
        await _once('POST', Uri.parse('${CloudHosts.googleToken}/revoke'), headers: _formType, body: utf8.encode(_form({'token': a.refresh})));
      } catch (_) {}
    }
  }

  // ---------- files ----------

  static const _gFields = 'id,name,mimeType,size,modifiedTime,headRevisionId,shortcutDetails(targetId,targetMimeType)';
  static const _gFolder = 'application/vnd.google-apps.folder', _gShortcut = 'application/vnd.google-apps.shortcut';
  // e-books are often stored under a general type
  static const _gTypes = [
    'application/pdf', 'application/octet-stream', 'application/epub+zip', 'application/x-mobipocket-ebook', 'application/vnd.amazon.ebook', 'application/x-fictionbook+xml', 'application/x-fictionbook', //
    'application/zip', 'application/x-zip-compressed', 'application/x-cbz', 'application/x-cbr', 'application/vnd.comicbook+zip', 'application/vnd.comicbook-rar', 'image/vnd.djvu', 'image/x-djvu', 'application/x-7z-compressed', 'application/vnd.rar', 'application/x-rar-compressed', 'text/plain', 'text/html', 'text/xml', 'application/xml'
  ];
  static const _msFields = 'id,name,size,file,folder,lastModifiedDateTime,cTag';

  static CloudItem _msItem(Map<String, dynamic> j) => CloudItem(
      id: '${j['id']}',
      name: '${j['name']}',
      folder: j['folder'] != null,
      size: (j['size'] as num?)?.toInt() ?? 0,
      modified: DateTime.tryParse('${j['lastModifiedDateTime']}'),
      rev: '${j['cTag'] ?? ''}');

  static CloudItem? _gItem(Map<String, dynamic> j) {
    var id = '${j['id']}', type = '${j['mimeType']}';
    final cut = j['shortcutDetails'];
    if (type == _gShortcut) {
      if (cut is! Map) return null;
      id = '${cut['targetId']}';
      type = '${cut['targetMimeType']}';
    }
    final name = '${j['name']}', folder = type == _gFolder;
    if (!folder && type != 'application/pdf' && !isReadable(name)) return null;
    return CloudItem(
        id: id, name: name, folder: folder, size: int.tryParse('${j['size']}') ?? 0, modified: DateTime.tryParse('${j['modifiedTime']}'), rev: '${j['headRevisionId'] ?? ''}');
  }

  static List<CloudItem> _sorted(List<CloudItem> l) => l
    ..sort((a, b) => a.folder != b.folder ? (a.folder ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// The folders and PDFs in a folder ([folder] null: the top), or those found
  /// by name with [search], or shared by others (Google Drive).
  Future<List<CloudItem>> list(CloudAccount a, {String? folder, String? search, bool shared = false}) async {
    final out = <CloudItem>[];
    if (a.kind == CloudKind.onedrive) {
      final base = '${CloudHosts.graph}/me/drive';
      String? url = search != null
          ? "$base/root/search(q='${Uri.encodeComponent(search.replaceAll("'", "''"))}')?\$select=$_msFields&\$top=200"
          : '$base/${folder == null ? 'root' : 'items/${Uri.encodeComponent(folder)}'}/children?\$select=$_msFields&\$top=200';
      for (var n = 0; url != null && n < (search != null ? 3 : 50); n++) {
        final j = await _get(a, url);
        for (final x in (j['value'] as List? ?? const []).cast<Map<String, dynamic>>()) {
          final i = _msItem(x);
          if (search != null ? !i.folder && isReadable(i.name) : i.folder || isReadable(i.name)) out.add(i);
        }
        url = j['@odata.nextLink'] as String?;
      }
      return _sorted(out);
    }
    String esc(String t) => t.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final q = [
      'trashed=false',
      if (search != null) "name contains '${esc(search)}'" else if (shared) 'sharedWithMe=true' else "'${esc(folder ?? 'root')}' in parents",
      "(${[..._gTypes, if (search == null) ...[_gFolder, _gShortcut]].map((t) => "mimeType='$t'").join(' or ')})",
    ].join(' and ');
    String? next;
    for (var n = 0; n < (search != null ? 1 : 20); n++) {
      final j = await _get(
          a,
          '${CloudHosts.googleApi}/drive/v3/files?${_form({
                'q': q,
                'pageSize': search != null ? '200' : '1000',
                'fields': 'nextPageToken,files($_gFields)',
                'supportsAllDrives': 'true',
                'includeItemsFromAllDrives': 'true',
                if (next != null) 'pageToken': next,
              })}');
      for (final x in (j['files'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        final i = _gItem(x);
        if (i != null) out.add(i);
      }
      next = j['nextPageToken'] as String?;
      if (next == null) break;
    }
    return _sorted(out);
  }

  Future<CloudItem> _info(CloudAccount a, String id) async {
    final e = Uri.encodeComponent(id);
    return a.kind == CloudKind.onedrive
        ? _msItem(await _get(a, '${CloudHosts.graph}/me/drive/items/$e?\$select=$_msFields'))
        : _gItem(await _get(a, '${CloudHosts.googleApi}/drive/v3/files/$e?supportsAllDrives=true&fields=${Uri.encodeQueryComponent(_gFields)}')) ?? (throw const FileProblem('That file isn’t a PDF or an e-book'));
  }

  Future<T> _withProgress<T>(String start, Future<T> Function(bool Function() cancelled) job) async {
    var stop = false;
    cancelAction = () => stop = true;
    fileProgress.value = start;
    try {
      return await job(() => stop);
    } finally {
      cancelAction = null;
      fileProgress.value = null;
    }
  }

  /// Download a document. Throws [CloudCancelled].
  Future<PickedPdf> open(String uri) async {
    await load();
    final (a, id) = _parse(uri);
    return _withProgress('Getting the file from ${a.kind.label}…', (cancelled) async {
      final i = await _info(a, id);
      final e = Uri.encodeComponent(id);
      void show(int done, int _) => fileProgress.value = progressText(done, i.size);
      var r = await _call(a, 'GET', a.kind == CloudKind.onedrive ? '${CloudHosts.graph}/me/drive/items/$e/content' : '${CloudHosts.googleApi}/drive/v3/files/$e?alt=media&supportsAllDrives=true',
          cancelled: cancelled, onBytes: show);
      if (r.status == 302 || r.status == 301 || r.status == 307) {
        // OneDrive hands out a one-time address, which needs no token
        r = await _try('GET', Uri.parse(r.headers.value('location')!), cancelled: cancelled, onBytes: show);
      }
      if (cancelled()) throw CloudCancelled();
      if (!r.ok) _fail(r);
      if (i.size > 0 && r.body.length != i.size) throw const FileProblem('The download was cut short. Try again');
      _revs[uri] = i.rev;
      return PickedPdf(name: i.name, uri: uri, bytes: r.body);
    });
  }

  /// Write a document back. [rev]: its content when it was opened; if it has
  /// changed since, throws [CloudConflict] and leaves it alone.
  Future<void> save(String uri, Uint8List bytes, {String rev = ''}) async {
    await load();
    final (a, id) = _parse(uri);
    await _withProgress('Saving to ${a.kind.label}…', (cancelled) async {
      if (rev.isNotEmpty) {
        final now = (await _info(a, id)).rev;
        if (now.isNotEmpty && now != rev) throw const CloudConflict();
      }
      final i = await _upload(a, bytes, cancelled, id: id);
      _revs[uri] = i.rev;
    });
  }

  /// Save a new document into a folder ([folder] null: the top); returns its address.
  Future<String> create(CloudAccount a, String? folder, String name, Uint8List bytes) => _withProgress('Saving to ${a.kind.label}…', (cancelled) async {
        final i = await _upload(a, bytes, cancelled, folder: folder, name: name);
        final uri = uriOf(a, i.id);
        _revs[uri] = i.rev;
        return uri;
      });

  /// Uploads go in pieces, and nothing changes in the cloud until the last one
  /// has arrived: an interrupted save leaves the old file as it was.
  Future<CloudItem> _upload(CloudAccount a, Uint8List bytes, bool Function() cancelled, {String? id, String? folder, String name = ''}) async {
    final ms = a.kind == CloudKind.onedrive;
    final String session;
    if (ms) {
      final base = '${CloudHosts.graph}/me/drive';
      final where = id != null ? '$base/items/${Uri.encodeComponent(id)}' : '$base/${folder == null ? 'root' : 'items/${Uri.encodeComponent(folder)}'}:/${Uri.encodeComponent(name)}:';
      final r = await _call(a, 'POST', '$where/createUploadSession', json: {
        'item': {'@microsoft.graph.conflictBehavior': id != null ? 'replace' : 'fail'}
      });
      if (!r.ok) _fail(r);
      session = '${r.json['uploadUrl']}';
    } else {
      final r = await _call(a, id != null ? 'PATCH' : 'POST',
          '${CloudHosts.googleApi}/upload/drive/v3/files${id != null ? '/${Uri.encodeComponent(id)}' : ''}?uploadType=resumable&supportsAllDrives=true&fields=${Uri.encodeQueryComponent(_gFields)}',
          json: id != null ? <String, dynamic>{} : {'name': name, 'mimeType': 'application/pdf', 'parents': [folder ?? 'root']},
          headers: {'x-upload-content-type': 'application/pdf', 'x-upload-content-length': '${bytes.length}'});
      if (!r.ok) _fail(r);
      session = r.headers.value('location')!;
    }
    final to = Uri.parse(session), total = bytes.length;
    const piece = 10 * 1024 * 1024; // a multiple of 320 KB (OneDrive) and 256 KB (Google)
    var at = 0, troubles = 0;
    while (true) {
      if (cancelled()) {
        try {
          await _once('DELETE', to);
        } catch (_) {}
        throw CloudCancelled();
      }
      fileProgress.value = 'Saving to ${a.kind.label}… ${(100 * at / total).round()}%';
      final end = math.min(at + piece, total);
      _Answer? r;
      try {
        r = await _once('PUT', to, headers: {'content-range': 'bytes $at-${end - 1}/$total'}, body: Uint8List.sublistView(bytes, at, end));
      } catch (e) {
        if (!_isNetwork(e)) rethrow;
      }
      if (r != null && (r.status == 200 || r.status == 201)) return ms ? _msItem(r.json) : _gItem(r.json) ?? CloudItem(id: '${r.json['id']}', name: name);
      if (r != null && (r.status == 202 || r.status == 308)) {
        at = _received(ms, r) ?? end;
        troubles = 0;
        continue;
      }
      if (r != null && r.status < 500 && r.status != 429 && r.status != 416) _fail(r);
      // the line dropped or the service hiccuped: ask how far it got and go on from there
      if (++troubles > 4) _offline();
      await Future<void>.delayed(Duration(seconds: troubles));
      try {
        final s = ms ? await _once('GET', to) : await _once('PUT', to, headers: {'content-range': 'bytes */$total'});
        if (!ms && (s.status == 200 || s.status == 201)) return _gItem(s.json) ?? CloudItem(id: '${s.json['id']}', name: name);
        if (ms && s.status == 404 && id != null) return _info(a, id); // it had finished
        at = _received(ms, s) ?? (ms ? at : 0);
      } catch (e) {
        if (!_isNetwork(e)) rethrow;
      }
    }
  }

  static int? _received(bool ms, _Answer r) {
    if (ms) {
      final n = r.json['nextExpectedRanges'];
      return n is List && n.isNotEmpty ? int.tryParse('${n.first}'.split('-').first) : null;
    }
    final m = RegExp(r'-(\d+)$').firstMatch(r.headers.value('range') ?? '');
    return m == null ? null : int.parse(m.group(1)!) + 1;
  }
}
