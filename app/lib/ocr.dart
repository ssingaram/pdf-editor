import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart' as mlkit;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart' as px;
import 'package:shared_preferences/shared_preferences.dart';

import 'state.dart';

class OcrWord {
  OcrWord(this.text, this.box);
  final String text;
  final Rect box;
}

class OcrLine {
  OcrLine(this.text, this.box, this.words);
  final String text;
  final Rect box;
  final List<OcrWord> words;
  OcrLine scaled(double k, [Offset off = Offset.zero]) => OcrLine(text, _sc(box, k, off), [for (final w in words) OcrWord(w.text, _sc(w.box, k, off))]);
  static Rect _sc(Rect r, double k, Offset o) => Rect.fromLTWH(r.left * k + o.dx, r.top * k + o.dy, r.width * k, r.height * k);
}

/// OCR result for a page, in unrotated page points.
class OcrPage {
  OcrPage(this.lines, {this.searchable = true});
  final List<OcrLine> lines;
  bool searchable;
  String get text => lines.map((l) => l.text).join('\n');
}

enum Engine { device, gemini, openai, anthropic }

const prompts = {
  'text': 'This image is a scanned document page. Transcribe ALL of its text exactly as written, including handwriting, in natural reading order with the original line breaks. Do not translate, summarise or correct anything. Output only the transcribed text, with no commentary or code fences.',
  'markdown': 'This image is a scanned document page. Transcribe ALL of its text as Markdown, in reading order: use headings where the page has headings, lists for lists, and reproduce every table as a Markdown table. Do not summarise or correct anything. Output only the Markdown, with no commentary or code fences.',
  'csv': 'This image is a scanned document page. Extract every table on it as CSV (comma-separated; wrap a field in double quotes if it contains a comma, quote or line break). Put a header row first if the table has one. Separate multiple tables with one blank line. If there is no table, output nothing. Output only CSV, with no commentary or code fences.',
  'region': 'This image is a cropped region of a scanned document. Transcribe its text exactly as written, including handwriting, with the original line breaks. Output only the text.',
};

/// API keys and models for the AI engines (stored on this device only).
class AiSettings {
  String geminiKey = '', geminiModel = 'gemini-flash-latest';
  String openaiKey = '', openaiModel = 'gpt-5.5';
  String anthropicKey = '', anthropicModel = 'claude-sonnet-5-5';
  Engine engine = Engine.device;
  String mode = 'text';

  static Future<AiSettings> load() async {
    final p = await SharedPreferences.getInstance();
    final s = AiSettings()
      ..geminiKey = p.getString('ai.gemini.key') ?? ''
      ..geminiModel = p.getString('ai.gemini.model') ?? 'gemini-flash-latest'
      ..openaiKey = p.getString('ai.openai.key') ?? ''
      ..openaiModel = p.getString('ai.openai.model') ?? 'gpt-5.5'
      ..anthropicKey = p.getString('ai.anthropic.key') ?? ''
      ..anthropicModel = p.getString('ai.anthropic.model') ?? 'claude-sonnet-5-5'
      ..mode = p.getString('ai.mode') ?? 'text';
    final e = p.getString('ai.engine');
    s.engine = Engine.values.firstWhere((x) => x.name == e, orElse: () => Engine.device);
    if (!s.available(s.engine)) s.engine = Engine.device;
    return s;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('ai.gemini.key', geminiKey);
    await p.setString('ai.gemini.model', geminiModel);
    await p.setString('ai.openai.key', openaiKey);
    await p.setString('ai.openai.model', openaiModel);
    await p.setString('ai.anthropic.key', anthropicKey);
    await p.setString('ai.anthropic.model', anthropicModel);
    await p.setString('ai.engine', engine.name);
    await p.setString('ai.mode', mode);
  }

  bool available(Engine e) => switch (e) {
        Engine.device => deviceOcrSupported,
        Engine.gemini => geminiKey.isNotEmpty,
        Engine.openai => openaiKey.isNotEmpty,
        Engine.anthropic => anthropicKey.isNotEmpty,
      };

  static String label(Engine e) => switch (e) {
        Engine.device => Platform.isWindows
            ? 'On-device (Windows OCR)'
            : Platform.isMacOS
                ? 'On-device (Apple Vision)'
                : 'On-device (Google ML Kit)',
        Engine.gemini => 'Gemini (API key)',
        Engine.openai => 'ChatGPT / OpenAI (API key)',
        Engine.anthropic => 'Claude API (API key)',
      };
}

