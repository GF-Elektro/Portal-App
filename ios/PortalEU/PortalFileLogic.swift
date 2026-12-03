import Foundation

let documentDownloadExtensions = [
    "pdf",
    "doc",
    "docx",
    "xls",
    "xlsx",
    "xlsm",
    "csv",
    "zip",
    "ppt",
    "pptx",
    "odt",
    "ods",
]

enum PortalPickKind: Equatable {
    case camera
    case images
    case videos
    case audio
    case any
    case extensions([String])
}

enum ChunkAddResult: Equatable {
    case pending
    case failed
    case done(Data)
}

private let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp"]
private let videoExtensions: Set<String> = ["mp4", "mov", "webm", "mkv", "3gp"]
private let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "ogg"]
private let mimeExtensions: [String: [String]] = [
    "application/pdf": ["pdf"],
    "application/msword": ["doc"],
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document": ["docx"],
    "application/vnd.ms-excel": ["xls"],
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": ["xlsx"],
    "application/vnd.ms-excel.sheet.macroenabled.12": ["xlsm"],
    "application/vnd.ms-powerpoint": ["ppt"],
    "application/vnd.openxmlformats-officedocument.presentationml.presentation": ["pptx"],
    "text/csv": ["csv"],
    "application/zip": ["zip"],
    "application/vnd.oasis.opendocument.text": ["odt"],
    "application/vnd.oasis.opendocument.spreadsheet": ["ods"],
    "image/jpeg": ["jpg", "jpeg"],
    "image/png": ["png"],
    "image/gif": ["gif"],
    "image/webp": ["webp"],
    "image/heic": ["heic"],
]

func filterForAccept(_ accept: String, captureEnabled: Bool) -> PortalPickKind {
    let types = normalizeAccept(accept)
    let imagesOnly = !types.isEmpty && types.allSatisfy(isImageToken)
    let useCamera = captureEnabled && (types.isEmpty || imagesOnly)
    if types.isEmpty || types.contains(where: { $0 == "*/*" || $0 == "*" }) {
        return useCamera ? .camera : .any
    }
    if imagesOnly {
        return useCamera ? .camera : .images
    }
    if types.allSatisfy(isVideoToken) {
        return .videos
    }
    if types.allSatisfy(isAudioToken) {
        return .audio
    }
    var extensions: [String] = []
    for token in types {
        guard let mapped = extensionsForToken(token) else { return .any }
        for extensionName in mapped where !extensions.contains(extensionName) {
            extensions.append(extensionName)
        }
    }
    if extensions.isEmpty { return .any }
    return .extensions(extensions)
}

func isDocumentDownloadURL(_ raw: String) -> Bool {
    guard let url = URL(string: raw) else { return false }
    let scheme = url.scheme?.lowercased() ?? ""
    if scheme == "blob" { return true }
    if url.host?.lowercased() == "firebasestorage.googleapis.com" { return true }
    if scheme != "http" && scheme != "https" { return false }
    guard let extensionName = pathExtension(url.path) else { return false }
    return documentDownloadExtensions.contains(extensionName)
}

func safeDownloadName(_ raw: String, fallback: String = "download.bin") -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return fallback }
    let segments = trimmed.split(omittingEmptySubsequences: true) { $0 == "/" || $0 == "\\" }
    var name = segments.last.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    name = String(name.map { character in
        let forbidden = character.unicodeScalars.contains { $0.value < 32 }
        if forbidden || "<>:\"|?*".contains(character) { return "_" }
        return character
    })
    if name.isEmpty || name == "." || name == ".." { return fallback }
    if name.count > 120 {
        if let dot = name.lastIndex(of: "."),
           name.distance(from: dot, to: name.endIndex) <= 8,
           dot != name.startIndex {
            let extensionName = String(name[dot...])
            name = String(name.prefix(120 - extensionName.count)) + extensionName
        } else {
            name = String(name.prefix(120))
        }
    }
    return name
}

func filenameFromDisposition(_ disposition: String, url: String, mime: String) -> String {
    let fallback = fallbackName(mime)
    if let starred = firstCapture(#"filename\*=(?:UTF-8''|utf-8'')([^;]+)"#, in: disposition, group: 1) {
        let raw = starred.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"", with: "")
        return safeDownloadName(percentDecode(raw), fallback: fallback)
    }
    if let quoted = firstCapture(#"filename="([^"]+)""#, in: disposition, group: 1), !quoted.isEmpty {
        return safeDownloadName(quoted, fallback: fallback)
    }
    if let plain = firstCapture(#"filename=([^;\s]+)"#, in: disposition, group: 1) {
        let raw = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty { return safeDownloadName(raw, fallback: fallback) }
    }
    if let parsed = URL(string: url) {
        let last = parsed.lastPathComponent
        if last.contains(".") {
            return safeDownloadName(percentDecode(last), fallback: fallback)
        }
    }
    return fallback
}

