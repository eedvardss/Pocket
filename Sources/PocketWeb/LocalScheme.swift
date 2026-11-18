import Foundation
import PocketCore
import UniformTypeIdentifiers
import WebKit

/// Serves Pocket's bundled converter page to a WKWebView under `pocket://app/…`,
/// replacing the local Python HTTP server the app used to start.
///
/// Pages are cross-origin isolated and never touch the network. Two optional
/// routes let a page exchange files with the app without base64:
///   GET  pocket://app/input/<token>   streams a file the app registered
///   POST pocket://app/output/<name>   hands raw bytes back to the app
@MainActor
public final class LocalScheme: NSObject, WKURLSchemeHandler {
    public static let name = "pocket"

    private let root: URL
    private let prefix: String

    /// Files the page is allowed to fetch, by token.
    public var inputs: [String: URL] = [:]
    /// Receives each file the page POSTs to /output/.
    public var onOutput: ((_ name: String, _ data: Data) throws -> Void)?

    /// - Parameters:
    ///   - root: Folder holding the built page.
    ///   - prefix: URL path the page was built for, such as "/convert/".
    public init(root: URL, prefix: String) {
        self.root = root.standardizedFileURL
        self.prefix = prefix
    }

    public static func url(_ path: String) -> URL {
        URL(string: "\(name)://app\(path)")!
    }

    public func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path(percentEncoded: false)

        if path.hasPrefix("/input/") {
            let token = String(path.dropFirst("/input/".count))
            guard let file = inputs[token],
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe)
            else { return respond(task, status: 404) }
            return respond(task, data: data, type: "application/octet-stream")
        }

        if path.hasPrefix("/output/"), task.request.httpMethod == "POST" {
            let name = String(path.dropFirst("/output/".count))
            do {
                guard let onOutput else { throw PocketError("No conversion is running.") }
                try onOutput(name, task.request.httpBody ?? Data())
                return respond(task, data: Data("ok".utf8), type: "text/plain")
            } catch {
                return respond(task, status: 500, data: Data(error.localizedDescription.utf8))
            }
        }

        guard let file = staticFile(path),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe)
        else { return respond(task, status: 404) }
        respond(task, data: data, type: Self.mimeType(file.pathExtension))
    }

    public func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        // Every response is delivered synchronously, so there is nothing to cancel.
    }

    /// Maps a request path onto a file inside `root`, refusing anything outside it.
    private func staticFile(_ path: String) -> URL? {
        guard path.hasPrefix(prefix) || path + "/" == prefix else { return nil }
        var relative = String(path.dropFirst(min(prefix.count, path.count)))
        if relative.isEmpty || relative.hasSuffix("/") { relative += "index.html" }
        let file = root.appendingPathComponent(relative).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/") else { return nil }
        return file
    }

    private func respond(_ task: any WKURLSchemeTask, status: Int = 200, data: Data = Data(), type: String = "text/plain") {
        let headers = [
            "Content-Type": type,
            "Content-Length": String(data.count),
            "Cross-Origin-Opener-Policy": "same-origin",
            "Cross-Origin-Embedder-Policy": "require-corp",
            "Cache-Control": "no-store",
        ]
        let response = HTTPURLResponse(url: task.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    public static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json"
        case "wasm": return "application/wasm"
        case "svg": return "image/svg+xml"
        default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

extension LocalScheme {
    /// Bundled pages may only navigate within Pocket's own scheme (plus blob/data URLs).
    public static func allowsNavigation(to url: URL?) -> Bool {
        [name, "blob", "data", "about"].contains(url?.scheme ?? "")
    }
}

/// WKUserContentController retains its handlers; this breaks the retain cycle.
public final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    public init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
