import PDFKit
import WebKit
import XCTest
@testable import PocketWeb

/// Loads the real built converter page (ConverterSource/dist) through
/// LocalScheme, exactly as the app does. Skipped when the pages aren't built.
@MainActor
final class WebPageTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func builtPage(_ path: String) throws -> URL {
        let url = repo.appendingPathComponent(path)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.appendingPathComponent("index.html").path), "\(path) not built")
        return url
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-web-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testConverterLoadsFormatsAndConvertsWithoutBase64() async throws {
        let engine = ConverterEngine(root: try builtPage("ConverterSource/dist"))
        let loaded = expectation(description: "formats")
        engine.formatsLoaded = { _ in loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 90)
        XCTAssertGreaterThan(engine.formats.count, 50)
        XCTAssertTrue(engine.formats.contains("pdf"))

        let folder = try temporaryFolder()
        let input = folder.appendingPathComponent("note.txt")
        try Data("Hello from Pocket.".utf8).write(to: input)
        // An existing file with the output name must not be replaced.
        try Data("keep me".utf8).write(to: folder.appendingPathComponent("note.pdf"))

        let outputs = try await engine.convert(input, to: "pdf", in: folder)
        XCTAssertEqual(outputs.count, 1)
        let output = try XCTUnwrap(outputs.first)
        XCTAssertNotEqual(output.lastPathComponent, "note.pdf")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("note.pdf")), Data("keep me".utf8))
        let pdf = try XCTUnwrap(PDFDocument(url: output))
        XCTAssertTrue(pdf.string?.contains("Hello from Pocket") ?? false)
    }

    func testConverterReportsUnsupportedFormats() async throws {
        let engine = ConverterEngine(root: try builtPage("ConverterSource/dist"))
        let loaded = expectation(description: "formats")
        engine.formatsLoaded = { _ in loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 90)

        let folder = try temporaryFolder()
        let input = folder.appendingPathComponent("note.txt")
        try Data("x".utf8).write(to: input)
        do {
            _ = try await engine.convert(input, to: "notaformat", in: folder)
            XCTFail("expected an error")
        } catch {
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""
            XCTAssertTrue(message.contains("can’t write .notaformat"), message)
        }
    }

    func testStaticFilesCannotEscapeTheRoot() async throws {
        let folder = try temporaryFolder()
        let root = folder.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<p>hi</p>".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("secret".utf8).write(to: folder.appendingPathComponent("secret.txt"))

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(LocalScheme(root: root, prefix: "/site/"), forURLScheme: LocalScheme.name)
        let web = WKWebView(frame: .zero, configuration: configuration)
        let loaded = NavigationWaiter()
        web.navigationDelegate = loaded
        web.load(URLRequest(url: LocalScheme.url("/site/")))
        try await loaded.wait()

        let status = try await web.callAsyncJavaScript(
            "return (await fetch('pocket://app/site/%2e%2e/secret.txt')).status",
            contentWorld: .page
        ) as? Int
        XCTAssertEqual(status, 404)
        let isolated = try await web.callAsyncJavaScript("return crossOriginIsolated", contentWorld: .page) as? Bool
        XCTAssertEqual(isolated, true)
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func wait() async throws {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
