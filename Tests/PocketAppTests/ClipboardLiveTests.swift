import AppKit
import WebKit
import XCTest
@testable import Pocket
import PocketCore

/// End to end on the real clipboard: shows a test window, takes a silent clipboard screenshot of it with
/// `screencapture -c -x`, lets Pocket name it, then pastes into a WebKit page. The clipboard is saved in
/// memory first and put back afterwards. Runs only with POCKET_LIVE_CLIPBOARD set.
@MainActor
final class ClipboardLiveTests: XCTestCase {
    final class Paste: NSObject, WKScriptMessageHandler {
        var result: String?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { result = "\(message.body)" }
    }

    func testClipboardScreenshotsPasteAsNamedFiles() async throws {
        guard ProcessInfo.processInfo.environment["POCKET_LIVE_CLIPBOARD"] != nil else { throw XCTSkip("set POCKET_LIVE_CLIPBOARD to run") }
        let board = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        defer {
            board.clearContents()
            let items = saved.map { pairs -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { board.writeObjects(items) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // Where "Finder" pastes go in this test (a temporary folder, not the user's).
        let pasteTarget = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pocket-finder-paste-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: pasteTarget, withIntermediateDirectories: true)
        let realTarget = URL(fileURLWithPath: realpath(pasteTarget.path, nil).map { defer { free($0) }; return String(cString: $0) }!)
        defer { try? FileManager.default.removeItem(at: realTarget) }

        let namer = ClipboardScreenshotNamer(pasteboard: board, folder: folder, pasteRoots: [realTarget], pasteWindow: 30)
        var results: [ClipboardScreenshotNamer.Result] = []
        var renamedCopies: [(URL, URL)] = []
        namer.onNamed = { results.append($0) }
        namer.onRenamedCopies = { renamedCopies += $0 }
        namer.start()
        defer { namer.stop() }

        let scenes: [(String, (NSView) -> Void)] = [
            ("Xcode error", { view in Self.text(view, ["Xcode", "ViewController.swift", "No such module 'Alamofire'", "Build failed"]) }),
            ("Flight booking", { view in Self.text(view, ["Flight booking confirmation", "Riga (RIX) to Stockholm (ARN)", "Departure 07:15, 3 December"]) }),
            ("Red circle, no text", { view in
                let circle = NSView(frame: NSRect(x: 230, y: 70, width: 260, height: 260))
                circle.wantsLayer = true
                circle.layer?.backgroundColor = NSColor.systemRed.cgColor
                circle.layer?.cornerRadius = 130
                view.layer?.backgroundColor = NSColor.systemBlue.cgColor
                view.addSubview(circle)
            }),
        ]
        var report: [String] = []
        for (title, build) in scenes {
            let screen = NSScreen.main!.frame
            let frame = NSRect(x: screen.midX - 360, y: screen.midY - 200, width: 720, height: 400)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.level = .floating
            let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.white.cgColor
            build(view)
            window.contentView = view
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(500))

            // screencapture -R takes top-left-based points.
            let rect = "\(Int(frame.minX)),\(Int(screen.maxY - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-c", "-x", "-R", rect]
            let before = results.count
            let renamedBefore = renamedCopies.count
            try capture.run()
            capture.waitUntilExit()
            let captured = Date()
            // Either still the plain screenshot, or Pocket has already added its file (it can be that quick).
            XCTAssertTrue(ClipboardScreenshots.isScreenshot(board) || board.types?.contains(ClipboardScreenshots.markerType) == true,
                          "\(title): macOS's clipboard screenshot is recognised")
            // A file is on the clipboard almost at once, under a temporary name.
            var temporary: URL?
            for _ in 0..<100 where temporary == nil {
                temporary = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
                if temporary == nil { try await Task.sleep(for: .milliseconds(10)) }
            }
            let fileDelay = Date().timeIntervalSince(captured)
            let early = try XCTUnwrap(temporary, "\(title): a file appears on the clipboard")
            // Finder copies the clipboard's file into a folder, as Paste does, before the name is ready.
            let script = "tell application \"Finder\" to duplicate (the clipboard as «class furl») to (POSIX file \"\(realTarget.path)\" as alias)"
            let finder = Process()
            finder.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            finder.arguments = ["-e", script]
            try finder.run()
            finder.waitUntilExit()
            let pastedEarly = (try? FileManager.default.contentsOfDirectory(atPath: realTarget.path)) ?? []
            for _ in 0..<200 where results.count == before { try await Task.sleep(for: .milliseconds(50)) }
            for _ in 0..<60 where renamedCopies.count == renamedBefore { try await Task.sleep(for: .milliseconds(100)) }
            window.orderOut(nil)
            let result = try XCTUnwrap(results.last, "\(title) was named")
            XCTAssertTrue(result.rewritten)
            XCTAssertFalse(result.name.hasPrefix("screenshot-"), "\(title) got a real name: \(result.name)")

            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            XCTAssertEqual(urls.first?.lastPathComponent, result.name + ".png")
            XCTAssertNotNil(NSImage(pasteboard: board), "apps that want the image still get it")
            let web = try await pasteIntoWebKit()
            XCTAssertTrue(web.contains(result.name + ".png"), web)
            let finderPasted = pastedEarly.first { $0.contains(early.deletingPathExtension().lastPathComponent) } ?? "nothing"
            let renamedTo = renamedCopies.dropFirst(renamedBefore).first?.1.lastPathComponent ?? "not renamed"
            XCTAssertTrue(FileManager.default.fileExists(atPath: realTarget.appendingPathComponent(renamedTo).path), "\(title): the Finder copy was renamed in place")
            report.append(String(format: "| %@ | %.2f s | %@ | %@ → %@ | %@.png | %@ | %.2f s | %@ |", title, fileDelay, early.lastPathComponent,
                                 finderPasted, renamedTo, result.name, result.source.rawValue, result.seconds, web))
        }
        let text = "| screenshot | file on clipboard after | temporary name | Finder copy, renamed in place | name on clipboard | named from | naming took | WebKit paste after naming |\n|---|---|---|---|---|---|---|---|\n" + report.joined(separator: "\n")
        print("LIVE\n" + text)
        if let out = ProcessInfo.processInfo.environment["POCKET_LIVE_CLIPBOARD_OUT"] { try text.write(toFile: out, atomically: true, encoding: .utf8) }
    }

