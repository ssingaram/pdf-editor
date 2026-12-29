import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'cloud_accounts.dart';

/// A cloud storage service whose files this device can reach: on computers the
/// folder its sync app keeps (OneDrive, Google Drive for desktop, iCloud Drive,
/// Dropbox, Box); on Android, through the system document picker.
class CloudPlace {
  const CloudPlace(this.provider, this.path, {this.account = ''});
  final CloudProvider provider;
  final String path;
  final String account; // e.g. the e-mail or "Personal" / company name, when several

  String get label => account.isEmpty ? provider.label : '${provider.label} ($account)';
}

enum CloudProvider {
  onedrive('OneDrive', Icons.cloud_outlined, Color(0xFF0364B8)),
  googleDrive('Google Drive', Icons.add_to_drive, Color(0xFF1FA463)),
  icloud('iCloud Drive', Icons.cloud_queue, Color(0xFF3693F3)),
  dropbox('Dropbox', Icons.inventory_2_outlined, Color(0xFF0061FE)),
  box('Box', Icons.cloud_circle_outlined, Color(0xFF0061D5)),
  other('Cloud', Icons.cloud_outlined, Color(0xFF607D8B));

  const CloudProvider(this.label, this.icon, this.color);
  final String label;
  final IconData icon;
  final Color color;
}

class Cloud {
  static List<CloudPlace>? _cache;

  /// Cloud folders on this computer (empty on Android/web, where the system picker is used).
  static List<CloudPlace> places({bool refresh = false}) {
    if (kIsWeb || Platform.isAndroid || Platform.isIOS) return const [];
    if (refresh) {
      _cache = _find();
    } else if (_cache == null) {
      warm();
    }
    return _cache ?? const [];
  }

  /// Changes when the cloud folders have been found.
  static final ValueNotifier<int> found = ValueNotifier(0);
  static bool _looking = false;

  /// Look for the cloud folders without holding up the app: a disconnected
  /// drive or a busy cloud app can take many seconds to answer.
  static Future<void> warm() async {
    if (_looking || kIsWeb || Platform.isAndroid || Platform.isIOS) return;
    _looking = true;
    try {
      final r = await compute(_findPlain, 0);
      _cache = [for (final (i, path, acc) in r) CloudPlace(CloudProvider.values[i], path, account: acc)];
      found.value++;
    } catch (e) {
      debugPrint('cloud folders: $e');
    } finally {
      _looking = false;
    }
  }

  static List<(int, String, String)> _findPlain(int _) => [for (final p in _find()) (p.provider.index, p.path, p.account)];

  static List<CloudPlace> _find() {
    final out = <CloudPlace>[];
    final seen = <String>{};
    void add(CloudProvider p, String? path, {String account = ''}) {
      if (path == null || path.isEmpty) return;
      try {
        final d = Directory(path);
        if (!d.existsSync()) return;
        final key = d.absolute.path.toLowerCase();
        if (!seen.add(key)) return;
        out.add(CloudPlace(p, d.absolute.path, account: account));
      } catch (_) {}
    }

    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
    final sep = Platform.pathSeparator;
    String j(List<String> parts) => parts.join(sep);
    try {
      if (Platform.isWindows) {
        add(CloudProvider.onedrive, env['OneDriveConsumer'], account: 'Personal');
        final com = env['OneDriveCommercial'];
        add(CloudProvider.onedrive, com, account: com == null ? '' : com.split(RegExp(r' - ')).skip(1).join(' - '));
        add(CloudProvider.onedrive, env['OneDrive']);
        for (final e in _list(home)) {
          final n = e.split(sep).last;
          if (n.startsWith('OneDrive')) add(CloudProvider.onedrive, e, account: n.contains(' - ') ? n.split(' - ').skip(1).join(' - ') : '');
        }
        // Google Drive for desktop shows up as a drive letter with "My Drive" in it
        for (var c = 'D'.codeUnitAt(0); c <= 'Z'.codeUnitAt(0); c++) {
          final root = '${String.fromCharCode(c)}:\\';
          add(CloudProvider.googleDrive, '${root}My Drive');
        }
        add(CloudProvider.googleDrive, j([home, 'Google Drive']));
        add(CloudProvider.googleDrive, j([home, 'My Drive']));
        add(CloudProvider.icloud, j([home, 'iCloudDrive']));
        add(CloudProvider.icloud, j([home, 'iCloud Drive']));
        for (final base in [env['APPDATA'], env['LOCALAPPDATA']]) {
          if (base != null) _dropboxInfo(j([base, 'Dropbox', 'info.json'])).forEach((acc, p) => add(CloudProvider.dropbox, p, account: acc));
        }
        add(CloudProvider.dropbox, j([home, 'Dropbox']));
        add(CloudProvider.box, j([home, 'Box']));
      } else if (Platform.isMacOS) {
        add(CloudProvider.icloud, j([home, 'Library', 'Mobile Documents', 'com~apple~CloudDocs']));
        for (final e in _list(j([home, 'Library', 'CloudStorage']))) {
          final n = e.split(sep).last;
          if (n.startsWith('OneDrive')) {
            add(CloudProvider.onedrive, e, account: n.replaceFirst(RegExp(r'^OneDrive-?'), ''));
          } else if (n.startsWith('GoogleDrive')) {
            final acc = n.replaceFirst(RegExp(r'^GoogleDrive-?'), '');
            final my = _list(e).where((x) => RegExp(r'My Drive|Meine Ablage|Mon Drive', caseSensitive: false).hasMatch(x.split(sep).last)).firstOrNull;
            add(CloudProvider.googleDrive, my ?? e, account: acc);
          } else if (n.startsWith('Dropbox')) {
            add(CloudProvider.dropbox, e, account: n.replaceFirst(RegExp(r'^Dropbox-?'), ''));
          } else if (n.startsWith('Box')) {
            add(CloudProvider.box, e);
          }
        }
        _dropboxInfo(j([home, '.dropbox', 'info.json'])).forEach((acc, p) => add(CloudProvider.dropbox, p, account: acc));
        add(CloudProvider.dropbox, j([home, 'Dropbox']));
      } else {
        // Linux: folders kept by sync tools (onedrive, rclone, Insync, Dropbox)
        add(CloudProvider.onedrive, j([home, 'OneDrive']));
        add(CloudProvider.googleDrive, j([home, 'GoogleDrive']));
        add(CloudProvider.googleDrive, j([home, 'Google Drive']));
        for (final e in _list(j([home, 'Insync']))) {
          add(CloudProvider.googleDrive, j([e, 'My Drive']), account: e.split(sep).last);
        }
        _dropboxInfo(j([home, '.dropbox', 'info.json'])).forEach((acc, p) => add(CloudProvider.dropbox, p, account: acc));
        add(CloudProvider.dropbox, j([home, 'Dropbox']));
      }
    } catch (e) {
      debugPrint('cloud folders: $e');
    }
    return out;
  }

