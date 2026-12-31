import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Image;
import 'package:flutter/material.dart' as m show Image;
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

  img.Image paperPhoto({bool shadow = false}) {
    final im = img.Image(width: 400, height: 200);
    for (final p in im) {
      final v = shadow ? 235 - p.x * .3 - p.y * .15 : 240.0; // light falls off to the right
      p.setRgb(v, v - 2, v - 6);
    }
    img.drawLine(im, x1: 100, y1: 120, x2: 300, y2: 80, color: img.ColorRgb8(20, 30, 90), thickness: 4);
    return im;
  }

  double inked(img.Image o) => o.where((p) => p.a > 40).length / (o.width * o.height);

  test('shadows on the paper go too', () {
    final o = img.decodePng(cleanSignatureImage(img.encodePng(paperPhoto(shadow: true)))!)!;
    print('SHADOW ${o.width}x${o.height} inked=${inked(o)}');
    expect(o.width, closeTo(212, 12));
    expect(o.height, lessThan(70));
    expect(inked(o), lessThan(.15));
  });

  test('a picture that is transparent already keeps its colours, trimmed', () {
    final im = img.Image(width: 300, height: 200, numChannels: 4);
    img.fillRect(im, x1: 100, y1: 80, x2: 199, y2: 119, color: img.ColorRgba8(200, 20, 20, 255));
    final o = img.decodePng(cleanSignatureImage(img.encodePng(im))!)!;
    expect((o.width, o.height), (112, 52));
    expect(o.getPixel(0, 0).a, 0);
    final c = o.getPixel(56, 26);
    expect((c.r, c.g, c.b, c.a), (200, 20, 20, 255));
  });

  test('the background can stay; pictures can be turned; phone photos come in upright', () {
    final png = img.encodePng(paperPhoto());
    final keep = img.decodePng(cleanSignatureImage(png, removePaper: false)!)!;
    expect((keep.width, keep.height), (400, 200));
    expect(keep.getPixel(5, 5).a, 255);
    final turned = img.decodePng(cleanSignatureImage(png, removePaper: false, turns: 1)!)!;
    expect((turned.width, turned.height), (200, 400));
    final photo = paperPhoto()..exif.imageIfd.orientation = 6;
    final up = img.decodePng(cleanSignatureImage(img.encodeJpg(photo), removePaper: false)!)!;
    expect((up.width, up.height), (200, 400));
  });

  test('blank paper and other files are refused', () {
    final blank = img.Image(width: 200, height: 100);
    img.fill(blank, color: img.ColorRgb8(240, 240, 238));
    expect(cleanSignatureImage(img.encodePng(blank)), isNull);
    expect(cleanSignatureImage(Uint8List.fromList(List.filled(300, 7))), isNull);
  });

  for (final width in [1200.0, 380.0]) {
    testWidgets('import a picture as the signature ($width wide)', timeout: const Timeout(Duration(seconds: 60)), (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SavedSig? got;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Builder(
                  builder: (c) => TextButton(onPressed: () async => got = await createSignatureDialog(c, image: img.encodePng(paperPhoto())), child: const Text('go'))))));
      await tester.tap(find.text('go'));
      Future<void> settle() async {
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      await settle();
      Uint8List shown() => (tester.widget<m.Image>(find.byKey(const ValueKey('sigImport'))).image as MemoryImage).bytes;
      expect(img.decodePng(shown())!.width, lessThan(230));
      await tester.tap(find.text('Remove background'));
      await settle();
      expect(img.decodePng(shown())!.width, 400);
      await tester.tap(find.text('Remove background'));
      await settle();
      await tester.tap(find.text('Save'));
      await settle();
      expect(got, isNotNull);
      expect((await SignatureStore.preferred('sig'))!.id, got!.id);
      expect(img.decodePng(got!.png)!.width, lessThan(230));
    });
  }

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
