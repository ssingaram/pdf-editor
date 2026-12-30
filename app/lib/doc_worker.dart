import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'fonts.dart';
import 'state.dart';

/// Reads a large PDF's structure (form fields, text, pictures, fonts) away from
/// the screen's thread, so the app stays responsive. The document is parsed once
/// and kept there until it is closed.
class DocWorker {
  DocWorker(Uint8List bytes) {
    _in.listen(_onMessage);
    Isolate.spawn(_main, (_in.sendPort, bytes), onError: _in.sendPort, onExit: _in.sendPort, debugName: 'pdf-reader').then((i) {
      _isolate = i;
      if (_closed) i.kill(priority: Isolate.immediate);
    }, onError: (_) => close());
  }

  final ReceivePort _in = ReceivePort();
  final Completer<SendPort?> _port = Completer();
  final Map<int, Completer<Object?>> _jobs = {};
  Isolate? _isolate;
  int _id = 0;
  bool _closed = false;

  void _onMessage(dynamic m) {
    if (m is SendPort) {
      if (!_port.isCompleted) _port.complete(m);
    } else if (m is (int, Object?)) {
      _jobs.remove(m.$1)?.complete(m.$2);
    } else {
      close(); // it stopped (e.g. out of memory): the document stays viewable
    }
  }

  /// The answer, or null if it couldn't be worked out.
  Future<Object?> ask(String op, [int page = -1]) async {
    if (_closed) return null;
    final id = _id++, c = Completer<Object?>();
    _jobs[id] = c;
    (await _port.future)?.send((id, op, page));
    return c.future;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _in.close();
    if (!_port.isCompleted) _port.complete(null);
    for (final c in _jobs.values) {
      c.complete(null);
    }
    _jobs.clear();
  }

  static void _main((SendPort, Uint8List) start) {
    final (out, bytes) = start;
    final inbox = ReceivePort();
    PdfFontExtractor.keepParsed = true;
    sf.PdfDocument? doc;
    sf.PdfDocument open() => doc ??= sf.PdfDocument(inputBytes: bytes);
    inbox.listen((dynamic m) {
      final (id, op, page) = m as (int, String, int);
      Object? r;
      try {
        switch (op) {
          case 'fields':
            r = PdfFontExtractor.mayHaveForm(bytes) ? EditorState.fieldsOf(open()) : <FieldInfo>[];
          case 'lines':
            final ex = sf.PdfTextExtractor(open()).extractTextLines(startPageIndex: page, endPageIndex: page);
            final edges = PdfImageFinder.findEdges(bytes, only: page)[page];
            r = splitAtBorders(buildLines(ex), edges ?? const []);
          case 'edges':
            r = PdfImageFinder.findEdges(bytes, only: page)[page] ?? <List<double>>[];
          case 'images':
            r = PdfImageFinder.findAll(bytes, only: page)[page] ?? <List<double>>[];
          case 'fonts':
            r = PdfFontExtractor.collect(bytes);
        }
      } catch (_) {
        r = null;
      }
      out.send((id, r));
    });
    out.send(inbox.sendPort);
  }
}
