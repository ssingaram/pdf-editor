import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'book.dart';

/// Opening and saving files: from the disk, from cloud folders (whose files may
/// still have to be downloaded) and, on Android, through the system picker.

const openChannel = MethodChannel('pdf_editor/open');

bool get isAndroid => !kIsWeb && Platform.isAndroid;

/// What a running download or read is doing ("Downloading… 12 of 48 MB"); null when idle.
final ValueNotifier<String?> fileProgress = ValueNotifier(null);

/// A problem with a file, worded for the person using the app.
class FileProblem implements Exception {
  const FileProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

String _mb(num b) => (b / (1 << 20)).toStringAsFixed(b < 10 << 20 ? 1 : 0);

String progressText(int done, int total) => total > 0 ? 'Downloading… ${_mb(done)} of ${_mb(total)} MB' : 'Downloading… ${_mb(done)} MB';

/// Progress reports from the Android side.
void onTransferProgress(dynamic a) {
  if (a is Map && fileProgress.value != null) fileProgress.value = progressText((a['done'] as num?)?.toInt() ?? 0, (a['total'] as num?)?.toInt() ?? 0);
}

/// Stops the transfer now running (null when it can't be stopped).
VoidCallback? cancelAction;

void cancelTransfer() {
  if (isAndroid) openChannel.invokeMethod<void>('cancelRead').catchError((_) {});
}

class PickedPdf {
  PickedPdf({required this.name, this.path, this.uri, this.bytes});
  final String name;
  final String? path; // a file on this computer (read when it is opened)
  final String? uri; // Android: its address in the app it came from
  final Uint8List? bytes;
}

/// A document the Android side copied into the app's temporary folder.
Future<PickedPdf?> fromAndroid(dynamic m) async {
  if (m is! Map || m['path'] is! String) return null;
  final f = File(m['path'] as String);
  try {
    return PickedPdf(name: (m['name'] ?? 'document.pdf').toString(), uri: m['uri']?.toString(), bytes: await f.readAsBytes());
  } on FileSystemException {
    throw const FileProblem('The file couldn’t be read — there may not be enough free space on this device');
  } finally {
    try {
      await f.delete();
    } catch (_) {}
  }
}

/// Open [uri] in the app it belongs to (Google Drive, OneDrive…), or ask for a
/// document with the system picker when it is null. Null: cancelled.
Future<PickedPdf?> androidOpen([String? uri]) async {
  cancelAction = cancelTransfer;
  fileProgress.value = 'Getting the file…';
  try {
    return await fromAndroid(await openChannel.invokeMethod<Map>(uri == null ? 'openDocument' : 'readUri', {'uri': uri}));
  } on PlatformException catch (e) {
    if (e.code == 'cancelled') return null;
    if (e.code == 'nopicker') rethrow;
    throw FileProblem(e.message ?? 'The file couldn’t be opened');
  } finally {
    cancelAction = null;
    fileProgress.value = null;
  }
}

Future<String?> _usableDir(String? dir) async {
  if (dir == null || kIsWeb) return null;
  try {
    return await Directory(dir).exists().timeout(const Duration(seconds: 3)) ? dir : null;
  } catch (_) {
    return null;
  }
}

/// Ask for a PDF to open. Null: cancelled.
Future<PickedPdf?> pickPdf({String? dir}) async {
  if (isAndroid) {
    try {
      return await androidOpen();
    } on PlatformException {
      // no system picker on this device: use the plug-in below
    } on MissingPluginException {
      // same
    }
  }
  final start = await _usableDir(dir);
  if (!kIsWeb && Platform.isWindows) {
    // The dialog runs on the window's own thread: Explorer add-ons of cloud
    // apps (OneDrive, Google Drive, iCloud, Dropbox) need that to be stable.
    const all = [
      fs.XTypeGroup(label: 'PDF documents and e-books', extensions: openExtensions),
      fs.XTypeGroup(label: 'PDF documents', extensions: ['pdf']),
      fs.XTypeGroup(label: 'E-books', extensions: bookExtensions),
    ];
    fs.XFile? f;
    try {
      f = await fs.openFile(acceptedTypeGroups: all, initialDirectory: start);
    } on PlatformException {
      f = await fs.openFile(acceptedTypeGroups: all);
    }
    return f == null ? null : PickedPdf(name: f.name, path: f.path);
  }
  final f = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: openExtensions, initialDirectory: start);
  if (f == null) return null;
  final path = kIsWeb || isAndroid ? null : f.path;
  return PickedPdf(name: f.name, path: path, bytes: path == null ? await f.readAsBytes() : null);
}

