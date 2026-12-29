import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_editor/cloud.dart';

void main() {
  test('cloud folders are found and files in them recognised', () {
    final home = Platform.environment['HOME']!;
    final made = <Directory>[];
    for (final n in ['OneDrive', 'Dropbox', 'GoogleDrive']) {
      final d = Directory('$home/$n');
      if (!d.existsSync()) {
        d.createSync();
        made.add(d);
      }
    }
    try {
      final places = Cloud.places(refresh: true);
      print('PLACES ${places.map((p) => '${p.label}=${p.path}').toList()}');
      expect(places.map((p) => p.provider), containsAll([CloudProvider.onedrive, CloudProvider.dropbox, CloudProvider.googleDrive]));
      expect(Cloud.placeOf(path: '$home/OneDrive/Work/report.pdf')?.provider, CloudProvider.onedrive);
      expect(Cloud.placeOf(path: '$home/OneDriveX/report.pdf'), isNull);
      expect(Cloud.placeOf(path: '$home/Documents/report.pdf'), isNull);
    } finally {
      for (final d in made) {
        d.deleteSync();
      }
      Cloud.places(refresh: true);
    }
  });

  test('Android cloud documents are recognised by their app', () {
    expect(Cloud.placeOf(uri: 'content://com.google.android.apps.docs.storage/document/acc%3D1%3Bdoc%3Dencoded%3Dabc')?.provider, CloudProvider.googleDrive);
    expect(Cloud.placeOf(uri: 'content://com.microsoft.skydrive.content.StorageAccessProvider/document/1')?.provider, CloudProvider.onedrive);
    expect(Cloud.placeOf(uri: 'content://com.dropbox.product.android.dbapp.document_provider.documents/document/x')?.provider, CloudProvider.dropbox);
    expect(Cloud.placeOf(uri: 'content://com.android.providers.downloads.documents/document/1'), isNull);
  });
}
