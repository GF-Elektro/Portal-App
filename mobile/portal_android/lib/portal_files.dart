import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Extensions the page treats as a document download. Image links stay in the page.
const documentDownloadExtensions = <String>[
  'pdf',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'xlsm',
  'csv',
  'zip',
  'ppt',
  'pptx',
  'odt',
  'ods',
];

const _imageExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'heic',
  'heif',
  'bmp',
};

const _videoExtensions = <String>{'mp4', 'mov', 'webm', 'mkv', '3gp'};

const _audioExtensions = <String>{'mp3', 'm4a', 'aac', 'wav', 'ogg'};

const _mimeExtensions = <String, List<String>>{
  'application/pdf': ['pdf'],
  'application/msword': ['doc'],
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': ['docx'],
  'application/vnd.ms-excel': ['xls'],
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': ['xlsx'],
  'application/vnd.ms-excel.sheet.macroenabled.12': ['xlsm'],
  'application/vnd.ms-powerpoint': ['ppt'],
  'application/vnd.openxmlformats-officedocument.presentationml.presentation': ['pptx'],
  'text/csv': ['csv'],
  'application/zip': ['zip'],
  'application/vnd.oasis.opendocument.text': ['odt'],
  'application/vnd.oasis.opendocument.spreadsheet': ['ods'],
  'image/jpeg': ['jpg', 'jpeg'],
  'image/png': ['png'],
  'image/gif': ['gif'],
  'image/webp': ['webp'],
  'image/heic': ['heic'],
};

/// How the Android file chooser should open for one `<input type="file">`.
class PickerFilter {
  const PickerFilter({
    required this.type,
    required this.useCamera,
    this.extensions,
  });

  final FileType type;
  final List<String>? extensions;
  final bool useCamera;
}

/// WebView file chooser must receive a URI. A bare cache path is parsed without
/// a scheme and the page gets an empty file.
String? chooserUriForPath(String? path) {
  if (path == null || path.isEmpty) return null;
  if (path.contains('://')) return path;
  return Uri.file(path).toString();
}

String? chooserUriForFile(PlatformFile file) {
  final fromPath = chooserUriForPath(file.path);
  if (fromPath != null) return fromPath;
  final uri = file.uri;
  if (uri.scheme == 'content' || uri.scheme == 'file') return uri.toString();
  return null;
}

PickerFilter filterForAccept(
  List<String> acceptTypes, {
  required bool captureEnabled,
}) {
  final types = _normalizeAccept(acceptTypes);
  final imagesOnly = types.isNotEmpty && types.every(_isImageToken);
  final useCamera = captureEnabled && (types.isEmpty || imagesOnly);
  if (types.isEmpty || types.any((token) => token == '*/*' || token == '*')) {
    return PickerFilter(type: FileType.any, useCamera: useCamera);
  }
  if (imagesOnly) {
    return PickerFilter(type: FileType.image, useCamera: useCamera);
  }
  if (types.every(_isVideoToken)) {
    return const PickerFilter(type: FileType.video, useCamera: false);
  }
  if (types.every(_isAudioToken)) {
    return const PickerFilter(type: FileType.audio, useCamera: false);
  }
  final extensions = <String>[];
  for (final token in types) {
    final mapped = _extensionsForToken(token);
    if (mapped == null) {
      return const PickerFilter(type: FileType.any, useCamera: false);
    }
    for (final extension in mapped) {
      if (!extensions.contains(extension)) extensions.add(extension);
    }
  }
  if (extensions.isEmpty) {
    return const PickerFilter(type: FileType.any, useCamera: false);
  }
  return PickerFilter(
    type: FileType.custom,
    extensions: extensions,
    useCamera: false,
  );
}

bool isDocumentDownloadUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  if (uri.scheme == 'blob') return true;
  if (uri.host.toLowerCase() == 'firebasestorage.googleapis.com') return true;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  return documentDownloadExtensions.contains(_pathExtension(uri.path));
}

String safeDownloadName(String raw, {String fallback = 'download.bin'}) {
  var name = raw.trim();
  if (name.isEmpty) return fallback;
  name = name.split(RegExp(r'[\\/]')).last.trim();
  name = name.replaceAll(RegExp(r'[\u0000-\u001F<>:"|?*]'), '_');
  if (name.isEmpty || name == '.' || name == '..') return fallback;
  if (name.length > 120) {
    final dot = name.lastIndexOf('.');
    if (dot > 0 && name.length - dot <= 8) {
      final extension = name.substring(dot);
      name = '${name.substring(0, 120 - extension.length)}$extension';
    } else {
      name = name.substring(0, 120);
    }
  }
  return name;
}