    private static func text(_ view: NSView, _ lines: [String]) {
        for (index, line) in lines.enumerated() {
            let label = NSTextField(labelWithString: line)
            label.font = .systemFont(ofSize: index == 0 ? 30 : 24, weight: index == 0 ? .bold : .regular)
            label.textColor = .black
            label.frame = NSRect(x: 40, y: 330 - index * 60, width: 660, height: 40)
            view.addSubview(label)
        }
    }

    /// Pastes the clipboard into a WebKit page (Safari's engine) and returns what its paste event saw.
    private func pasteIntoWebKit() async throws -> String {
        let paste = Paste()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(paste, name: "out")
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200), configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        web.loadHTMLString("""
            <div id=t contenteditable>x</div><script>document.getElementById('t').focus();
            document.addEventListener('paste', e => { window.webkit.messageHandlers.out.postMessage(
              [...e.clipboardData.files].map(f => f.name + ' (' + f.type + ')').join(', ') || 'no files'); e.preventDefault(); });</script>
            """, baseURL: nil)
        try await Task.sleep(for: .seconds(1))
        window.makeFirstResponder(web)
        web.perform(#selector(NSText.paste(_:)), with: nil)
        for _ in 0..<40 where paste.result == nil { try await Task.sleep(for: .milliseconds(100)) }
        return paste.result ?? "no paste event"
    }
}