bool get deviceOcrSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isWindows || Platform.isMacOS);

/// Renders a page (unrotated) to PNG; returns the bytes and the pixels-per-point scale.
Future<(Uint8List, double)> renderPagePng(EditorState s, PageItem p, {int longSide = 2600}) async {
  final page = await s.sources[p.src].doc.pages[p.index].ensureLoaded();
  final base = s.baseSize(p);
  final k = longSide / (base.width > base.height ? base.width : base.height);
  final w = (base.width * k).round(), h = (base.height * k).round();
  final im = await page.render(width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF, rotationOverride: px.PdfPageRotation.none);
  if (im == null) throw Exception('could not render the page');
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(im.pixels, im.width, im.height, ui.PixelFormat.bgra8888, c.complete);
  final uiImg = await c.future;
  im.dispose();
  final bd = await uiImg.toByteData(format: ui.ImageByteFormat.png);
  uiImg.dispose();
  return (bd!.buffer.asUint8List(), k);
}

/// Crops a PNG to [r] (in pixels) and returns PNG bytes.
Future<Uint8List> cropPng(Uint8List png, Rect r) async {
  final codec = await ui.instantiateImageCodec(png);
  final src = (await codec.getNextFrame()).image;
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  final rr = Rect.fromLTRB(r.left.clamp(0, src.width.toDouble()), r.top.clamp(0, src.height.toDouble()), r.right.clamp(0, src.width.toDouble()), r.bottom.clamp(0, src.height.toDouble()));
  c.drawColor(const Color(0xFFFFFFFF), ui.BlendMode.src);
  c.drawImageRect(src, rr, Rect.fromLTWH(0, 0, rr.width, rr.height), ui.Paint());
  final out = await rec.endRecording().toImage(rr.width.ceil().clamp(1, 20000), rr.height.ceil().clamp(1, 20000));
  final bd = await out.toByteData(format: ui.ImageByteFormat.png);
  src.dispose();
  out.dispose();
  return bd!.buffer.asUint8List();
}

const _channel = MethodChannel('pdf_editor/open');

Future<File> _tempPng(Uint8List png) async {
  final dir = await getTemporaryDirectory();
  final f = File('${dir.path}${Platform.pathSeparator}pdfe_ocr_${DateTime.now().microsecondsSinceEpoch}.png');
  await f.writeAsBytes(png, flush: true);
  return f;
}

/// On-device OCR. Returns lines in image pixel coordinates.
Future<List<OcrLine>> deviceOcr(Uint8List png) async {
  final f = await _tempPng(png);
  try {
    if (Platform.isAndroid || Platform.isIOS) {
      final rec = mlkit.TextRecognizer(script: mlkit.TextRecognitionScript.latin);
      try {
        final res = await rec.processImage(mlkit.InputImage.fromFilePath(f.path));
        return [
          for (final b in res.blocks)
            for (final l in b.lines) OcrLine(l.text, l.boundingBox, [for (final e in l.elements) OcrWord(e.text, e.boundingBox)])
        ];
      } finally {
        await rec.close();
      }
    }
    if (Platform.isMacOS) {
      final res = await _channel.invokeMethod<List<dynamic>>('ocr', {'path': f.path});
      return _fromMaps(res ?? const []);
    }
    if (Platform.isWindows) return await _windowsOcr(f.path);
    throw Exception('On-device OCR is not available on this platform');
  } finally {
    try {
      await f.delete();
    } catch (_) {}
  }
}

List<OcrLine> _fromMaps(List<dynamic> lines) {
  Rect r(Map m) => Rect.fromLTWH((m['x'] as num).toDouble(), (m['y'] as num).toDouble(), (m['w'] as num).toDouble(), (m['h'] as num).toDouble());
  final out = <OcrLine>[];
  for (final l in lines) {
    final m = Map<String, dynamic>.from(l as Map);
    final words = [for (final w in (m['words'] as List? ?? const [])) OcrWord((w as Map)['t'].toString(), r(w))];
    Rect box;
    if (m.containsKey('x')) {
      box = r(m);
    } else if (words.isNotEmpty) {
      box = words.map((w) => w.box).reduce((a, b) => a.expandToInclude(b));
    } else {
      continue;
    }
    out.add(OcrLine(m['t'].toString(), box, words));
  }
  return out;
}

