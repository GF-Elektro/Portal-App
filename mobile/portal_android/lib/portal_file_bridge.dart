import 'package:file_picker/file_picker.dart' as fp;
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'portal_files.dart';

class CaptureResult {
  const CaptureResult({this.path, this.unavailable = false});

  final String? path;
  final bool unavailable;
}

/// Native file bridge for the Play shell: camera, Downloads, and opening a file.
class PortalFileBridge {
  static const MethodChannel _channel = MethodChannel('com.gfelektro.portal/files');

  static void listen(void Function(Map<String, String> args)? onDownload) {
    if (onDownload == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onDownloadStart') return;
      final raw = call.arguments;
      if (raw is! Map) return;
      onDownload({
        for (final entry in raw.entries) entry.key.toString(): entry.value?.toString() ?? '',
      });
    });
  }

  static Future<bool> installDownloadListener() async {
    final installed = await _channel.invokeMethod<bool>('installDownloadListener');
    return installed == true;
  }

  static Future<String?> downloadUrl({
    required String url,
    required String filename,
    required String mimetype,
    required String userAgent,
  }) {
    return _channel.invokeMethod<String>('downloadUrl', {
      'url': url,
      'filename': filename,
      'mimetype': mimetype,
      'userAgent': userAgent,
    });
  }

  static Future<String?> saveBytes({
    required String filename,
    required String mimetype,
    required Uint8List bytes,
  }) {
    return _channel.invokeMethod<String>('saveBytes', {
      'filename': filename,
      'mimetype': mimetype,
      'bytes': bytes,
    });
  }

  static Future<bool> openUri(String uri, String mimetype) async {
    final opened = await _channel.invokeMethod<bool>('openUri', {
      'uri': uri,
      'mimetype': mimetype,
    });
    return opened == true;
  }

  static Future<CaptureResult> capturePhoto() async {
    final raw = await _channel.invokeMethod<Object?>('capturePhoto');
    if (raw is! Map) return const CaptureResult(unavailable: true);
    return CaptureResult(
      path: raw['path'] as String?,
      unavailable: raw['unavailable'] == true,
    );
  }

  /// Returns the URI list `WebChromeClient.onShowFileChooser` expects.
  static Future<List<String>> chooseFiles(FileSelectorParams params) async {
    if (params.mode == FileSelectorMode.save) return const [];
    final filter = filterForAccept(
      params.acceptTypes,
      captureEnabled: params.isCaptureEnabled,
    );
    if (filter.useCamera) {
      final granted = await Permission.camera.request();
      if (granted.isGranted) {
        final captured = await capturePhoto();
        final path = captured.path;
        if (path != null && path.isNotEmpty) {
          return [Uri.file(path).toString()];
        }
        if (!captured.unavailable) return const [];
      }
    }
    final multiple = params.mode == FileSelectorMode.openMultiple;
    final picked = multiple
        ? await fp.FilePicker.pickFiles(
            type: filter.type,
            allowedExtensions: filter.extensions,
          )
        : await _pickOne(filter);
    return [
      for (final file in picked) ?chooserUriForFile(file),
    ];
  }

  static Future<List<fp.PlatformFile>> _pickOne(PickerFilter filter) async {
    final file = await fp.FilePicker.pickFile(
      type: filter.type,
      allowedExtensions: filter.extensions,
    );
    if (file == null) return const [];
    return [file];
  }
}
