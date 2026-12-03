import Foundation

private var failures = 0

private func expect(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        fputs("FAIL \(message)\n", stderr)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    if actual != expected {
        failures += 1
        fputs("FAIL \(message): got \(actual), expected \(expected)\n", stderr)
    }
}

private func testAcceptFilters() {
    expectEqual(
        filterForAccept("image/*", captureEnabled: true),
        .camera,
        "image capture opens the camera"
    )
    expectEqual(
        filterForAccept("image/*", captureEnabled: false),
        .images,
        "images without capture open the photo library"
    )
    expectEqual(
        filterForAccept("application/pdf, .docx", captureEnabled: false),
        .extensions(["pdf", "docx"]),
        "pdf and docx stay document types"
    )
    expectEqual(
        filterForAccept("image/*,application/pdf", captureEnabled: false),
        .any,
        "a mixed image and pdf accept is not photos only"
    )
    expectEqual(
        filterForAccept("*/*", captureEnabled: false),
        .any,
        "wildcard accept opens any document"
    )
    expectEqual(
        filterForAccept("", captureEnabled: true),
        .camera,
        "capture with an empty accept still opens the camera"
    )
}

private func testDownloadDetection() {
    expect(isDocumentDownloadURL("blob:https://portal.gfelektro.com/uuid"), "blob url is a download")
    expect(
        isDocumentDownloadURL("https://firebasestorage.googleapis.com/v0/b/app/o/week.pdf"),
        "firebase storage is a download"
    )
    expect(
        isDocumentDownloadURL("https://portal.gfelektro.com/files/sichtovnica.pdf?week=48"),
        "pdf path is a download"
    )
    expect(!isDocumentDownloadURL("https://portal.gfelektro.com/app"), "app route is not a download")
    expect(!isDocumentDownloadURL("https://accounts.google.sk/accounts/SetSID"), "auth page is not a download")
}

private func testDownloadNames() {
    expectEqual(
        filenameFromDisposition(
            "attachment; filename*=UTF-8''sichtovnica%2048.pdf",
            url: "https://portal.gfelektro.com/download",
            mime: "application/pdf"
        ),
        "sichtovnica 48.pdf",
        "rfc5987 filename"
    )
    expectEqual(safeDownloadName("../secret/../../week.pdf"), "week.pdf", "path segments are stripped")
    expectEqual(
        filenameFromDisposition("", url: "https://portal.gfelektro.com/file", mime: "application/pdf"),
        "dokument.pdf",
        "pdf without a name"
    )
    expectEqual(
        resolveDownloadFilename(
            explicit: "  report.xlsx ",
            disposition: "",
            url: "https://portal.gfelektro.com/file",
            mime: "application/pdf"
        ),
        "report.xlsx",
        "explicit name wins"
    )
    expectEqual(
        effectiveMime("application/octet-stream", filename: "week.pdf"),
        "application/pdf",
        "octet-stream uses the filename"
    )
}

private func testChunks() {
    let assembler = DownloadAssembler()
    let encoded = Data([1, 2, 3, 4, 5]).base64EncodedString()
    let split = encoded.index(encoded.startIndex, offsetBy: encoded.count / 2)
    let first = assembler.add(id: "b1", index: 0, total: 2, data: String(encoded[..<split]))
    expectEqual(first, .pending, "first chunk waits")
    let done = assembler.add(id: "b1", index: 1, total: 2, data: String(encoded[split...]))
    expectEqual(done, .done(Data([1, 2, 3, 4, 5])), "chunks join")
    expectEqual(
        assembler.add(id: "bad", index: 0, total: 1, data: "@@@"),
        .failed,
        "invalid base64 fails"
    )
}

private func testUniqueName() {
    let directory = URL(fileURLWithPath: "/tmp/portal-docs", isDirectory: true)
    let taken = directory.appendingPathComponent("week.pdf")
    let url = uniqueDownloadURL(directory: directory, suggested: "week.pdf") { candidate in
        candidate == taken
    }
    expectEqual(url.lastPathComponent, "week (1).pdf", "existing name gets a suffix")
}

private func testHook() {
    let source = portalFileHookSource
    expect(source.contains("__gfFileHook"), "hook installs once")
    expect(source.contains("firebasestorage.googleapis.com"), "hook catches storage urls")
    expect(source.contains("webkit.messageHandlers.portalNative"), "hook uses the ios bridge")
    expect(source.contains("__gfAcceptFileChunk"), "hook can receive a picked file")
    expect(source.contains("createObjectURL"), "hook keeps blob urls alive")
    expect(source.contains("pickFiles"), "hook asks the shell to pick")
    for extensionName in documentDownloadExtensions {
        expect(source.contains("\(extensionName):true"), "hook lists \(extensionName)")
    }
}

@main
struct PortalFileLogicTestRunner {
    static func main() {
        testAcceptFilters()
        testDownloadDetection()
        testDownloadNames()
        testChunks()
        testUniqueName()
        testHook()

        if failures > 0 {
            fputs("\(failures) failed\n", stderr)
            exit(1)
        }
        print("ok")
    }
}