/// Read a file from this computer. In a cloud folder this is what makes the
/// cloud app download it, so it can be slow or fail part-way: big files report
/// progress and a failed read is tried again.
Future<Uint8List> readPdfFile(String path) async {
  for (var attempt = 0;; attempt++) {
    try {
      final f = File(path);
      final size = await f.length();
      if (size == 0) throw const FileProblem('This file is empty, or its cloud app hasn’t downloaded it yet');
      return size < 4 << 20 ? await f.readAsBytes() : await _readBig(f, size);
    } on FileSystemException catch (e) {
      final gone = e is PathNotFoundException;
      if (gone || e is PathAccessException || attempt >= 2) {
        throw FileProblem(gone
            ? 'That file isn’t there any more'
            : e is PathAccessException
                ? 'This device doesn’t allow the app to read that file'
                : 'The file couldn’t be read. If it’s in a cloud folder, check the internet connection and that its cloud app is running, then try again');
      }
      await Future<void>.delayed(Duration(milliseconds: 600 * (attempt + 1)));
    }
  }
}

Future<Uint8List> _readBig(File f, int size) async {
  final out = Uint8List(size), clock = Stopwatch()..start();
  final h = await f.open();
  try {
    var at = 0;
    while (at < size) {
      final n = await h.readInto(out, at, at + (4 << 20) > size ? size : at + (4 << 20));
      if (n <= 0) throw FileSystemException('ended early', f.path);
      at += n;
      if (clock.elapsedMilliseconds > 400 && at < size) fileProgress.value = progressText(at, size);
    }
    return out;
  } finally {
    fileProgress.value = null;
    await h.close();
  }
}

Future<File> _tempWith(Uint8List bytes) async {
  final d = Directory('${(await getTemporaryDirectory()).path}/save');
  await d.create(recursive: true);
  return File('${d.path}/${DateTime.now().microsecondsSinceEpoch}').writeAsBytes(bytes, flush: true);
}

/// Android: write [bytes] back to the document at [uri].
Future<bool> androidSave(String uri, Uint8List bytes) async {
  final f = await _tempWith(bytes);
  try {
    return await openChannel.invokeMethod<bool>('saveToUri', {'uri': uri, 'path': f.path}) == true;
  } finally {
    try {
      await f.delete();
    } catch (_) {}
  }
}

/// Ask where to save [bytes] and write them there. Null: cancelled.
Future<Uri?> saveAs({String? dialogTitle, required String fileName, required Uint8List bytes, required String mimeType, String? dir}) async {
  if (isAndroid) {
    // handed over as a file: large documents don't fit through the channel
    final f = await _tempWith(bytes);
    try {
      final m = await openChannel.invokeMethod<Map>('createDocument', {'name': fileName, 'path': f.path, 'mime': mimeType});
      return m == null ? null : Uri.parse(m['uri'] as String);
    } on PlatformException catch (e) {
      if (e.code != 'nopicker') throw FileProblem(e.message ?? 'The file couldn’t be saved');
    } on MissingPluginException {
      // use the plug-in below
    } finally {
      try {
        await f.delete();
      } catch (_) {}
    }
  }
  final start = await _usableDir(dir);
  if (!kIsWeb && Platform.isWindows) {
    final dot = fileName.lastIndexOf('.'), ext = dot < 0 ? '' : fileName.substring(dot + 1);
    final types = [if (ext.isNotEmpty) fs.XTypeGroup(label: ext.toUpperCase(), extensions: [ext])];
    fs.FileSaveLocation? to;
    try {
      to = await fs.getSaveLocation(acceptedTypeGroups: types, initialDirectory: start, suggestedName: fileName);
    } on PlatformException {
      to = await fs.getSaveLocation(acceptedTypeGroups: types, suggestedName: fileName);
    }
    if (to == null) return null;
    var path = to.path;
    if (ext.isNotEmpty && !path.toLowerCase().endsWith('.${ext.toLowerCase()}')) {
      // the dialog only asked about replacing the name as typed
      final base = path;
      path = '$base.$ext';
      for (var i = 2; await File(path).exists(); i++) {
        path = '$base ($i).$ext';
      }
    }
    await writeFile(path, bytes);
    return Uri.file(path);
  }
  final uri = await FilePicker.saveFile(dialogTitle: dialogTitle, fileName: fileName, bytes: bytes, mimeType: mimeType, initialDirectory: start);
  if (uri != null && uri.scheme == 'file') {
    final f = File(uri.toFilePath());
    if (!await f.exists() || await f.length() == 0) await writeFile(f.path, bytes);
  }
  return uri;
}

/// Write a file, with a clear message if its disk or cloud folder refuses.
Future<void> writeFile(String path, Uint8List bytes) async {
  try {
    await File(path).writeAsBytes(bytes, flush: true);
  } on FileSystemException {
    throw const FileProblem('The file couldn’t be saved there. It may be open in another program, or its cloud app may be busy — try again, or save a copy');
  }
}
