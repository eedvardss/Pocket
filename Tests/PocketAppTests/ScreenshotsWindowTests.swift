import AppKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// Drives the Screenshots window's model against synthetic screenshots in a temporary folder,
/// with its own defaults and index, and renders the window. Set POCKET_RENDER_OUT to save PNGs.
@MainActor
final class ScreenshotsWindowTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-shots-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary.appendingPathComponent("shots"), withIntermediateDirectories: true)
        root = URL(fileURLWithPath: realpath(temporary.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? temporary.path)
        suite = "pocket-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.set(root.appendingPathComponent("shots").path, forKey: ScreenshotLibrary.Keys.folderOverride)
        defaults.set(root.appendingPathComponent("data").path, forKey: ScreenshotLibrary.Keys.dataOverride)
        defaults.set(false, forKey: ScreenshotLibrary.Keys.useModel)
        defaults.set(false, forKey: ScreenshotLibrary.Keys.clipboard)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ title: String?, _ lines: [String]) throws {
        let url = root.appendingPathComponent("shots").appendingPathComponent(name)
        try SyntheticScreenshotImage.png(title: title, lines: lines).write(to: url)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testReadsExistingScreenshotsSearchesAndNeverRenamesByDefault() async throws {
        try write("Screenshot 2026-11-20 at 09.14.02.png", "Xcode", ["No such module 'Alamofire'", "Build failed"])
        try write("Screenshot 2026-11-22 at 12.05.44.png", "Swedbank", ["Maksājuma uzdevums", "Saņēmējs: SIA Piemērs"])
        try write("Screenshot 2026-11-23 at 21.31.09.png", "Calendar", ["Thesis meeting with supervisor", "Thursday, 4 December"])
        let library = ScreenshotLibrary(defaults: defaults)
        XCTAssertFalse(library.enabled, "off until turned on")
        XCTAssertFalse(library.autoRename, "renaming is off by default")
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "setup")

        library.enable()
        try await waitUntil { library.unindexedCount == 3 }
        XCTAssertEqual(library.unindexedCount, 3, "screenshots from before are offered, not read silently")
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "banner")

        library.indexExisting()
        try await waitUntil { library.totalCount == 3 && library.indexing == nil }
        XCTAssertEqual(library.totalCount, 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("shots").path).sorted()
        XCTAssertEqual(names.filter { $0.hasPrefix("Screenshot ") }.count, 3, "existing screenshots keep their names")
        XCTAssertEqual(Set(library.entries.compactMap(\.suggestedName)),
                       ["xcode-no-such-module-alamofire-error", "swedbank-maksajuma-uzdevums", "thesis-meeting-supervisor"])

        library.query = "kluda maksajuma"
        try await waitUntil { library.entries.count != 3 }
        XCTAssertTrue(library.entries.isEmpty, "every word must match")
        library.query = "maksājuma"
        try await waitUntil { library.entries.count == 1 }
        XCTAssertEqual(library.entries.first?.suggestedName, "swedbank-maksajuma-uzdevums")
        library.query = "thes"
        try await waitUntil { library.entries.first?.suggestedName == "thesis-meeting-supervisor" }
        XCTAssertEqual(library.entries.count, 1)
        library.query = ""
        try await waitUntil { library.entries.count == 3 }

        try await render(ScreenshotsView(library: library, quickLook: { _ in }, selection: library.entries.first?.id), "grid")
        try await render(ScreenshotsView(library: library, quickLook: { _ in }, layout: .list), "list")
        try await render(ScreenshotsSettings(library: library).frame(width: 380), "settings", size: CGSize(width: 380, height: 520))
        var pictured = try XCTUnwrap(library.entries.first)
        pictured.caption = "A red circle on a blue background."
        pictured.nameSource = "model"
        try await render(ScreenshotDetail(entry: pictured, library: library, quickLook: { _ in }), "detail", size: CGSize(width: 860, height: 110))

        // Pausing stops new screenshots from being read.
        library.setPaused(true)
        try await Task.sleep(for: .milliseconds(300))
        try write("Screenshot 2026-11-27 at 16.20.01.png", "Docker", ["Error response from daemon", "port is already allocated"])
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(library.totalCount, 3, "nothing is read while paused")
        XCTAssertTrue(defaults.bool(forKey: ScreenshotLibrary.Keys.paused))
    }

    private func render<V: View>(_ view: V, _ name: String, size: CGSize = CGSize(width: 860, height: 600)) async throws {
        try await Task.sleep(for: .milliseconds(600))
        guard let folder = ProcessInfo.processInfo.environment["POCKET_RENDER_OUT"] else { return }
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(700))
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("screenshots-\(name)-\(dark ? "dark" : "light").png"))
        }
    }
}

/// A fake screenshot image with a title bar and lines of text (no real screenshots are used).
enum SyntheticScreenshotImage {
    static func png(title: String?, lines: [String]) -> Data {
        let size = CGSize(width: 1200, height: 760)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        var y = size.height - 30
        if let title {
            NSColor(white: 0.92, alpha: 1).setFill()
            NSRect(x: 0, y: size.height - 52, width: size.width, height: 52).fill()
            (title as NSString).draw(at: NSPoint(x: 90, y: size.height - 36), withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold)])
            y = size.height - 110
        }
        for line in lines {
            (line as NSString).draw(at: NSPoint(x: 60, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 26)])
            y -= 48
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}
