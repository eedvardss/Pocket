import Foundation
import PocketCore
import WebKit

/// Drives the bundled p2r3 converter (a web app) in an off-screen web view.
///
/// The page fetches the input from `pocket://app/input/<token>` and posts each
/// result back to `pocket://app/output/<name>`, so files move as raw bytes
/// rather than base64 strings.
@MainActor
public final class ConverterEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    public private(set) var formats: [String] = []
    public var formatsLoaded: ([String]) -> Void = { _ in }

    private let scheme: LocalScheme
    private var web: WKWebView!
    private var running = false

    public init(root: URL) {
        scheme = LocalScheme(root: root, prefix: "/convert/")
        super.init()
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(scheme, forURLScheme: LocalScheme.name)
        configuration.userContentController.add(WeakMessageHandler(self), name: "pocket")
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        web.navigationDelegate = self
        web.load(URLRequest(url: LocalScheme.url("/convert/")))
    }

    /// Converts `file` and saves every output into `folder`. Returns the saved files.
    public func convert(_ file: URL, to ext: String, in folder: URL) async throws -> [URL] {
        guard !formats.isEmpty else {
            throw PocketError("More formats are still loading. Try again in a moment.")
        }
        guard !running else { throw PocketError("A conversion is already running.") }
        running = true

        let token = UUID().uuidString
        var saved: [URL] = []
        scheme.inputs[token] = file
        scheme.onOutput = { name, data in
            let destination = FileNaming.unique(folder.appendingPathComponent(FileNaming.safeName(name)))
            try data.write(to: destination, options: .withoutOverwriting)
            saved.append(destination)
        }
        defer {
            scheme.inputs[token] = nil
            scheme.onOutput = nil
            running = false
        }

        _ = try await web.callAsyncJavaScript(
            "return await window.pocketConvert(input, name, ext)",
            arguments: [
                "input": LocalScheme.url("/input/\(token)").absoluteString,
                "name": file.lastPathComponent,
                "ext": ext,
            ],
            contentWorld: .page
        )
        guard !saved.isEmpty else { throw PocketError("The converter produced no files.") }
        return saved
    }

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let list = body["formats"] as? [String] else { return }
        formats = list
        formatsLoaded(list)
    }

    /// The page may only navigate within Pocket's own scheme.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(LocalScheme.allowsNavigation(to: action.request.url) ? .allow : .cancel)
    }
}