String filenameFromDisposition(String disposition, String url, String mime) {
  final fallback = _fallbackName(mime);
  final starred = RegExp(
    "filename\\*=(?:UTF-8''|utf-8'')([^;]+)",
    caseSensitive: false,
  ).firstMatch(disposition);
  if (starred != null) {
    final raw = starred.group(1)!.trim().replaceAll('"', '');
    return safeDownloadName(_decodeName(raw), fallback: fallback);
  }
  final plain = RegExp(
    'filename="([^"]+)"|filename=([^;\\s]+)',
    caseSensitive: false,
  ).firstMatch(disposition);
  if (plain != null) {
    final raw = (plain.group(1) ?? plain.group(2) ?? '').trim();
    if (raw.isNotEmpty) return safeDownloadName(raw, fallback: fallback);
  }
  final uri = Uri.tryParse(url);
  final segments = uri?.pathSegments.where((part) => part.isNotEmpty).toList() ?? const <String>[];
  final last = segments.isEmpty ? null : segments.last;
  if (last != null && last.contains('.')) {
    return safeDownloadName(_decodeName(last), fallback: fallback);
  }
  return fallback;
}

String resolveDownloadFilename({
  required String explicit,
  required String disposition,
  required String url,
  required String mime,
}) {
  final cleaned = explicit.trim();
  if (cleaned.isNotEmpty) {
    return safeDownloadName(
      cleaned,
      fallback: filenameFromDisposition(disposition, url, mime),
    );
  }
  return filenameFromDisposition(disposition, url, mime);
}

String effectiveMime(String serverMime, String filename) {
  final mime = serverMime.split(';').first.trim().toLowerCase();
  if (mime.isEmpty || mime == 'application/octet-stream') {
    return mimeForFilename(filename);
  }
  return mime;
}

String mimeForFilename(String name) {
  switch (_pathExtension(name)) {
    case 'pdf':
      return 'application/pdf';
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'doc':
      return 'application/msword';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'xls':
      return 'application/vnd.ms-excel';
    case 'xlsx':
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    case 'csv':
      return 'text/csv';
    case 'zip':
      return 'application/zip';
    default:
      return 'application/octet-stream';
  }
}

/// Assembles base64 chunks posted from the page. One PDF can be larger than
/// the WebView message limit, so the page sends it in pieces.
class DownloadAssembler {
  final Map<String, _PartialDownload> _partials = {};

  ChunkResult add({
    required String id,
    required int index,
    required int total,
    required String data,
  }) {
    if (id.isEmpty || total <= 0 || total > 400 || index < 0 || index >= total) {
      return const ChunkResult.failed();
    }
    if (_partials.length > 8) _partials.clear();
    final partial = _partials.putIfAbsent(id, () => _PartialDownload(total));
    if (partial.total != total) return const ChunkResult.failed();
    partial.chunks[index] = data;
    if (partial.chunks.length < total) return const ChunkResult.pending();
    final combined = [
      for (var piece = 0; piece < total; piece++) partial.chunks[piece] ?? '',
    ].join();
    _partials.remove(id);
    if (combined.isEmpty) return ChunkResult.done(Uint8List(0));
    try {
      return ChunkResult.done(base64Decode(combined));
    } catch (_) {
      return const ChunkResult.failed();
    }
  }
}

class ChunkResult {
  const ChunkResult.pending() : bytes = null, failed = false;

  const ChunkResult.done(this.bytes) : failed = false;

  const ChunkResult.failed() : bytes = null, failed = true;

  final Uint8List? bytes;
  final bool failed;
}

class _PartialDownload {
  _PartialDownload(this.total);

  final int total;
  final Map<int, String> chunks = {};
}