const _psScript = r'''
param([string]$Path)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics,ContentType=WindowsRuntime]
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($op, [Type]$t) { $task = $asTask.MakeGenericMethod($t).Invoke($null, @($op)); $null = $task.Wait(-1); $task.Result }
$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bmp = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -eq $engine) { throw 'No OCR language is installed in Windows' }
$res = Await ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
$lines = New-Object System.Collections.ArrayList
foreach ($l in $res.Lines) {
  $words = New-Object System.Collections.ArrayList
  foreach ($w in $l.Words) { $r = $w.BoundingRect; [void]$words.Add(@{ t = $w.Text; x = $r.X; y = $r.Y; w = $r.Width; h = $r.Height }) }
  [void]$lines.Add(@{ t = $l.Text; words = $words })
}
ConvertTo-Json -InputObject @{ lines = $lines } -Depth 6 -Compress
''';

Future<List<OcrLine>> _windowsOcr(String imagePath) async {
  final dir = await getTemporaryDirectory();
  final script = File('${dir.path}\\pdfe_ocr.ps1');
  await script.writeAsString(_psScript);
  final r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script.path, imagePath],
      stdoutEncoding: utf8, stderrEncoding: utf8);
  if (r.exitCode != 0) throw Exception('Windows OCR failed: ${r.stderr.toString().trim().split('\n').first}');
  final out = r.stdout.toString().trim();
  final j = jsonDecode(out.substring(out.indexOf('{')));
  return _fromMaps((j['lines'] as List?) ?? const []);
}

/// Asks an AI engine to transcribe [png]. Returns plain text / Markdown / CSV.
Future<String> aiOcr(AiSettings ai, Engine e, Uint8List png, String prompt) async {
  final b64 = base64Encode(png);
  http.Response r;
  try {
    switch (e) {
      case Engine.gemini:
        r = await http.post(Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(ai.geminiModel)}:generateContent'),
            headers: {'content-type': 'application/json', 'x-goog-api-key': ai.geminiKey},
            body: jsonEncode({
              'contents': [
                {
                  'parts': [
                    {'text': prompt},
                    {'inline_data': {'mime_type': 'image/png', 'data': b64}}
                  ]
                }
              ]
            }));
        final j = _json(r);
        final parts = ((j['candidates'] as List?)?.firstOrNull?['content']?['parts'] as List?) ?? const [];
        return _strip(parts.map((p) => p['text'] ?? '').join());
      case Engine.openai:
        r = await http.post(Uri.parse('https://api.openai.com/v1/responses'),
            headers: {'content-type': 'application/json', 'authorization': 'Bearer ${ai.openaiKey}'},
            body: jsonEncode({
              'model': ai.openaiModel,
              'input': [
                {
                  'role': 'user',
                  'content': [
                    {'type': 'input_text', 'text': prompt},
                    {'type': 'input_image', 'image_url': 'data:image/png;base64,$b64'}
                  ]
                }
              ]
            }));
        final j = _json(r);
        if (j['output_text'] is String) return _strip(j['output_text']);
        final buf = StringBuffer();
        for (final o in (j['output'] as List? ?? const [])) {
          for (final c in (o['content'] as List? ?? const [])) {
            if (c['type'] == 'output_text') buf.write(c['text']);
          }
        }
        return _strip(buf.toString());
      case Engine.anthropic:
        r = await http.post(Uri.parse('https://api.anthropic.com/v1/messages'),
            headers: {'content-type': 'application/json', 'x-api-key': ai.anthropicKey, 'anthropic-version': '2023-06-01'},
            body: jsonEncode({
              'model': ai.anthropicModel,
              'max_tokens': 8000,
              'messages': [
                {
                  'role': 'user',
                  'content': [
                    {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': b64}},
                    {'type': 'text', 'text': prompt}
                  ]
                }
              ]
            }));
        final j = _json(r);
        return _strip((j['content'] as List? ?? const []).map((c) => c['text'] ?? '').join());
      case Engine.device:
        throw StateError('not an AI engine');
    }
  } on SocketException {
    throw Exception('${AiSettings.label(e)}: no internet connection');
  }
}

Map<String, dynamic> _json(http.Response r) {
  final j = jsonDecode(utf8.decode(r.bodyBytes));
  if (r.statusCode >= 300) {
    final msg = j is Map ? (j['error'] is Map ? j['error']['message'] : j['error'] ?? j['message']) : null;
    throw Exception(msg?.toString() ?? 'HTTP ${r.statusCode}');
  }
  return Map<String, dynamic>.from(j as Map);
}

String _strip(String s) => s.replaceFirst(RegExp(r'^\s*```[a-z]*\n?', caseSensitive: false), '').replaceFirst(RegExp(r'\n?```\s*$'), '').trim();
