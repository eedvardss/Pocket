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
        // As after allowing Pocket into Desktop, Documents and Downloads (the Find row is rendered at the end).
        let allowed: [String: UnnamedScreenshots.FolderAccess] = ["Desktop": .granted, "Documents": .granted, "Downloads": .granted]
        library.previewUnnamed([], access: allowed)
        try await waitUntil { library.unindexedCount == 3 }
        XCTAssertEqual(library.unindexedCount, 3, "screenshots from before are offered, not read silently")
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "2 earlier screenshots")

        library.indexExisting()
        try await waitUntil { library.totalCount == 3 && library.indexing == nil && library.unindexedCount == 0 }
        XCTAssertEqual(library.totalCount, 3)
        XCTAssertEqual(library.unindexedCount, 0, "nothing is left over from before once they're all read")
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

        // A clipboard screenshot Pocket named: in the list with the rest, searchable by its text; ↩ copies it.
        try FileManager.default.createDirectory(at: library.clipboardFolder, withIntermediateDirectories: true)
        let clip = library.clipboardFolder.appendingPathComponent("bus-timetable-to-riga.png")
        try SyntheticScreenshotImage.png(title: "Timetable", lines: ["Bus 22 to Riga", "Departs 14:05 from stop 3"]).write(to: clip)
        library.addClipboardScreenshotForTesting(ClipboardScreenshotNamer.Result(
            name: "bus-timetable-to-riga", file: clip, source: .model, text: "Bus 22 to Riga\nDeparts 14:05 from stop 3",
            caption: "A bus timetable.", rewritten: true))
        try await waitUntil { library.totalCount == 4 }
        XCTAssertEqual(library.totalCount, 4)
        let clipEntry = try XCTUnwrap(library.entries.first { $0.path == clip.path })
        XCTAssertTrue(library.isClipboardScreenshot(clipEntry))
        XCTAssertFalse(library.entries.filter { $0.path != clip.path }.contains(where: library.isClipboardScreenshot))
        library.query = "riga departs"
        try await waitUntil { library.entries.count == 1 }
        XCTAssertEqual(library.entries.first?.path, clip.path)
        library.query = ""
        try await waitUntil { library.entries.count == 4 }
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "12 with a clipboard screenshot")

        // Unnamed screenshots elsewhere (synthetic folders; nothing is looked for or renamed here).
        let base = URL(fileURLWithPath: "/Users/someone")
        func files(_ folder: String, _ count: Int) -> [URL] {
            (0..<count).map { base.appendingPathComponent(folder).appendingPathComponent("Screenshot_2023110\($0 % 9)-\(1000 + $0).png") }
        }
        let folders = UnnamedScreenshots.folders(files("Pictures/Old phone/DCIM/Screenshots", 257) + files("Takeout/Photos", 8)
            + files("Projects/Game/Saved/Screenshots", 6) + files("Downloads", 2) + files("Notes/img", 1))
        XCTAssertEqual(folders.filter(\.checkedByDefault).map(\.count), [8, 6, 2, 1], "the phone backup starts unchecked")
        library.previewUnnamed(folders)
        XCTAssertEqual(library.chosenFiles.count, 17)
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "7 name unnamed")
        library.previewUnnamed(folders, needsAccess: [base.appendingPathComponent("Downloads").path])
        try await render(ScreenshotsView(library: library, quickLook: { _ in }, selection: folders.count, showingUnnamed: true),
                         "8 choose folders", light: true)
        // A naming run, file by file (synthetic screenshots in the test's folder, renamed only in this preview).
        let elsewhere = root.appendingPathComponent("Pictures/Old phone")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let newNames = ["bus-timetable-riga", "garden-plan-spring", "bank-transfer-form", "flight-checkin", "recipe-apple-pie",
                        "train-delay-notice", "concert-tickets", "map-old-town", "wifi-password-cafe", "receipt-hardware-store",
                        "weather-weekend", "chat-about-dinner", "parcel-tracking", "calendar-december", "error-printer-offline",
                        "invoice-garden-supplies", "photo-of-bunnies", "meeting-notes-thursday"]
        var originals: [URL] = [], renamed: [URL] = []
        for (index, name) in newNames.enumerated() {
            let original = elsewhere.appendingPathComponent("Screenshot_20231105-1\(String(format: "%05d", index * 731)).png")
            let new = elsewhere.appendingPathComponent(name + ".png")
            let picture = SyntheticScreenshotImage.png(title: ["Calendar", "Notes", "Timetable"][index % 3], lines: [name.replacingOccurrences(of: "-", with: " ")])
            try picture.write(to: original)
            try picture.write(to: new)
            originals.append(original)
            renamed.append(new)
        }
        for url in originals + renamed { _ = await ThumbnailCache.shared.image(for: url, size: CGSize(width: 96, height: 64)) }
        func result(_ index: Int) -> UnnamedScreenshots.FileResult {
            switch index {
            case 4: UnnamedScreenshots.FileResult(original: originals[index], note: "couldn't read")
            case 11: UnnamedScreenshots.FileResult(original: originals[index], note: "kept: already named")
            default: UnnamedScreenshots.FileResult(original: originals[index], renamed: renamed[index])
            }
        }
        let running = UnnamedScreenshots.Progress(done: 7, total: 18, renamed: 6, files: originals, results: (0..<7).map(result),
                                                  current: originals[7])
        library.previewUnnamed(folders, naming: running)
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "9 naming")
        let done = UnnamedScreenshots.Progress(done: 18, total: 18, renamed: 16, files: originals, results: (0..<18).map(result),
                                               finished: true)
        library.previewUnnamed(folders, naming: done)
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "13 renamed")
        library.dismissNamingResults()
        XCTAssertNil(library.naming, "closing the window clears a finished run's list")
        library.previewUnnamed(folders, naming: running)
        library.dismissNamingResults()
        XCTAssertNotNil(library.naming, "a run still going keeps its list")
        // Before Pocket may look in Documents and Downloads (Spotlight hides them until then), and refused.
        library.previewUnnamed([], access: [:])
        XCTAssertTrue(library.canLookFurther)
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "10 find unnamed")
        library.previewUnnamed([], access: ["Desktop": .granted, "Documents": .denied, "Downloads": .denied])
        XCTAssertEqual(library.deniedFolders, ["Documents", "Downloads"])
        try await render(ScreenshotsView(library: library, quickLook: { _ in }), "11 not allowed")
        library.previewUnnamed([], access: allowed)
        try writeOverview()

        // Pausing stops new screenshots from being read.
        library.setPaused(true)
        try await Task.sleep(for: .milliseconds(300))
        try write("Screenshot 2026-11-27 at 16.20.01.png", "Docker", ["Error response from daemon", "port is already allocated"])
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(library.totalCount, 4, "nothing is read while paused (3 files and the clipboard screenshot)")
        XCTAssertTrue(defaults.bool(forKey: ScreenshotLibrary.Keys.paused))
    }

    /// The README's picture: a few everyday screenshots, named and searchable. Runs with POCKET_README_OUT.
    func testReadmeRender() async throws {
        guard ProcessInfo.processInfo.environment["POCKET_README_OUT"] != nil else { return }
        try write("Screenshot 2026-11-20 at 09.14.02.png", "Xcode", ["No such module 'Alamofire'", "Build failed"])
        try write("Screenshot 2026-11-21 at 18.40.10.png", "Recipes", ["Lemon pasta for two", "Zest one lemon, then toss with butter"])
        try write("Screenshot 2026-11-22 at 12.05.44.png", "Boarding pass", ["Flight to Lisbon", "Gate B12, boarding 14:35"])
        try write("Screenshot 2026-11-23 at 21.31.09.png", "Calendar", ["Design review with the team", "Thursday, 4 December"])
        let library = ScreenshotLibrary(defaults: defaults)
        library.enable()
        library.previewUnnamed([], access: ["Desktop": .granted, "Documents": .granted, "Downloads": .granted])
        try await waitUntil { library.unindexedCount == 4 }
        library.indexExisting()
        try await waitUntil { library.totalCount == 4 && library.indexing == nil && library.unindexedCount == 0 }
        try await Task.sleep(for: .milliseconds(300))
        for entry in library.entries {
            _ = await ThumbnailCache.shared.image(for: entry.url, size: CGSize(width: 96, height: 64))
        }
        try SpotlightRendering.readme("screenshots", ScreenshotsView(library: library, quickLook: { _ in }))
    }

    private var rendered: [(name: String, url: URL)] = []

    /// Offscreen only (see SpotlightRendering); thumbnails are made first, as the window would by now.
    private func render(_ view: ScreenshotsView, _ name: String, light: Bool = false) async throws {
        try await Task.sleep(for: .milliseconds(300))
        let library = view.library
        for entry in library.entries {
            let thumbnail = await ThumbnailCache.shared.image(for: entry.url, size: CGSize(width: 96, height: 64))
            XCTAssertNotNil(thumbnail, "the window's own thumbnail path makes a thumbnail for \(entry.fileName)")
        }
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

/// A fake screenshot of an app window: title bar with traffic lights, a coloured sidebar or header, and
/// lines of text large enough to read (no real screenshots are used). The look depends on the app title.
enum SyntheticScreenshotImage {
    static func png(title: String?, lines: [String]) -> Data {
        let size = CGSize(width: 1200, height: 760)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let dark = title == "Docker"
        let accent: NSColor = switch title {
        case "Xcode": NSColor(calibratedRed: 0.16, green: 0.45, blue: 0.95, alpha: 1)
        case "Calendar": NSColor(calibratedRed: 0.93, green: 0.27, blue: 0.24, alpha: 1)
        case "Docker": NSColor(calibratedRed: 0.11, green: 0.55, blue: 0.93, alpha: 1)
        default: NSColor(calibratedRed: 0.96, green: 0.55, blue: 0.13, alpha: 1)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (dark ? NSColor(white: 0.13, alpha: 1) : NSColor.white).setFill()
        NSRect(origin: .zero, size: size).fill()
        // Title bar, its title where an app's name sits (the naming reads it from there).
        (dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.92, alpha: 1)).setFill()
        NSRect(x: 0, y: size.height - 52, width: size.width, height: 52).fill()
        if let title {
            (title as NSString).draw(at: NSPoint(x: 90, y: size.height - 36),
                                     withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                                                      .foregroundColor: dark ? NSColor.white : NSColor.black])
        }
        // A sidebar of coloured items, and an accent header over the content.
        (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.96, alpha: 1)).setFill()
        NSRect(x: 0, y: 0, width: 220, height: size.height - 52).fill()
        for row in 0..<7 {
            (row == 1 ? accent : (dark ? NSColor(white: 0.3, alpha: 1) : NSColor(white: 0.82, alpha: 1))).setFill()
            NSBezierPath(roundedRect: NSRect(x: 20, y: Int(size.height) - 110 - row * 54, width: 180, height: 34), xRadius: 8, yRadius: 8).fill()
        }
        accent.withAlphaComponent(dark ? 0.35 : 0.15).setFill()
        NSRect(x: 220, y: size.height - 132, width: size.width - 220, height: 80).fill()
        var y = size.height - 112
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 260, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: index == 0 ? 30 : 26, weight: index == 0 ? .bold : .regular),
                .foregroundColor: dark ? NSColor.white : NSColor.black])
            y -= index == 0 ? 90 : 50
        }
        // Some content blocks below the text.
        for block in 0..<3 {
            (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.9, alpha: 1)).setFill()
            NSBezierPath(roundedRect: NSRect(x: 260 + block * 300, y: 60, width: 270, height: 180), xRadius: 14, yRadius: 14).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}
