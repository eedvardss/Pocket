import Foundation
import XCTest
@testable import PocketCore

/// Finding and naming screenshots that still have the name they were saved with. Synthetic files in a
/// temporary "home" folder only; nothing real is touched.
final class UnnamedScreenshotsTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-unnamed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        home = URL(fileURLWithPath: realpath(temporary.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? temporary.path)
    }

    override func tearDownWithError() throws {
        // Give back permissions taken away in a test before cleaning up.
        if let walker = FileManager.default.enumerator(atPath: home.path) {
            for case let path as String in walker {
                chmod(home.appendingPathComponent(path).path, 0o755)
            }
        }
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func file(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: url)
        return url
    }

    func testNamesThatCount() {
        for name in ["Screenshot 2026-11-20 at 09.14.02.png", "Screen Shot 2019-03-01 at 4.05.06 PM.png",
                     "Ekrānuzņēmums 2026-01-05 10.11.12.png", "Screenshot_20231105-123456.png",
                     "Screenshot_2023-11-05-12-34-56-123_com.example.app.jpg", "Screenshot (3).png",
                     "Screenshot 2024-01-02 123456.png", "Screenshot from 2023-05-01 12-34-56.png",
                     "ScreenShot00012.png", "HighresScreenshot00003.png", "screenshot-14.02.33.png", "screenshot-14.02.33-2.png"] {
            XCTAssertTrue(UnnamedScreenshots.isUnnamed(name), name)
        }
        for name in ["xcode-no-such-module-error.png", "Screenshot of the invoice.png", "screenshot.png", "screenshot00012.png",
                     "Screenshot 2026-11-20 at 09.14.02.txt", ".Screenshot 2026-11-20 at 09.14.02.png",
                     "Screenshot 2026-11-20 at 09.14.02.png.icloud", "Screen Recording 2026-11-20 at 09.14.02.mov"] {
            XCTAssertFalse(UnnamedScreenshots.isUnnamed(name), name)
        }
        // macOS in another language marks its screenshots; with a capture time in the name, they count.
        XCTAssertTrue(UnnamedScreenshots.isUnnamed("Bildschirmfoto 2026-11-20 um 09.14.02.png", isScreenCapture: true))
        XCTAssertFalse(UnnamedScreenshots.isUnnamed("Bildschirmfoto 2026-11-20 um 09.14.02.png"))
        XCTAssertFalse(UnnamedScreenshots.isUnnamed("renamed-by-me.png", isScreenCapture: true), "a marked screenshot someone named")
    }

    func testFoldersNeverLookedIn() {
        func excluded(_ path: String) -> Bool { UnnamedScreenshots.isExcluded(home.appendingPathComponent(path), home: home) }
        XCTAssertFalse(excluded("Desktop/Screenshot 2026-11-20 at 09.14.02.png"))
        XCTAssertFalse(excluded("Pictures/Phone/DCIM/Screenshots/Screenshot_20231105-123456.png"))
        for path in ["Library/Caches/Screenshot_20231105-1.png", ".Trash/Screenshot (1).png", ".hidden/Screenshot (1).png",
                     "Code/app/node_modules/pkg/Screenshot (1).png", "Code/app/.build/Screenshot (1).png",
                     "Library/Developer/Xcode/DerivedData/x/Screenshot (1).png", "Games/Proj/Intermediate/Screenshot (1).png",
                     "py/lib/site-packages/x/Screenshot (1).png", "Applications/Tool.app/Contents/Screenshot (1).png",
                     "Work/Primum/Screenshot (1).png", "Work/clients/COSTPOCKET-old/Screenshot (1).png",
                     "Docs/primumNotes/Screenshot (1).png"] {
            XCTAssertTrue(excluded(path), path)
        }
        XCTAssertTrue(UnnamedScreenshots.isExcluded(URL(fileURLWithPath: "/tmp/elsewhere/Screenshot (1).png"), home: home),
                      "only inside the home folder")
    }

    func testScanFindsThemAndGroupsByFolder() throws {
        try file("Desktop/Screenshot 2026-11-20 at 09.14.02.png")
        try file("Desktop/Screenshot 2026-11-21 at 10.00.00.png")
        try file("Desktop/already-named.png")
        try file("Downloads/Screenshot (2).png")
        for index in 0..<55 { try file("Backup/Pictures/Screenshot_20231105-\(1000 + index).png") }
        try file("Old phone/DCIM/Screenshots/Screenshot_20220101-0001.jpg")
        try file("Library/Screenshot (9).png")
        try file("Code/node_modules/Screenshot (9).png")
        try file("Clients/costpocket/Screenshot (9).png")

        let found = UnnamedScreenshots.scan(home, home: home)
        XCTAssertEqual(found.count, 2 + 1 + 55 + 1)
        let folders = UnnamedScreenshots.folders(found)
        XCTAssertEqual(folders.map(\.name), ["Pictures", "Desktop", "Downloads", "Screenshots"])
        XCTAssertEqual(folders.map(\.count), [55, 2, 1, 1])
        XCTAssertEqual(folders.map(\.checkedByDefault), [false, true, true, false], "big folders and phone backups start unchecked")
    }

    func testWalkStaysOutOfProtectedFoldersItWasNotAllowedInto() throws {
        try file("Desktop/Screenshot (1).png")
        try file("Documents/Phone/DCIM/Screenshots/Screenshot_20220101-0001.jpg")
        try file("Pictures/Screenshot (2).png")
        // Downloads doesn't exist here: looking in it fails, as when macOS says no.
        let access = UnnamedScreenshots.requestAccess(home: home)
        XCTAssertEqual(access["Desktop"], .granted)
        XCTAssertEqual(access["Documents"], .granted)
        XCTAssertEqual(access["Downloads"], .denied)

        let all = UnnamedScreenshots.scanAllowed(home: home, access: access)
        XCTAssertEqual(Set(all.map(\.lastPathComponent)), ["Screenshot (1).png", "Screenshot_20220101-0001.jpg", "Screenshot (2).png"])
        let notDocuments = UnnamedScreenshots.scanAllowed(home: home, access: ["Desktop": .granted, "Documents": .denied])
        XCTAssertEqual(Set(notDocuments.map(\.lastPathComponent)), ["Screenshot (1).png", "Screenshot (2).png"],
                       "never looks inside a protected folder it wasn't allowed into")
        let nothingAllowed = UnnamedScreenshots.scanAllowed(home: home, access: [:])
        XCTAssertEqual(nothingAllowed.map(\.lastPathComponent), ["Screenshot (2).png"], "unknown counts as not allowed")
    }

    /// The user's real folder layout (synthetic files): every one is found, none is excluded by mistake.
    func testRealFolderShapesAreAllFound() throws {
        let paths = [
            "Documents/Codex/2026-05-12/do-you-see-the-connected-redmi/recovered-redmi-13/DCIM/Screenshots/Screenshot_2024-03-01-12-34-56-789_com.example.jpg",
            "Downloads/_Organized/Backups and Exports/Takeout-16/My Activity/Gemini Apps/Screenshot 2024-01-02 123456.png",
            "Documents/Game/Saved/Screenshots/MacEditor/ScreenShot00000.png",
            "Downloads/Screenshot 2024-05-06 101112.png",
            "Documents/Fluxion/Fluxion/img/bookshelf/Screenshot from 2023-07-08 09-10-11.png",
        ]
        for path in paths {
            try file(path)
            XCTAssertFalse(UnnamedScreenshots.isExcluded(home.appendingPathComponent(path), home: home), path)
        }
        // Build output and caches next to them are skipped.
        try file("Documents/Codex/app/build/outputs/Screenshot (1).png")
        try file("Documents/Codex/app/.gradle/Screenshot (2).png")
        let found = UnnamedScreenshots.scanAllowed(home: home, access: ["Desktop": .granted, "Documents": .granted, "Downloads": .granted])
        XCTAssertEqual(Set(found.map { String($0.path.dropFirst(home.path.count + 1)) }), Set(paths))
        let folders = UnnamedScreenshots.folders(found)
        XCTAssertEqual(folders.count, 5)
        XCTAssertFalse(folders.first { $0.name == "Screenshots" && $0.url.path.contains("DCIM") }!.checkedByDefault, "phone backup")
    }

    func testWalkIsCapped() throws {
        for index in 0..<30 { try file("Pictures/Screenshot (\(index)).png") }
        XCTAssertLessThan(UnnamedScreenshots.scan(home, home: home, limit: 10).count, 30)
    }

    private static func naming(_ name: String, _ source: ScreenshotReading.NameSource = .model) -> ScreenshotReading.Naming {
        ScreenshotReading.Naming(name: name, source: source, caption: "")
    }

    func testNamingRenamesInPlaceAvoidsCollisionsAndUndoes() async throws {
        let a = try file("Desktop/Screenshot 2026-11-20 at 09.14.02.png")
        let b = try file("Desktop/Screenshot_20231105-123456.png")
        let c = try file("Pictures/Screenshot (3).png")
        let d = try file("Pictures/Screenshot (4).png")
        // A file already has the name the first would get: it must not be overwritten.
        let existing = try file("Desktop/garden-plan.png")
        try Data("keep me".utf8).write(to: existing)
        let log = RenameLog(url: home.appendingPathComponent("renames.jsonl"))
        let names = [a.lastPathComponent: "garden plan", b.lastPathComponent: "garden plan",
                     c.lastPathComponent: "bus timetable", d.lastPathComponent: "date only"]
        var reports: [UnnamedScreenshots.Progress] = []
        let lock = NSLock()
        let result = await UnnamedScreenshots.name([a, b, c, d], log: log, reader: { _ in [] }, namer: { url, _, _ in
            let name = names[url.lastPathComponent] ?? "x"
            return Self.naming(name, name == "date only" ? .date : .model)
        }, shouldPause: { false }, progress: { progress in lock.withLock { reports.append(progress) } })

        XCTAssertEqual(result.done, 4)
        XCTAssertEqual(result.renamed, 3)
        XCTAssertTrue(result.finished)
        XCTAssertEqual(result.files, [a, b, c, d], "every file of the run, in order")
        XCTAssertEqual(result.results.map(\.original), [a, b, c, d])
        XCTAssertEqual(result.results.map { $0.renamed?.lastPathComponent }, ["garden-plan-2.png", "garden-plan-3.png", "bus-timetable.png", nil])
        XCTAssertEqual(result.results.map(\.note), [nil, nil, nil, "kept: no better name"])
        XCTAssertEqual(reports.filter { $0.current != nil }.map(\.current), [a, b, c, d], "each file is reported while it's named")
        XCTAssertEqual(reports.last?.done, 4)
        let desktop = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Desktop").path).sorted()
        XCTAssertEqual(desktop, ["garden-plan-2.png", "garden-plan-3.png", "garden-plan.png"])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep me", "never overwritten")
        let pictures = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Pictures").path).sorted()
        XCTAssertEqual(pictures, ["Screenshot (4).png", "bus-timetable.png"], "a date alone isn't a better name")
        XCTAssertEqual(log.records().count, 3, "every rename is logged")

        // Restore Original Names puts them all back.
        let restored = ScreenshotRenamer.restoreAll(log: log)
        XCTAssertEqual(restored.restored.count, 3)
        for url in [a, b, c, d, existing] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent) }
    }

    func testFolderWithoutPermissionIsReportedNotFailed() async throws {
        let locked = try file("Documents/Screenshot (1).png")
        let open = try file("Desktop/Screenshot (2).png")
        // No write permission, as when macOS hasn't let Pocket into Documents.
        XCTAssertEqual(chmod(locked.deletingLastPathComponent().path, 0o555), 0)
        let log = RenameLog(url: home.appendingPathComponent("renames.jsonl"))
        let result = await UnnamedScreenshots.name([locked, open], log: log, reader: { _ in [] },
                                                   namer: { _, _, _ in Self.naming("bus timetable") }, shouldPause: { false })
        XCTAssertEqual(result.needsAccess, [locked.deletingLastPathComponent().path])
        XCTAssertEqual(result.results.first?.note, "needs access")
        XCTAssertEqual(result.renamed, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: locked.path), "left alone")
    }

    func testUndoPutsBackOneRunsNames() async throws {
        let first = try file("Desktop/Screenshot (1).png")
        let second = try file("Desktop/Screenshot (2).png")
        let named = try file("Desktop/my-own-name.png")
        let log = RenameLog(url: home.appendingPathComponent("renames.jsonl"))
        // An earlier rename from elsewhere stays on the log.
        try log.append(RenameLog.Record(date: Date(), from: "/elsewhere/a.png", to: "/elsewhere/b.png"))
        let names = [first.lastPathComponent: "bus timetable", second.lastPathComponent: "garden plan"]
        let run = await UnnamedScreenshots.name([first, second, named], log: log, reader: { _ in [] }, namer: { url, _, _ in
            Self.naming(names[url.lastPathComponent] ?? "something new")
        }, shouldPause: { false })
        XCTAssertEqual(run.results.last?.note, "kept: already named", "a file that already has a name of its own is left")
        XCTAssertEqual(run.renames.count, 2)

        // Someone made a new file with one of the old names meanwhile: that one stays renamed.
        let renamedSecond = try XCTUnwrap(run.results[1].renamed)
        try Data("new".utf8).write(to: second)
        XCTAssertEqual(UnnamedScreenshots.undo(run.renames, log: log), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedSecond.path), "never overwrites the new file")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "new")
        XCTAssertEqual(log.records().map(\.to), ["/elsewhere/b.png", renamedSecond.path], "only what was put back leaves the log")
    }

    func testCloudOnlyFilesAreSkipped() {
        XCTAssertEqual(UnnamedScreenshots.access(home.appendingPathComponent("Screenshot (1).png.icloud")), .skip)
    }

    func testStopsWhenCancelled() async throws {
        let files = try (0..<5).map { try file("Desktop/Screenshot (\($0)).png") }
        let log = RenameLog(url: home.appendingPathComponent("renames.jsonl"))
        let task = Task {
            await UnnamedScreenshots.name(files, log: log, reader: { _ in [] }, namer: { _, _, _ in
                try? await Task.sleep(for: .milliseconds(200))
                return Self.naming("slow")
            }, shouldPause: { false })
        }
        try await Task.sleep(for: .milliseconds(250))
        task.cancel()
        let result = await task.value
        XCTAssertLessThan(result.renamed, 5)
    }
}
