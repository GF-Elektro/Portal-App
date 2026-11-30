import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:portal_android/portal_files.dart';

void main() {
  test('file chooser URI keeps the file scheme', () {
    expect(
      chooserUriForPath('/data/user/0/com.gfelektro.portal.android/cache/photo.jpg'),
      'file:///data/user/0/com.gfelektro.portal.android/cache/photo.jpg',
    );
    expect(chooserUriForPath(null), isNull);
    expect(
      chooserUriForPath('content://media/external/images/1'),
      'content://media/external/images/1',
    );
  });

  test('accept types choose camera, photos, or documents', () {
    final camera = filterForAccept(
      const ['image/*'],
      captureEnabled: true,
    );
    expect(camera.useCamera, isTrue);
    expect(camera.type, FileType.image);

    final photos = filterForAccept(
      const ['image/*'],
      captureEnabled: false,
    );
    expect(photos.useCamera, isFalse);
    expect(photos.type, FileType.image);

    final pdf = filterForAccept(
      const ['application/pdf', '.docx'],
      captureEnabled: false,
    );
    expect(pdf.type, FileType.custom);
    expect(pdf.extensions, ['pdf', 'docx']);

    final anything = filterForAccept(
      const ['*/*'],
      captureEnabled: false,
    );
    expect(anything.type, FileType.any);
    expect(anything.extensions, isNull);
  });

  test('document links are downloads and ordinary pages are not', () {
    expect(isDocumentDownloadUrl('blob:https://portal.gfelektro.com/uuid'), isTrue);
    expect(
      isDocumentDownloadUrl('https://firebasestorage.googleapis.com/v0/b/app/o/week.pdf'),
      isTrue,
    );
    expect(
      isDocumentDownloadUrl('https://portal.gfelektro.com/files/sichtovnica.pdf?week=48'),
      isTrue,
    );
    expect(isDocumentDownloadUrl('https://portal.gfelektro.com/app'), isFalse);
    expect(isDocumentDownloadUrl('https://accounts.google.sk/accounts/SetSID'), isFalse);
  });

  test('download names come from the header and stay in one path segment', () {
    expect(
      filenameFromDisposition(
        "attachment; filename*=UTF-8''sichtovnica%2048.pdf",
        'https://portal.gfelektro.com/download',
        'application/pdf',
      ),
      'sichtovnica 48.pdf',
    );
    expect(
      safeDownloadName('../secret/../../week.pdf'),
      'week.pdf',
    );
    expect(
      filenameFromDisposition('', 'https://portal.gfelektro.com/file', 'application/pdf'),
      'dokument.pdf',
    );
  });

  test('blob chunks join into the original bytes', () {
    final assembler = DownloadAssembler();
    final encoded = base64Encode(Uint8List.fromList(const [1, 2, 3, 4, 5]));
    final split = encoded.length ~/ 2;
    expect(
      assembler.add(id: 'b1', index: 0, total: 2, data: encoded.substring(0, split)).bytes,
      isNull,
    );
    final done = assembler.add(
      id: 'b1',
      index: 1,
      total: 2,
      data: encoded.substring(split),
    );
    expect(done.bytes, Uint8List.fromList(const [1, 2, 3, 4, 5]));
    expect(
      assembler.add(id: 'bad', index: 0, total: 1, data: '@@@').failed,
      isTrue,
    );
  });

  test('page hook knows the same document extensions', () {
    final source = downloadHookSource;
    expect(source, contains('__gfFileHook'));
    expect(source, contains('firebasestorage.googleapis.com'));
    for (final extension in documentDownloadExtensions) {
      expect(source, contains('$extension:true'));
    }
  });
}
