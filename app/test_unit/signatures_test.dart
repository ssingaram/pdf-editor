import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_editor/signatures.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('saved signatures: add, default, initials, old ones brought over', () async {
    SharedPreferences.setMockInitialValues({'signatures': [base64Encode(img.encodePng(img.Image(width: 4, height: 4)))]});
    final first = await SignatureStore.load();
    expect(first, hasLength(1));
    final a = await SignatureStore.add(img.encodePng(img.Image(width: 8, height: 4)), 'sig', 'Suresh');
    final i = await SignatureStore.add(img.encodePng(img.Image(width: 4, height: 4)), 'init', 'SS');
    expect((await SignatureStore.preferred('init'))!.id, i.id);
    await SignatureStore.setDefault('sig', a.id);
    expect((await SignatureStore.preferred('sig'))!.label, 'Suresh');
    await SignatureStore.remove(a.id);
    expect((await SignatureStore.load()).where((s) => s.kind == 'sig'), hasLength(1));
  });

  test('a photographed signature loses its paper and is trimmed', () {
    final im = img.Image(width: 400, height: 200);
    img.fill(im, color: img.ColorRgb8(245, 243, 238));
    img.drawLine(im, x1: 100, y1: 120, x2: 300, y2: 80, color: img.ColorRgb8(20, 30, 90), thickness: 4);
    final out = img.decodePng(cleanSignatureImage(img.encodePng(im))!)!;
    print('CLEAN ${out.width}x${out.height}');
    expect(out.width, lessThan(230));
    expect(out.height, lessThan(70));
    expect(out.getPixel(0, 0).a, 0);
  });

  test('create a Digital ID, sign invisibly and visibly', () async {
    final pfx = makeSelfSignedId({'name': 'Test Signer', 'org': 'TSK', 'password': 'secret1', 'days': '365'});
    final id = DigitalIds.inspect(pfx, 'secret1', selfSigned: true);
    print('ID ${id.name} | ${id.subject} | ${id.issuer} | ${id.validText}');
    expect(id.name, 'Test Signer');
    expect(() => DigitalIds.inspect(pfx, 'wrong'), throwsA(anything));
    final pdf = await File('test_unit/fixtures/img.pdf').readAsBytes();
    final inv = await signPdf(pdf, pfx: pfx, password: 'secret1', name: id.name, reason: 'Approved', location: 'Singapore');
    final sigPng = img.encodePng(img.Image(width: 60, height: 20, numChannels: 4));
    final vis = await signPdf(pdf, pfx: pfx, password: 'secret1', pageIndex: 0, bounds: const Rect.fromLTWH(300, 600, 150, 50), appearance: sigPng, name: id.name);
    for (final out in [inv, vis]) {
      final t = latin1.decode(out);
      expect(t.contains('/ByteRange'), isTrue);
      expect(t.contains('/Type /Sig') || t.contains('/Type/Sig'), isTrue);
      final d = sf.PdfDocument(inputBytes: out);
      final f = d.form.fields[0];
      expect(f, isA<sf.PdfSignatureField>());
      expect((f as sf.PdfSignatureField).isSigned, isTrue);
      d.dispose();
    }
    print('SIGNED_PDF_BEGIN${base64Encode(vis)}SIGNED_PDF_END');
    print('PFX_BEGIN${base64Encode(pfx)}PFX_END');
  });
}
