import AppKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// Drives the Screenshots window's model against synthetic screenshots in a temporary folder,
/// with its own defaults and index, and renders the window offscreen (POCKET_DESIGN_OUT).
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
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "1 turn on")

        library.enable()
        try await waitUntil { library.unindexedCount == 3 }
        XCTAssertEqual(library.unindexedCount, 3, "screenshots from before are offered, not read silently")
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "2 earlier screenshots")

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

        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "3 screenshots", light: true)
        library.query = "thes"
        try await waitUntil { library.entries.count == 1 }
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "4 search")
        library.query = "nothing like this"
        try await waitUntil { library.entries.isEmpty }
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "5 no match")
        library.query = ""
        try await waitUntil { library.entries.count == 3 }
        try await render(ScreenshotsView(library: library, quickLook: { _ in }, showingSettings: true), "6 settings")
        try writeOverview()

        // Pausing stops new screenshots from being read.
        library.setPaused(true)
        try await Task.sleep(for: .milliseconds(300))
        try write("Screenshot 2026-11-27 at 16.20.01.png", "Docker", ["Error response from daemon", "port is already allocated"])
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(library.totalCount, 3, "nothing is read while paused")
        XCTAssertTrue(defaults.bool(forKey: ScreenshotLibrary.Keys.paused))
    }

    private var rendered: [(name: String, url: URL)] = []

    /// Offscreen only (see SpotlightRendering); thumbnails are made first, as the window would by now.
    private func render(_ view: ScreenshotsView, _ name: String, light: Bool = false) async throws {
        try await Task.sleep(for: .milliseconds(300))
        let library = view.library
        for entry in library.entries { _ = await ThumbnailCache.shared.image(for: entry.url, size: CGSize(width: 96, height: 64)) }
        XCTAssertEqual(SpotlightRendering.size(view).width, Spot.width, accuracy: 0.5, name)
        guard let folder = try SpotlightRendering.folder("Screenshots") else { return }
        for dark in light ? [true, false] : [true] {
            let url = folder.appendingPathComponent("\(name), \(dark ? "dark" : "light").png")
            try SpotlightRendering.render(view, dark: dark, to: url)
            rendered.append((dark ? name : "\(name) (light)", url))
        }
        SpotlightRendering.assertNothingOnScreen()
    }

    private func writeOverview() throws {
        guard let folder = try SpotlightRendering.folder("Screenshots") else { return }
        try SpotlightRendering.overview("Screenshots", rendered, to: folder.appendingPathComponent("Overview.png"))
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