func resolveDownloadFilename(explicit: String, disposition: String, url: String, mime: String) -> String {
    let cleaned = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleaned.isEmpty {
        return safeDownloadName(cleaned, fallback: filenameFromDisposition(disposition, url: url, mime: mime))
    }
    return filenameFromDisposition(disposition, url: url, mime: mime)
}

func effectiveMime(_ serverMime: String, filename: String) -> String {
    let mime = serverMime.split(separator: ";").first?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased() ?? ""
    if mime.isEmpty || mime == "application/octet-stream" {
        return mimeForFilename(filename)
    }
    return mime
}

func mimeForFilename(_ name: String) -> String {
    switch pathExtension(name) {
    case "pdf":
        return "application/pdf"
    case "png":
        return "image/png"
    case "jpg", "jpeg":
        return "image/jpeg"
    case "gif":
        return "image/gif"
    case "webp":
        return "image/webp"
    case "heic", "heif":
        return "image/heic"
    case "doc":
        return "application/msword"
    case "docx":
        return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    case "xls":
        return "application/vnd.ms-excel"
    case "xlsx":
        return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    case "csv":
        return "text/csv"
    case "zip":
        return "application/zip"
    case "ppt":
        return "application/vnd.ms-powerpoint"
    case "pptx":
        return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    default:
        return "application/octet-stream"
    }
}

func uniqueDownloadURL(
    directory: URL,
    suggested: String,
    exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
) -> URL {
    let name = safeDownloadName(suggested)
    let ext = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    var candidate = directory.appendingPathComponent(name)
    var index = 1
    while exists(candidate) && index < 1000 {
        let next = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
        candidate = directory.appendingPathComponent(next)
        index += 1
    }
    return candidate
}

final class DownloadAssembler {
    private var partials: [String: PartialDownload] = [:]

    func add(id: String, index: Int, total: Int, data: String) -> ChunkAddResult {
        if id.isEmpty || total <= 0 || total > 400 || index < 0 || index >= total {
            return .failed
        }
        if partials.count > 8 { partials.removeAll() }
        let partial = partials[id] ?? PartialDownload(total: total)
        if partial.total != total { return .failed }
        partial.chunks[index] = data
        partials[id] = partial
        if partial.chunks.count < total { return .pending }
        let combined = (0..<total).map { partial.chunks[$0] ?? "" }.joined()
        partials.removeValue(forKey: id)
        if combined.isEmpty { return .done(Data()) }
        guard let bytes = Data(base64Encoded: combined) else { return .failed }
        return .done(bytes)
    }
}

private final class PartialDownload {
    let total: Int
    var chunks: [Int: String] = [:]

    init(total: Int) {
        self.total = total
    }
}