/// Installed in the page so blob URLs and document links reach the shell.
/// Android WebView drops those downloads on its own.
String get downloadHookSource {
  final extensionMap = documentDownloadExtensions.map((extension) => '$extension:true').join(',');
  return '''
(function() {
  if (window.__gfFileHook) return;
  if (!window.portalNative || !window.portalNative.postMessage) return;
  window.__gfFileHook = true;
  var downloadExtensions = {$extensionMap};
  function post(action, payload) {
    var body = { action: action };
    if (payload) {
      for (var key in payload) {
        if (Object.prototype.hasOwnProperty.call(payload, key)) body[key] = payload[key];
      }
    }
    window.portalNative.postMessage(JSON.stringify(body));
  }
  function isDownloadUrl(url) {
    if (!url) return false;
    var value = String(url);
    if (value.indexOf('blob:') === 0) return true;
    try {
      var parsed = new URL(value, window.location.href);
      if (parsed.protocol === 'blob:') return true;
      if (parsed.hostname === 'firebasestorage.googleapis.com') return true;
      var path = decodeURIComponent(parsed.pathname).toLowerCase();
      var dot = path.lastIndexOf('.');
      if (dot < 0) return false;
      return !!downloadExtensions[path.slice(dot + 1)];
    } catch (e) {
      return false;
    }
  }
  function sendBlob(blob, filename) {
    var reader = new FileReader();
    reader.onload = function() {
      var text = String(reader.result || '');
      var base64 = text.indexOf(',') >= 0 ? text.split(',')[1] : '';
      var id = 'b' + Date.now().toString(36) + Math.random().toString(36).slice(2);
      var size = 180000;
      var total = Math.max(1, Math.ceil(base64.length / size));
      for (var index = 0; index < total; index++) {
        post('saveFileChunk', {
          id: id,
          index: index,
          total: total,
          filename: filename || '',
          mime: blob.type || '',
          data: base64.slice(index * size, (index + 1) * size)
        });
      }
    };
    reader.readAsDataURL(blob);
  }
  function saveLink(link) {
    var href = link.href || '';
    var downloadName = link.getAttribute('download');
    if (downloadName == null && !isDownloadUrl(href)) return false;
    if (href.indexOf('blob:') === 0) {
      fetch(href).then(function(response) { return response.blob(); }).then(function(blob) {
        sendBlob(blob, downloadName || '');
      }).catch(function() {});
      return true;
    }
    post('downloadUrl', {
      url: href,
      filename: downloadName || '',
      userAgent: navigator.userAgent || ''
    });
    return true;
  }
  document.addEventListener('click', function(event) {
    var node = event.target;
    while (node && String(node.tagName).toUpperCase() !== 'A') node = node.parentElement;
    if (!node || !saveLink(node)) return;
    event.preventDefault();
    event.stopPropagation();
  }, true);
  var nativeOpen = window.open;
  window.open = function(url) {
    if (isDownloadUrl(url)) {
      post('downloadUrl', {
        url: String(url),
        filename: '',
        userAgent: navigator.userAgent || ''
      });
      return null;
    }
    return nativeOpen.apply(window, arguments);
  };
})();
''';
}

List<String> _normalizeAccept(List<String> acceptTypes) {
  final tokens = <String>[];
  for (final raw in acceptTypes) {
    for (final part in raw.split(',')) {
      final token = part.trim().toLowerCase();
      if (token.isNotEmpty) tokens.add(token);
    }
  }
  return tokens;
}

bool _isImageToken(String token) {
  if (token == 'image/*' || token.startsWith('image/')) return true;
  final extension = _extensionToken(token);
  return extension != null && _imageExtensions.contains(extension);
}

bool _isVideoToken(String token) {
  if (token == 'video/*' || token.startsWith('video/')) return true;
  final extension = _extensionToken(token);
  return extension != null && _videoExtensions.contains(extension);
}

bool _isAudioToken(String token) {
  if (token == 'audio/*' || token.startsWith('audio/')) return true;
  final extension = _extensionToken(token);
  return extension != null && _audioExtensions.contains(extension);
}

String? _extensionToken(String token) {
  if (!token.startsWith('.') || token.contains('/')) return null;
  final extension = token.substring(1);
  if (extension.isEmpty) return null;
  return extension;
}

List<String>? _extensionsForToken(String token) {
  final dotted = _extensionToken(token);
  if (dotted != null) return [dotted];
  return _mimeExtensions[token];
}

String? _pathExtension(String path) {
  final decoded = Uri.decodeComponent(path).toLowerCase();
  final slash = decoded.lastIndexOf('/');
  final name = slash >= 0 ? decoded.substring(slash + 1) : decoded;
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return null;
  return name.substring(dot + 1);
}

String _fallbackName(String mime) {
  if (mime.toLowerCase().contains('pdf')) return 'dokument.pdf';
  return 'download.bin';
}

String _decodeName(String raw) {
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return raw;
  }
}
