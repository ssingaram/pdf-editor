import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/cloud.dart';
import 'package:pdf_editor/cloud_accounts.dart';
import 'package:pdf_editor/cloud_ui.dart';
import 'package:pdf_editor/files.dart';
import 'package:pdf_editor/home.dart';
import 'package:pdf_editor/page_view.dart';
import 'package:pdf_editor/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stands in for Microsoft and Google: checks requests the way they do.
class FakeCloud {
  late HttpServer server;
  String get base => 'http://127.0.0.1:${server.port}';
  final Map<String, Uint8List> files = {};
  final Map<String, int> revs = {};
  final List<String> log = [];
  String challenge = '', token = 'T1', refresh = 'R1';
  bool refreshDead = false, deny = false;
  int dropPieces = 0; // answer this many upload pieces with 503
  BytesBuilder _up = BytesBuilder();
  String _upId = '';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_serve);
    CloudHosts.msLogin = '$base/ms';
    CloudHosts.graph = '$base/graph';
    CloudHosts.googleAuth = '$base/gauth';
    CloudHosts.googleToken = '$base/gtoken';
    CloudHosts.googleApi = '$base/gapi';
  }

  Map<String, dynamic> _ms(String id) => {'id': id, 'name': '$id.pdf', 'size': files[id]!.length, 'file': {}, 'cTag': 'c${revs[id]}', 'lastModifiedDateTime': '2026-12-01T10:00:00Z'};
  Map<String, dynamic> _g(String id) => {'id': id, 'name': '$id.pdf', 'mimeType': 'application/pdf', 'size': '${files[id]!.length}', 'headRevisionId': 'h${revs[id]}', 'modifiedTime': '2026-12-01T10:00:00Z'};

  Future<void> _serve(HttpRequest r) async {
    final body = await r.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d)).then((b) => b.takeBytes());
    final p = r.uri.path, q = r.uri.queryParameters, res = r.response;
    log.add('${r.method} ${r.uri}');
    void json(Object o, [int status = 200]) {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(o));
    }

    if (p == '/ms/authorize' || p == '/gauth') {
      challenge = q['code_challenge']!;
      final back = Uri.parse(q['redirect_uri']!);
      expect(back.host, p == '/gauth' ? '127.0.0.1' : 'localhost');
      res.statusCode = 302;
      res.headers.set('location', back.replace(path: '/', queryParameters: {if (deny) 'error': 'access_denied' else 'code': 'CODE', 'state': q['state']!}).toString());
    } else if (p.endsWith('/token')) {
      final f = Uri.splitQueryString(utf8.decode(body));
      if (p.startsWith('/gtoken') && f['client_secret'] != 'gsecret') {
        json({'error': 'invalid_client'}, 401);
      } else if (f['grant_type'] == 'authorization_code') {
        expect(base64Url.encode(sha256.convert(ascii.encode(f['code_verifier']!)).bytes).replaceAll('=', ''), challenge, reason: 'PKCE');
        json({'access_token': token, 'refresh_token': refresh, 'expires_in': 3600, 'scope': p.startsWith('/gtoken') ? 'https://www.googleapis.com/auth/drive' : 'Files.ReadWrite'});
      } else if (refreshDead || f['refresh_token'] != refresh) {
        json({'error': 'invalid_grant'}, 400);
      } else {
        json({'access_token': token, 'expires_in': 3600});
      }
    } else if (p.startsWith('/once/')) {
      expect(r.headers.value('authorization'), isNull, reason: 'the token stays with Microsoft Graph');
      res.add(files[Uri.decodeComponent(p.substring(6))]!);
    } else if (p == '/session') {
      expect(r.headers.value('authorization'), isNull);
      final range = r.headers.value('content-range') ?? '';
      final google = q['g'] == '1';
      void state() {
        if (google) {
          res.statusCode = 308;
          if (_up.length > 0) res.headers.set('range', 'bytes=0-${_up.length - 1}');
        } else {
          json({'nextExpectedRanges': ['${_up.length}-']}, r.method == 'GET' ? 200 : 202);
        }
      }

      if (r.method == 'GET' || range.startsWith('bytes */')) {
        state();
      } else if (dropPieces > 0) {
        dropPieces--;
        res.statusCode = 503;
      } else {
        final m = RegExp(r'bytes (\d+)-(\d+)/(\d+)').firstMatch(range)!;
        expect(int.parse(m[1]!), _up.length, reason: 'pieces arrive in order');
        _up.add(body);
        if (_up.length == int.parse(m[3]!)) {
          files[_upId] = _up.takeBytes();
          revs[_upId] = (revs[_upId] ?? 0) + 1;
          json(google ? _g(_upId) : _ms(_upId), 201);
        } else {
          state();
        }
      }
    } else if (r.headers.value('authorization') != 'Bearer $token') {
      json({'error': {'code': 'InvalidAuthenticationToken', 'message': 'expired'}}, 401);
    } else if (p == '/graph/me') {
      json({'id': 'ms-user', 'userPrincipalName': 'me@hotmail.com'});
    } else if (p == '/graph/me/drive/root/children') {
      json(q['page'] == '2'
          ? {'value': [_ms('AB!2')]}
          : {
              'value': [
                {'id': 'F!1', 'name': 'Work', 'folder': {}},
                {'id': 'x', 'name': 'photo.jpg', 'file': {}, 'size': 5},
                _ms('AB!1')
              ],
              '@odata.nextLink': '$base/graph/me/drive/root/children?page=2'
            });
    } else if (p == '/graph/me/drive/items/F!1/children') {
      json({'value': <Object>[]});
    } else if (p.endsWith('/createUploadSession')) {
      final conflict = (jsonDecode(utf8.decode(body))['item'] as Map)['@microsoft.graph.conflictBehavior'];
      final named = RegExp(r':/(.+)\.pdf:/').firstMatch(Uri.decodeComponent(p));
      _upId = named != null ? named[1]! : Uri.decodeComponent(p.split('/')[5]);
      expect(conflict, named != null ? 'fail' : 'replace');
      _up = BytesBuilder();
      json({'uploadUrl': '$base/session'});
    } else if (p.startsWith('/graph/me/drive/items/')) {
      final id = Uri.decodeComponent(p.split('/')[5]);
      if (!files.containsKey(id)) {
        json({'error': {'code': 'itemNotFound'}}, 404);
      } else if (p.endsWith('/content')) {
        res.statusCode = 302;
        res.headers.set('location', '$base/once/$id');
      } else {
        json(_ms(id));
      }
    } else if (p == '/gapi/drive/v3/about') {
      json({'user': {'permissionId': 'g-user', 'emailAddress': 'me@gmail.com'}});
    } else if (p == '/gapi/drive/v3/files') {
      json({
        'files': [
          {'id': 'gf', 'name': 'Folder', 'mimeType': 'application/vnd.google-apps.folder'},
          {'id': 'cut', 'name': 'Link', 'mimeType': 'application/vnd.google-apps.shortcut', 'shortcutDetails': {'targetId': 'gdoc', 'targetMimeType': 'application/pdf'}},
          {'id': 'bin', 'name': 'a.bin', 'mimeType': 'application/octet-stream'},
          _g('gdoc')
        ]
      });
    } else if (p.startsWith('/gapi/upload/drive/v3/files')) {
      _upId = r.method == 'PATCH' ? p.split('/').last : '${(jsonDecode(utf8.decode(body)) as Map)['name']}'.replaceAll('.pdf', '');
      _up = BytesBuilder();
      res.headers.set('location', '$base/session?g=1');
    } else if (p.startsWith('/gapi/drive/v3/files/')) {
      final id = p.split('/').last;
      q['alt'] == 'media' ? res.add(files[id]!) : json(_g(id));
    } else {
      res.statusCode = 400;
    }
    await res.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final cloud = FakeCloud();
  final acc = CloudAccounts.instance;
  late Uint8List sample;

  /// What the person's browser does.
  Future<bool> browser(Uri u) async {
    unawaited(() async {
      final c = HttpClient();
      final a = await (await c.getUrl(u)..followRedirects = false).close();
      final b = await (await c.getUrl(Uri.parse(a.headers.value('location')!))).close();
      cloud.log.add('PAGE ${await utf8.decodeStream(b)}');
      c.close();
    }());
    return true;
  }

  setUpAll(() async {
    HttpOverrides.global = null; // real connections, to the server above only
    SharedPreferences.setMockInitialValues({'cloud.onedrive.id': 'ms-app', 'cloud.gdrive.id': 'g-app', 'cloud.gdrive.secret': 'gsecret'});
    FlutterSecureStorage.setMockInitialValues({});
    sample = File('test_unit/fixtures/chrome.pdf').readAsBytesSync();
    await cloud.start();
    CloudAccounts.openBrowser = browser;
  });
  setUp(() {
    cloud
      ..files.addAll({'AB!1': sample, 'AB!2': sample, 'gdoc': sample})
      ..revs.addAll({'AB!1': 1, 'AB!2': 1, 'gdoc': 1})
      ..refreshDead = false
      ..deny = false
      ..dropPieces = 0;
  });
  tearDownAll(() => cloud.server.close(force: true));

  Future<CloudAccount> signIn(CloudKind k) => acc.signIn(k, cancel: Completer<void>().future);

  test('sign in to both services; accounts are kept in the protected store', () async {
    final o = await signIn(CloudKind.onedrive), g = await signIn(CloudKind.gdrive);
    expect((o.id, o.email, g.id, g.email), ('ms-user', 'me@hotmail.com', 'g-user', 'me@gmail.com'));
    await signIn(CloudKind.gdrive);
    expect(acc.accounts, hasLength(2), reason: 'signing in again replaces the account');
    final kept = (await const FlutterSecureStorage().read(key: 'cloudAccounts'))!;
    expect(kept, contains('R1'));
    expect((await SharedPreferences.getInstance()).getKeys().where((k) => k.contains('ccount')), isEmpty);
    expect(cloud.log.where((l) => l.contains('signed in')), isNotEmpty);
  });

  test('declining on the page, and cancelling in the app', () async {
    cloud.deny = true;
    await expectLater(signIn(CloudKind.onedrive), throwsA(isA<CloudCancelled>()));
    CloudAccounts.openBrowser = (_) async => true; // nobody signs in
    await expectLater(acc.signIn(CloudKind.gdrive, cancel: Future<void>.delayed(const Duration(milliseconds: 50))), throwsA(isA<CloudCancelled>()));
    CloudAccounts.openBrowser = browser;
  });

  test('OneDrive: list, open, save back in pieces over a bad line, conflict, new file', () async {
    final a = acc.accounts.firstWhere((x) => x.kind == CloudKind.onedrive);
    expect([for (final i in await acc.list(a)) i.name], ['Work', 'AB!1.pdf', 'AB!2.pdf'], reason: 'folders first, both result pages, only PDFs');
    expect(await acc.list(a, folder: 'F!1'), isEmpty);
    final uri = CloudAccounts.uriOf(a, 'AB!1');
    final f = await acc.open(uri);
    expect((f.name, f.bytes!.length), ('AB!1.pdf', sample.length));
    expect(Cloud.placeOf(uri: uri)?.label, 'OneDrive (me@hotmail.com)');
    final rev = acc.revOf(uri);
    final big = Uint8List(23 * 1024 * 1024)..[22000000] = 9;
    cloud.dropPieces = 1;
    await acc.save(uri, big, rev: rev);
    expect(cloud.files['AB!1']!.length, big.length);
    expect(cloud.files['AB!1']![22000000], 9);
    expect(acc.revOf(uri), 'c2');
    await expectLater(acc.save(uri, sample, rev: rev), throwsA(isA<CloudConflict>()));
    expect(cloud.files['AB!1']!.length, big.length, reason: 'left alone');
    final made = await acc.create(a, 'F!1', 'My report.pdf', sample);
    expect(cloud.files['My report'], sample);
    expect((await acc.open(made)).name, 'My report.pdf');
    expect(fileProgress.value, isNull);
    await expectLater(acc.open(CloudAccounts.uriOf(a, 'gone')), throwsA(isA<FileProblem>().having((e) => e.message, 'm', contains('isn’t in the cloud'))));
  });

  test('Google Drive: list with shortcuts, open, save back in pieces, new file', () async {
    final a = acc.accounts.firstWhere((x) => x.kind == CloudKind.gdrive);
    expect([for (final i in await acc.list(a)) (i.name, i.id)], [('Folder', 'gf'), ('gdoc.pdf', 'gdoc'), ('Link', 'gdoc')]);
    await acc.list(a, search: "Suresh's");
    expect(Uri.decodeQueryComponent(cloud.log.last), contains(r"name contains 'Suresh\'s'"));
    final uri = CloudAccounts.uriOf(a, 'gdoc');
    expect((await acc.open(uri)).bytes, sample);
    final big = Uint8List(21 * 1024 * 1024)..[20999999] = 4;
    cloud.dropPieces = 2;
    await acc.save(uri, big, rev: acc.revOf(uri));
    expect((cloud.files['gdoc']!.length, cloud.files['gdoc']![20999999]), (big.length, 4));
    await acc.create(a, null, 'New.pdf', sample);
    expect(cloud.files['New'], sample);
  });

  test('access that ran out is renewed; an ended sign-in is asked for again', () async {
    final a = acc.accounts.firstWhere((x) => x.kind == CloudKind.onedrive);
    cloud.token = 'T2';
    expect(await acc.list(a), isNotEmpty);
    cloud
      ..token = 'T3'
      ..refreshDead = true;
    await expectLater(acc.list(a), throwsA(isA<CloudSignInNeeded>()));
    expect(a.refresh, isEmpty);
    cloud.refreshDead = false;
    await signIn(CloudKind.onedrive);
    expect(await acc.list(acc.accounts.firstWhere((x) => x.kind == CloudKind.onedrive)), isNotEmpty);
  });

  testWidgets('in the app: browse, open, save back; a change made elsewhere is noticed', (tester) async {
    PageRenderer.reset();
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    final s = EditorState();
    await tester.pumpWidget(MaterialApp(home: Home(s: s)));
    Future<void> until(bool Function() done, String what) async {
      for (var i = 0; i < 80 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue, reason: what);
    }

    await tester.tap(find.byTooltip('Cloud storage: open from or save to OneDrive, Google Drive, iCloud Drive, Dropbox…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Open from OneDrive (me@hotmail.com)'));
    await until(() => find.byType(CloudBrowser).evaluate().isNotEmpty && find.text('AB!2.pdf').evaluate().isNotEmpty, 'the files are listed');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('AB!2.pdf'));
    await until(() => s.hasDoc, 'the document opens');
    expect(s.sources.first.cloudRev, 'c1');
    await until(() => find.byType(CloudBrowser).evaluate().isEmpty, 'the browser closed');
    s.pages.first.rot = 1;
    await tester.tap(find.byTooltip('Save (Ctrl+S)').evaluate().isNotEmpty ? find.byTooltip('Save (Ctrl+S)') : find.text('Save').first);
    await until(() => cloud.revs['AB!2'] == 2, 'saved back');
    await until(() => s.sources.first.cloudRev == 'c2', 'its new state is remembered');
    expect(cloud.files['AB!2'], isNot(sample));
    cloud.revs['AB!2'] = 7; // someone else saves
    await until(() => find.text('Saving…').evaluate().isEmpty, 'idle');
    await tester.tap(find.byTooltip('Save (Ctrl+S)').evaluate().isNotEmpty ? find.byTooltip('Save (Ctrl+S)') : find.text('Save').first);
    await until(() => find.text('Changed in the cloud').evaluate().isNotEmpty, 'the change is noticed');
    expect(cloud.revs['AB!2'], 7);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Replace'));
    await until(() => cloud.revs['AB!2'] == 8, 'replaced on request');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => s.clear());
  });

  test('disconnecting forgets the account', () async {
    for (final a in [...acc.accounts]) {
      await acc.remove(a);
    }
    expect(acc.accounts, isEmpty);
    expect(await const FlutterSecureStorage().read(key: 'cloudAccounts'), '[]');
    await expectLater(acc.open('pdfcloud://onedrive/ms-user/AB!1'), throwsA(isA<FileProblem>()));
  });
}