let portalFileHookSource: String = {
    let extensionMap = documentDownloadExtensions.map { "\($0):true" }.joined(separator: ",")
    return """
    (function() {
      if (window.__gfFileHook) return;
      window.__gfFileHook = true;
      var downloadExtensions = {\(extensionMap)};
      var blobs = {};
      var nativeCreate = URL.createObjectURL.bind(URL);
      var nativeRevoke = URL.revokeObjectURL.bind(URL);
      URL.createObjectURL = function(obj) {
        var url = nativeCreate(obj);
        if (obj instanceof Blob) blobs[url] = obj;
        return url;
      };
      URL.revokeObjectURL = function(url) {
        if (blobs[url]) {
          setTimeout(function() {
            if (!blobs[url]) return;
            delete blobs[url];
            nativeRevoke(url);
          }, 20000);
          return;
        }
        nativeRevoke(url);
      };
      function post(action, payload) {
        if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.portalNative) return;
        var body = { action: action };
        if (payload) {
          for (var key in payload) {
            if (Object.prototype.hasOwnProperty.call(payload, key)) body[key] = payload[key];
          }
        }
        window.webkit.messageHandlers.portalNative.postMessage(body);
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
          var existing = blobs[href];
          if (existing) {
            sendBlob(existing, downloadName || '');
            return true;
          }
          fetch(href).then(function(response) { return response.blob(); }).then(function(blob) {
            sendBlob(blob, downloadName || '');
          }).catch(function() {});
          return true;
        }
        post('downloadUrl', {
          url: href,
          filename: downloadName || '',
          mime: '',
          userAgent: navigator.userAgent || ''
        });
        return true;
      }
      document.addEventListener('click', function(event) {
        var node = event.target;
        if (node && node.nodeType !== 1) node = node.parentElement;
        var input = node;
        while (input && String(input.tagName).toUpperCase() !== 'INPUT') input = input.parentElement;
        if (input && String(input.type).toLowerCase() === 'file') {
          event.preventDefault();
          event.stopImmediatePropagation();
          if (input.getAttribute('data-gf-pick')) return;
          var token = 'p' + Date.now().toString(36) + Math.random().toString(36).slice(2);
          input.setAttribute('data-gf-pick', token);
          post('pickFiles', {
            token: token,
            accept: input.getAttribute('accept') || '',
            multiple: !!input.multiple,
            capture: input.hasAttribute('capture') ? (input.getAttribute('capture') || 'environment') : ''
          });
          return;
        }
        while (node && String(node.tagName).toUpperCase() !== 'A') node = node.parentElement;
        if (!node || !saveLink(node)) return;
        event.preventDefault();
        event.stopImmediatePropagation();
      }, true);
      var nativeOpen = window.open;
      window.open = function(url) {
        if (isDownloadUrl(url)) {
          post('downloadUrl', {
            url: String(url || ''),
            filename: '',
            mime: '',
            userAgent: navigator.userAgent || ''
          });
          return null;
        }
        return nativeOpen.apply(window, arguments);
      };
      window.__gfPickState = window.__gfPickState || {};
      window.__gfCancelPick = function(token) {
        var input = document.querySelector('input[data-gf-pick="' + token + '"]');
        if (input) input.removeAttribute('data-gf-pick');
        delete window.__gfPickState[token];
      };
      window.__gfAcceptFileChunk = function(msg) {
        if (!msg || !msg.token) return;
        var state = window.__gfPickState[msg.token];
        if (!state) {
          state = { files: {}, fileCount: msg.fileCount || 0 };
          window.__gfPickState[msg.token] = state;
        }
        var file = state.files[msg.fileIndex];
        if (!file) {
          file = {
            chunks: [],
            total: msg.total || 1,
            filename: msg.filename || '',
            mime: msg.mime || '',
            received: 0,
            done: false
          };
          state.files[msg.fileIndex] = file;
        }
        if (file.chunks[msg.index] == null) {
          file.chunks[msg.index] = msg.data || '';
          file.received += 1;
        }
        if (file.received < file.total) return;
        file.done = true;
        var finished = 0;
        for (var key in state.files) {
          if (Object.prototype.hasOwnProperty.call(state.files, key) && state.files[key].done) finished += 1;
        }
        if (finished < state.fileCount) return;
        var picked = document.querySelector('input[data-gf-pick="' + msg.token + '"]');
        delete window.__gfPickState[msg.token];
        if (!picked) return;
        try {
          var transfer = new DataTransfer();
          for (var n = 0; n < state.fileCount; n++) {
            var item = state.files[n];
            var binary = atob(item.chunks.join(''));
            var bytes = new Uint8Array(binary.length);
            for (var c = 0; c < binary.length; c++) bytes[c] = binary.charCodeAt(c);
            transfer.items.add(new File([bytes], item.filename || 'upload.bin', {
              type: item.mime || 'application/octet-stream'
            }));
          }
          picked.files = transfer.files;
          picked.dispatchEvent(new Event('change', { bubbles: true }));
        } catch (e) {}
        picked.removeAttribute('data-gf-pick');
      };
    })();
    """
}()

private func normalizeAccept(_ accept: String) -> [String] {
    accept.split(separator: ",").map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }.filter { !$0.isEmpty }
}

private func isImageToken(_ token: String) -> Bool {
    if token == "image/*" || token.hasPrefix("image/") { return true }
    guard let extensionName = extensionToken(token) else { return false }
    return imageExtensions.contains(extensionName)
}

private func isVideoToken(_ token: String) -> Bool {
    if token == "video/*" || token.hasPrefix("video/") { return true }
    guard let extensionName = extensionToken(token) else { return false }
    return videoExtensions.contains(extensionName)
}

private func isAudioToken(_ token: String) -> Bool {
    if token == "audio/*" || token.hasPrefix("audio/") { return true }
    guard let extensionName = extensionToken(token) else { return false }
    return audioExtensions.contains(extensionName)
}

private func extensionToken(_ token: String) -> String? {
    guard token.hasPrefix("."), !token.contains("/") else { return nil }
    let extensionName = String(token.dropFirst())
    return extensionName.isEmpty ? nil : extensionName
}

private func extensionsForToken(_ token: String) -> [String]? {
    if let dotted = extensionToken(token) { return [dotted] }
    return mimeExtensions[token]
}

private func pathExtension(_ path: String) -> String? {
    let decoded = percentDecode(path).lowercased()
    let name = decoded.split(separator: "/").last.map(String.init) ?? decoded
    guard let dot = name.lastIndex(of: "."), dot != name.index(before: name.endIndex), dot != name.startIndex else {
        return nil
    }
    return String(name[name.index(after: dot)...])
}

private func fallbackName(_ mime: String) -> String {
    mime.lowercased().contains("pdf") ? "dokument.pdf" : "download.bin"
}

private func percentDecode(_ raw: String) -> String {
    raw.removingPercentEncoding ?? raw
}

private func firstCapture(_ pattern: String, in text: String, group: Int) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
    let range = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, options: [], range: range),
          match.numberOfRanges > group,
          let captured = Range(match.range(at: group), in: text) else { return nil }
    return String(text[captured])
}
