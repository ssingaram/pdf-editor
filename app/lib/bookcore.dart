import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'files.dart';

/// The app's own small library (native/bookcore, in Rust) for DjVu, comics
/// packed as RAR or 7z, and DRM-free KFX. Call it away from the screen's thread.
enum CoreKind { djvu, rar, sevenZip, kfx }

typedef _ReadC = Int32 Function(Int32, Pointer<Uint8>, Size, Pointer<Pointer<Uint8>>, Pointer<Size>);
typedef _Read = int Function(int, Pointer<Uint8>, int, Pointer<Pointer<Uint8>>, Pointer<Size>);
typedef _FreeC = Void Function(Pointer<Uint8>, Size);
typedef _Free = void Function(Pointer<Uint8>, int);

DynamicLibrary _open() {
  final own = Platform.environment['BOOKCORE_LIB']; // tests
  if (own != null && !Platform.isAndroid) return DynamicLibrary.open(own);
  final here = File(Platform.resolvedExecutable).parent.path;
  if (Platform.isWindows) return DynamicLibrary.open('$here\\bookcore.dll');
  if (Platform.isMacOS) return DynamicLibrary.open('$here/../Frameworks/libbookcore.dylib');
  if (Platform.isAndroid) return DynamicLibrary.open('libbookcore.so');
  return DynamicLibrary.open('$here/lib/libbookcore.so');
}

/// DjVu gives a PDF; the others a list of files (see [coreFiles]).
Uint8List coreRead(CoreKind kind, Uint8List bytes) {
  final DynamicLibrary lib;
  try {
    lib = _open();
  } on ArgumentError {
    throw const FileProblem('The part of the app that reads this format is missing. Install the app again');
  }
  final read = lib.lookupFunction<_ReadC, _Read>('bookcore_read'), free = lib.lookupFunction<_FreeC, _Free>('bookcore_free');
  final data = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length), out = malloc<Pointer<Uint8>>(), len = malloc<Size>();
  try {
    data.asTypedList(bytes.length).setAll(0, bytes);
    final code = read(kind.index + 1, data, bytes.length, out, len);
    final got = Uint8List.fromList(out.value.asTypedList(len.value));
    free(out.value, len.value);
    if (code == 0) return got;
    final why = utf8.decode(got, allowMalformed: true);
    final locked = why.startsWith('locked');
    throw FileProblem(switch (kind) {
      CoreKind.kfx when locked =>
        'This Kindle book is copy-protected (DRM). It only opens in the Kindle app. If Amazon offers it as EPUB or PDF under “Manage Your Content and Devices”, that copy opens here',
      _ when locked => 'This comic is locked with a password. Unpack it with its password first',
      _ => 'This file is damaged and can’t be opened',
    });
  } finally {
    malloc.free(data);
    malloc.free(out);
    malloc.free(len);
  }
}

/// The files in a list from [coreRead], in its order.
Map<String, Uint8List> coreFiles(Uint8List b) {
  final d = ByteData.sublistView(b), out = <String, Uint8List>{};
  for (var i = 0; i + 4 <= b.length;) {
    final n = d.getUint32(i, Endian.little), name = utf8.decode(Uint8List.sublistView(b, i + 4, i + 4 + n), allowMalformed: true);
    i += 4 + n;
    final len = d.getUint32(i, Endian.little);
    out[name] = Uint8List.sublistView(b, i + 4, i + 4 + len);
    i += 4 + len;
  }
  return out;
}