  static List<String> _list(String dir) {
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return const [];
      return [for (final e in d.listSync(followLinks: false)) if (e is Directory || e is Link) e.path];
    } catch (_) {
      return const [];
    }
  }

  /// Dropbox writes where its folders are: {"personal": {"path": ...}, "business": {...}}.
  static Map<String, String> _dropboxInfo(String file) {
    try {
      final f = File(file);
      if (!f.existsSync()) return const {};
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      return {
        for (final e in j.entries)
          if (e.value is Map && (e.value as Map)['path'] is String) (e.key == 'personal' ? 'Personal' : e.key[0].toUpperCase() + e.key.substring(1)): (e.value as Map)['path'] as String
      };
    } catch (_) {
      return const {};
    }
  }

  /// The cloud service a file on this device belongs to (by its path or Android content address).
  static CloudPlace? placeOf({String? path, String? uri}) {
    if (path != null) {
      final lp = path.toLowerCase();
      for (final p in places()) {
        final root = p.path.toLowerCase();
        if (lp == root || lp.startsWith(root.endsWith(Platform.pathSeparator) ? root : '$root${Platform.pathSeparator}')) return p;
      }
      return null;
    }
    if (CloudAccounts.isCloud(uri)) return CloudAccounts.instance.placeOf(uri!);
    if (uri != null) {
      final a = Uri.tryParse(uri)?.authority.toLowerCase() ?? '';
      if (a.contains('com.google.android.apps.docs')) return const CloudPlace(CloudProvider.googleDrive, '');
      if (a.contains('skydrive') || a.contains('onedrive')) return const CloudPlace(CloudProvider.onedrive, '');
      if (a.contains('dropbox')) return const CloudPlace(CloudProvider.dropbox, '');
      if (a.contains('box.android') || a.startsWith('com.box')) return const CloudPlace(CloudProvider.box, '');
      if (a.contains('nextcloud') || a.contains('owncloud') || a.contains('mega') || a.contains('pcloud')) return const CloudPlace(CloudProvider.other, '');
    }
    return null;
  }

  /// Help for adding a service that isn't on this device yet.
  static String setupHelp() {
    if (!kIsWeb && Platform.isAndroid) {
      return 'Connect OneDrive or Google Drive to browse them here.\n\nOther services: install their app and sign in; they then appear in the menu (☰) of the phone’s file picker.';
    }
    if (!kIsWeb && Platform.isMacOS) {
      return 'Connect OneDrive or Google Drive to browse them here; nothing else needs installing.\n\nYou can also use folders kept by sync apps. iCloud Drive: turn on in System Settings › Apple ID › iCloud. OneDrive, Google Drive and Dropbox: install their Mac apps and sign in. They then appear here.';
    }
    if (!kIsWeb && Platform.isWindows) {
      return 'Connect OneDrive or Google Drive to browse them here; nothing else needs installing.\n\nYou can also use folders kept by sync apps. OneDrive comes with Windows (sign in from the cloud icon in the taskbar). For Google Drive install “Google Drive for desktop”, for iCloud install “iCloud for Windows” from the Microsoft Store, for Dropbox its app. They then appear here.';
    }
    return 'Sync a cloud service to a folder (e.g. with the onedrive client, rclone or Insync) in your home folder: ~/OneDrive, ~/GoogleDrive, ~/Dropbox.';
  }
}

/// A small coloured badge naming the cloud service.
class CloudBadge extends StatelessWidget {
  const CloudBadge(this.place, {super.key, this.compact = false});
  final CloudPlace place;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = place.provider.color;
    return Tooltip(
      message: 'In ${place.label}${place.path.isEmpty ? '' : '\n${place.path}'} — saving updates it there',
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 6, vertical: 1),
        decoration: BoxDecoration(color: c.withValues(alpha: .12), borderRadius: BorderRadius.circular(10)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(place.provider.icon, size: 13, color: c),
          if (!compact) ...[const SizedBox(width: 3), Text(place.provider.label, style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w600))],
        ]),
      ),
    );
  }
}
