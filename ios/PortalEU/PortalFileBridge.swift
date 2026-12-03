import PhotosUI
import QuickLook
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Saves portal downloads into Documents and feeds picked files back to the page.
final class PortalFileCoordinator: NSObject, WKDownloadDelegate, UIDocumentPickerDelegate, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    static let shared = PortalFileCoordinator()

    weak var webView: WKWebView?

    private let maxBytes = 80 * 1024 * 1024
    private let assembler = DownloadAssembler()
    private var recentDownloads: [String: Date] = [:]
    private var systemDownloads: [ObjectIdentifier: URL] = [:]
    private var activePickToken: String?
    private var captureFacing = "environment"
    private var pickAllowsMultiple = false
    private var previewSession: PortalPreviewSession?
    private var previewController: QLPreviewController?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    func handle(action: String, body: [String: Any]) {
        switch action {
        case "downloadUrl":
            downloadURL(body)
        case "saveFileChunk":
            saveFileChunk(body)
        case "pickFiles":
            pickFiles(body)
        default:
            break
        }
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        guard let directory = documentsDirectory() else {
            completionHandler(nil)
            return
        }
        let suggested = suggestedFilename.isEmpty ? "download.bin" : suggestedFilename
        let destination = uniqueDownloadURL(directory: directory, suggested: suggested)
        systemDownloads[ObjectIdentifier(download)] = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = systemDownloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        present(url)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        print("[PORTAL-FILE] download failed: \(error.localizedDescription)")
        if let url = systemDownloads.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func downloadURL(_ body: [String: Any]) {
        let raw = body["url"] as? String ?? ""
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return
        }
        guard claim(raw) else { return }
        let explicit = body["filename"] as? String ?? ""
        let hintedMime = body["mime"] as? String ?? ""
        let userAgent = body["userAgent"] as? String ?? ""
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            var request = URLRequest(url: url)
            if !userAgent.isEmpty {
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            }
            if let header = self.cookieHeader(for: url, cookies: cookies) {
                request.setValue(header, forHTTPHeaderField: "Cookie")
            }
            self.session.dataTask(with: request) { [weak self] data, response, error in
                guard let self else { return }
                if let error {
                    print("[PORTAL-FILE] \(error.localizedDescription)")
                    return
                }
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), let data, !data.isEmpty else {
                    print("[PORTAL-FILE] download rejected \(raw)")
                    return
                }
                if data.count > self.maxBytes {
                    print("[PORTAL-FILE] download is larger than 80 MB")
                    return
                }
                let headerMime = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType ?? hintedMime
                if headerMime.lowercased().contains("text/html") {
                    print("[PORTAL-FILE] refused an HTML download")
                    return
                }
                let disposition = http.value(forHTTPHeaderField: "Content-Disposition") ?? ""
                let name = resolveDownloadFilename(
                    explicit: explicit,
                    disposition: disposition,
                    url: http.url?.absoluteString ?? raw,
                    mime: headerMime
                )
                let mime = effectiveMime(headerMime, filename: name)
                self.saveAndPresent(data: data, filename: name, mime: mime)
            }.resume()
        }
    }

    private func saveFileChunk(_ body: [String: Any]) {
        guard let index = portalInt(body["index"]), let total = portalInt(body["total"]) else { return }
        let result = assembler.add(
            id: body["id"] as? String ?? "",
            index: index,
            total: total,
            data: body["data"] as? String ?? ""
        )
        switch result {
        case .pending:
            return
        case .failed:
            print("[PORTAL-FILE] could not assemble the downloaded file")
        case .done(let data):
            let hinted = body["mime"] as? String ?? ""
            let fallback = hinted.lowercased().contains("pdf") ? "dokument.pdf" : "download.bin"
            let name = safeDownloadName(body["filename"] as? String ?? "", fallback: fallback)
            saveAndPresent(data: data, filename: name, mime: effectiveMime(hinted, filename: name))
        }
    }

    private func saveAndPresent(data: Data, filename: String, mime: String) {
        guard !data.isEmpty, data.count <= maxBytes, let directory = documentsDirectory() else { return }
        let url = uniqueDownloadURL(directory: directory, suggested: filename)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            print("[PORTAL-FILE] save failed: \(error.localizedDescription)")
            return
        }
        _ = mime
        present(url)
    }

    private func present(_ url: URL) {
        DispatchQueue.main.async {
            guard let presenter = self.presenter() else {
                print("[PORTAL-FILE] saved \(url.lastPathComponent) but no view is available")
                return
            }
            let previewable: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "txt", "csv"]
            if previewable.contains(url.pathExtension.lowercased()) {
                self.presentPreview(url, from: presenter)
            } else {
                self.presentShare(url, from: presenter)
            }
        }
    }

    private func presentPreview(_ url: URL, from presenter: UIViewController) {
        let session = PortalPreviewSession(url: url)
        let controller = QLPreviewController()
        controller.dataSource = session
        previewSession = session
        previewController = controller
        presenter.present(controller, animated: true)
    }

    private func presentShare(_ url: URL, from presenter: UIViewController) {
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 1, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presenter.present(activity, animated: true)
    }

    private func pickFiles(_ body: [String: Any]) {
        let token = body["token"] as? String ?? ""
        guard isPickToken(token) else { return }
        if activePickToken != nil {
            cancelPick(token: token, clearActive: false)
            return
        }
        activePickToken = token
        pickAllowsMultiple = portalBool(body["multiple"])
        let captureValue = body["capture"] as? String ?? ""
        captureFacing = captureValue == "user" ? "user" : "environment"
        let captureEnabled = !captureValue.isEmpty || portalBool(body["capture"])
        let kind = filterForAccept(body["accept"] as? String ?? "", captureEnabled: captureEnabled)
        DispatchQueue.main.async {
            guard let presenter = self.presenter() else {
                self.cancelPick(token: token, clearActive: true)
                return
            }
            switch kind {
            case .camera:
                self.presentCamera(from: presenter)
            case .images:
                self.presentPhotos(from: presenter, filter: .images)
            case .videos:
                self.presentPhotos(from: presenter, filter: .videos)
            case .audio:
                self.presentDocuments(from: presenter, types: [.audio])
            case .any:
                self.presentDocuments(from: presenter, types: [.item])
            case .extensions(let names):
                let types = names.compactMap { UTType(filenameExtension: $0) }
                self.presentDocuments(from: presenter, types: types.isEmpty ? [.item] : types)
            }
        }
    }

    private func presentCamera(from presenter: UIViewController) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            presentPhotos(from: presenter, filter: .images)
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.cameraDevice = captureFacing == "user" && UIImagePickerController.isCameraDeviceAvailable(.front) ? .front : .rear
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    private func presentPhotos(from presenter: UIViewController, filter: PHPickerFilter) {
        var configuration = PHPickerConfiguration()
        configuration.filter = filter
        configuration.selectionLimit = pickAllowsMultiple ? 0 : 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    private func presentDocuments(from presenter: UIViewController, types: [UTType]) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = pickAllowsMultiple
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var files: [PortalPickedFile] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= maxBytes else { continue }
            let name = safeDownloadName(url.lastPathComponent)
            files.append(PortalPickedFile(name: name, mime: mimeForFilename(name), data: data))
        }
        if files.isEmpty {
            cancelPick(token: nil, clearActive: true)
        } else {
            deliver(files)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cancelPick(token: nil, clearActive: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        if results.isEmpty {
            cancelPick(token: nil, clearActive: true)
            return
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var picked: [(Int, PortalPickedFile)] = []
        for (index, result) in results.enumerated() {
            group.enter()
            let provider = result.itemProvider
            let typeId = provider.registeredTypeIdentifiers.first ?? UTType.data.identifier
            provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, _ in
                if let url {
                    let accessing = url.startAccessingSecurityScopedResource()
                    let data = try? Data(contentsOf: url)
                    if accessing { url.stopAccessingSecurityScopedResource() }
                    if let data, !data.isEmpty, data.count <= self.maxBytes {
                        let name = safeDownloadName(url.lastPathComponent, fallback: "photo.jpg")
                        let mime = mimeForFilename(name)
                        let file = PortalPickedFile(
                            name: name,
                            mime: mime == "application/octet-stream" ? "image/jpeg" : mime,
                            data: data
                        )
                        lock.lock()
                        picked.append((index, file))
                        lock.unlock()
                    }
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let files = picked.sorted { $0.0 < $1.0 }.map(\.1)
            if files.isEmpty {
                self.cancelPick(token: nil, clearActive: true)
            } else {
                self.deliver(files)
            }
        }
    }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9), !data.isEmpty else {
            cancelPick(token: nil, clearActive: true)
            return
        }
        deliver([PortalPickedFile(name: "photo.jpg", mime: "image/jpeg", data: data)])
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        cancelPick(token: nil, clearActive: true)
    }

    private func deliver(_ files: [PortalPickedFile]) {
        guard let token = activePickToken, isPickToken(token), let webView else {
            activePickToken = nil
            return
        }
        activePickToken = nil
        let chunkSize = 180_000
        for (fileIndex, file) in files.enumerated() {
            let encoded = file.data.base64EncodedString()
            let total = max(1, Int(ceil(Double(encoded.count) / Double(chunkSize))))
            var cursor = encoded.startIndex
            for index in 0..<total {
                let end = encoded.index(cursor, offsetBy: chunkSize, limitedBy: encoded.endIndex) ?? encoded.endIndex
                let piece = String(encoded[cursor..<end])
                cursor = end
                let payload: [String: Any] = [
                    "token": token,
                    "fileIndex": fileIndex,
                    "fileCount": files.count,
                    "index": index,
                    "total": total,
                    "filename": file.name,
                    "mime": file.mime,
                    "data": piece,
                ]
                guard let json = try? JSONSerialization.data(withJSONObject: payload),
                      let text = String(data: json, encoding: .utf8) else { continue }
                let script = "window.__gfAcceptFileChunk && window.__gfAcceptFileChunk(\(text));"
                DispatchQueue.main.async {
                    webView.evaluateJavaScript(script, completionHandler: nil)
                }
            }
        }
    }

    private func cancelPick(token: String?, clearActive: Bool) {
        let resolved = token ?? activePickToken
        if clearActive { activePickToken = nil }
        guard let resolved, isPickToken(resolved), let webView else { return }
        guard let data = try? JSONEncoder().encode(resolved), let literal = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            webView.evaluateJavaScript(
                "window.__gfCancelPick && window.__gfCancelPick(\(literal));",
                completionHandler: nil
            )
        }
    }

    private func presenter() -> UIViewController? {
        var found: UIViewController?
        if let view = webView {
            var responder: UIResponder? = view
            while let current = responder {
                if let controller = current as? UIViewController {
                    found = controller
                    break
                }
                responder = current.next
            }
        }
        if found == nil {
            found = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?
                .rootViewController
        }
        guard var controller = found else { return nil }
        while let presented = controller.presentedViewController {
            controller = presented
        }
        return controller
    }

    private func documentsDirectory() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    private func claim(_ url: String) -> Bool {
        let now = Date()
        recentDownloads = recentDownloads.filter { now.timeIntervalSince($0.value) < 5 }
        if recentDownloads[url] != nil { return false }
        recentDownloads[url] = now
        return true
    }

    private func cookieHeader(for url: URL, cookies: [HTTPCookie]) -> String? {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let pairs = cookies.compactMap { cookie -> String? in
            let domain = cookie.domain.lowercased()
            let hostMatches: Bool
            if domain.hasPrefix(".") {
                hostMatches = host.hasSuffix(domain) || host == String(domain.dropFirst())
            } else {
                hostMatches = host == domain
            }
            if !hostMatches { return nil }
            if cookie.isSecure && url.scheme?.lowercased() != "https" { return nil }
            if !cookie.path.isEmpty && cookie.path != "/" && !path.hasPrefix(cookie.path) { return nil }
            return "\(cookie.name)=\(cookie.value)"
        }
        if pairs.isEmpty { return nil }
        return pairs.joined(separator: "; ")
    }
}

private struct PortalPickedFile {
    let name: String
    let mime: String
    let data: Data
}

private final class PortalPreviewSession: NSObject, QLPreviewControllerDataSource {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        url as NSURL
    }
}

private func portalInt(_ value: Any?) -> Int? {
    if let int = value as? Int { return int }
    if let number = value as? NSNumber { return number.intValue }
    return nil
}

private func portalBool(_ value: Any?) -> Bool {
    if let bool = value as? Bool { return bool }
    if let number = value as? NSNumber { return number.boolValue }
    return false
}

private func isPickToken(_ token: String) -> Bool {
    !token.isEmpty && token.count < 80 && token.allSatisfy { $0.isLetter || $0.isNumber }
}
