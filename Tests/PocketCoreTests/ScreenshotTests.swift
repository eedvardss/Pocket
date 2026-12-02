import AppKit
import Foundation
import SQLite3
import XCTest
@testable import PocketCore

/// Draws a fake screenshot: a window with a title bar and lines of text. No real screenshots are used.
enum SyntheticScreenshot {
    static func png(title: String?, lines: [String], size: CGSize = CGSize(width: 1200, height: 760), dark: Bool = false) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
        NSRect(origin: .zero, size: size).fill()
        let ink = dark ? NSColor.white : NSColor.black
        var y = size.height - 30
        if let title {
            NSColor(white: dark ? 0.2 : 0.92, alpha: 1).setFill()
            NSRect(x: 0, y: size.height - 52, width: size.width, height: 52).fill()
            (title as NSString).draw(at: NSPoint(x: 90, y: size.height - 36),
                                     withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: ink])
            y = size.height - 110
        }
        for line in lines {
            (line as NSString).draw(at: NSPoint(x: 60, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: ink])
            y -= 46
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// Writes it with a macOS-style name and the screenshot marker, like `screencapture` does.
    @discardableResult
    static func write(to folder: URL, name: String, title: String?, lines: [String], marker: Bool = true) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try png(title: title, lines: lines).write(to: url)
        if marker {
            let value = Data([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30, 0x09, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x01,
                              0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                              0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09])
            _ = value.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, value.count, 0, 0) }
        }
        return url
    }
}

final class ScreenshotNamingTests: XCTestCase {
    func testSlugRules() {
        XCTAssertEqual(ScreenshotNaming.slug("No such module ‘Alamofire’"), "no-such-module-alamofire")
        XCTAssertEqual(ScreenshotNaming.slug("Kļūda: maksājums neizdevās"), "kluda-maksajums-neizdevas", "Latvian accents fold")
        XCTAssertEqual(ScreenshotNaming.slug("Ģērbtuve, ķirbis, ļoti, ņaudēt, šūna, žurka, čipss, īss, ēna, ūdens"),
                       "gerbtuve-kirbis-loti-naudet-suna-zurka")
        XCTAssertEqual(ScreenshotNaming.slug("Ошибка сети"), "osibka-seti", "Cyrillic is transliterated")
        XCTAssertEqual(ScreenshotNaming.slug("Can't connect — try again!!"), "cant-connect-try-again")
        XCTAssertEqual(ScreenshotNaming.slug("one two three four five six seven eight"), "one-two-three-four-five-six")
        XCTAssertLessThanOrEqual(ScreenshotNaming.slug(String(repeating: "verylongword ", count: 20))!.count, ScreenshotNaming.maximumLength)
        XCTAssertNil(ScreenshotNaming.slug("!!! ??? —"))
        XCTAssertNil(ScreenshotNaming.slug(""))
    }

    func testGoodNames() {
        XCTAssertTrue(ScreenshotNaming.isGoodName("xcode-no-such-module-error"))
        XCTAssertFalse(ScreenshotNaming.isGoodName("screenshot"))
        XCTAssertFalse(ScreenshotNaming.isGoodName("error"), "one word says too little")
        XCTAssertFalse(ScreenshotNaming.isGoodName("12-34-56"), "numbers only")
        XCTAssertFalse(ScreenshotNaming.isGoodName("a-b-c-d-e-f-g-h"), "too many words")
        XCTAssertFalse(ScreenshotNaming.isGoodName(nil))
    }

    private func lines(_ texts: [String]) -> [ScreenshotNaming.Line] {
        texts.enumerated().map { ScreenshotNaming.Line(text: $1, confidence: 0.9, box: CGRect(x: 0, y: Double($0) * 0.05, width: 0.5, height: 0.04)) }
    }

    func testFallbackPrefersErrorsAndApps() {
        XCTAssertEqual(ScreenshotNaming.fallbackName(lines: lines(["Xcode", "File Edit View Window Help", "ViewController.swift",
                                                                   "No such module 'Alamofire'", "Line 3"])),
                       "xcode-no-such-module-alamofire-error")
        XCTAssertEqual(ScreenshotNaming.fallbackName(lines: lines(["Terminal", "npm ERR! code ERESOLVE", "npm ERR! Could not resolve dependency"])),
                       "terminal-could-not-resolve-dependency-error")
        XCTAssertEqual(ScreenshotNaming.fallbackName(lines: lines(["Error: Permission denied (publickey)"])), "permission-denied-publickey")
    }

    func testModelNamesMustBeGroundedAndSpecific() {
        let text = "Your order has shipped\nOrder #48213\nArrives Monday"
        XCTAssertTrue(ScreenshotNaming.isPrivacySafe("order-shipped-monday", phrase: "order shipped Monday", text: text))
        XCTAssertFalse(ScreenshotNaming.isPrivacySafe("order-48214-shipped", phrase: "order 48214 shipped", text: text), "a number the text doesn't show")
        XCTAssertTrue(ScreenshotNaming.isPrivacySafe("order-48213-shipped", phrase: "order 48213 shipped", text: text))
        XCTAssertFalse(ScreenshotNaming.isSpecific("invoice-details"))
        XCTAssertTrue(ScreenshotNaming.isSpecific("invoice-number-2026-114"))
    }

    func testFallbackUsesAHeadingOtherwise() {
        XCTAssertEqual(ScreenshotNaming.fallbackName(lines: lines(["Flight booking confirmation", "Riga to Stockholm",
                                                                   "Departure 07:15, 3 December", "Seat 14C"])),
                       "flight-booking-confirmation")
        XCTAssertEqual(ScreenshotNaming.fallbackName(lines: lines(["Maksājuma uzdevums", "Saņēmējs: SIA Piemērs", "Summa 23,40 EUR"])),
                       "maksajuma-uzdevums", "Latvian headings work")
    }

    func testFallbackGivesUpOnTooLittleText() {
        XCTAssertNil(ScreenshotNaming.fallbackName(lines: lines([])))
        XCTAssertNil(ScreenshotNaming.fallbackName(lines: lines(["12:45", "88%", "€ 4,99"])))
        XCTAssertNil(ScreenshotNaming.fallbackName(lines: lines(["File Edit View Window Help"])))
        XCTAssertNil(ScreenshotNaming.fallbackName(lines: [ScreenshotNaming.Line(text: "Something blurry here", confidence: 0.1)]),
                     "low-confidence text is ignored")
    }

    func testFinalFallbackIsTheDate() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Riga")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 16, minute: 37, second: 53))!
        XCTAssertEqual(ScreenshotNaming.dateName(date: date, timeZone: calendar.timeZone), "screenshot-2026-11-26-16-37-53")
        let named = await ScreenshotReading.name(for: [], captured: date, useModel: false)
        XCTAssertEqual(named.source, .date)
        XCTAssertTrue(named.name.hasPrefix("screenshot-2026-11-2"))
    }

    func testReadsMacOSNames() {
        let riga = TimeZone(identifier: "Europe/Riga")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = riga
        let pm = ScreenshotNaming.captureDate(fromName: "Screenshot 2026-11-26 at 4.37.53 PM.png", timeZone: riga)!
        XCTAssertEqual(calendar.component(.hour, from: pm), 16)
        let twentyFour = ScreenshotNaming.captureDate(fromName: "Screenshot 2026-11-26 at 16.37.53.png", timeZone: riga)!
        XCTAssertEqual(pm, twentyFour)
        let midnight = ScreenshotNaming.captureDate(fromName: "Screen Shot 2020-01-02 at 12.05.00 AM.png", timeZone: riga)!
        XCTAssertEqual(calendar.component(.hour, from: midnight), 0)
        XCTAssertTrue(ScreenshotNaming.isSystemName("Screenshot 2026-11-26 at 16.37.53.png"))
        XCTAssertTrue(ScreenshotNaming.isSystemName("Screen Recording 2026-11-26 at 21.31.00.mov"))
        XCTAssertTrue(ScreenshotNaming.isSystemName("Grab 2026-11-26 at 16.37.53.png", customPrefix: "Grab"))
        XCTAssertFalse(ScreenshotNaming.isSystemName("xcode-no-such-module-error.png"))
        XCTAssertFalse(ScreenshotNaming.isSystemName("Screenshot of my essay.png"), "needs the date too")
    }

    func testCollisions() {
        let taken: Set<String> = ["error.png", "error-2.png"]
        XCTAssertEqual(ScreenshotNaming.uniqueFileName("error", extension: "PNG") { taken.contains($0) }, "error-3.png")
        XCTAssertEqual(ScreenshotNaming.uniqueFileName("fresh", extension: "png") { taken.contains($0) }, "fresh.png")
    }
}

final class ScreenshotFilesTests: XCTestCase {
    private var root: URL!
    private var folder: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-shots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Screenshots"), withIntermediateDirectories: true)
        // The temporary folder is reached through a symlink (/var → /private/var); use the real path.
        root = URL(fileURLWithPath: realpath(root.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? root.path)
        folder = root.appendingPathComponent("Screenshots")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testOnlyScreenshotsInTheFolderItselfCount() throws {
        let shot = try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.37.53.png", title: nil, lines: ["Hello"], marker: false)
        let marked = try SyntheticScreenshot.write(to: folder, name: "anything.png", title: nil, lines: ["Hello"], marker: true)
        let other = try SyntheticScreenshot.write(to: folder, name: "holiday.png", title: nil, lines: ["Hello"], marker: false)
        try Data("x".utf8).write(to: folder.appendingPathComponent(".Screenshot 2026-11-26 at 16.37.54.png"))
        let sub = folder.appendingPathComponent("Sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let nested = try SyntheticScreenshot.write(to: sub, name: "Screenshot 2026-11-26 at 16.37.55.png", title: nil, lines: ["Hi"])

        XCTAssertTrue(ScreenshotFolder.isScreenshot(shot, in: folder))
        XCTAssertTrue(ScreenshotFolder.isScreenshot(marked, in: folder), "the screenshot marker counts")
        XCTAssertFalse(ScreenshotFolder.isScreenshot(other, in: folder), "an ordinary image is left alone")
        XCTAssertFalse(ScreenshotFolder.isScreenshot(nested, in: folder), "subfolders are never touched")
        XCTAssertEqual(Set(ScreenshotFolder.screenshots(in: folder).map(\.lastPathComponent)), [shot.lastPathComponent, marked.lastPathComponent])
    }

    func testSettleWaitsForWritesToStop() async {
        // A file that grows for three checks, then stays the same.
        final class Fake: @unchecked Sendable {
            var sizes: [Int64] = [10, 20, 30, 30, 30, 30]
            var calls = 0
            func next() -> ScreenshotFolder.FileState? {
                defer { calls += 1 }
                return ScreenshotFolder.FileState(size: sizes[min(calls, sizes.count - 1)], modified: 1)
            }
        }
        let growing = Fake()
        let settled = await ScreenshotFolder.waitUntilSettled(URL(fileURLWithPath: "/x"), interval: 0.01, stableChecks: 2, timeout: 1,
                                                              state: { _ in growing.next() }, sleep: { _ in })
        XCTAssertTrue(settled)
        XCTAssertEqual(growing.calls, 5, "waited until two checks in a row matched")

        let vanished = await ScreenshotFolder.waitUntilSettled(URL(fileURLWithPath: "/x"), interval: 0.01, timeout: 1, state: { _ in nil }, sleep: { _ in })
        XCTAssertFalse(vanished)

        let empty = await ScreenshotFolder.waitUntilSettled(URL(fileURLWithPath: "/x"), interval: 0.25, timeout: 1,
                                                            state: { _ in ScreenshotFolder.FileState(size: 0, modified: 1) }, sleep: { _ in })
        XCTAssertFalse(empty, "an empty file never counts as finished")
    }

    func testRenameAvoidsCollisionsLogsAndRestores() throws {
        let log = RenameLog(url: root.appendingPathComponent("renames.jsonl"))
        let first = try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.37.53.png", title: nil, lines: ["A"])
        let second = try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.38.10.png", title: nil, lines: ["B"])
        try Data("mine".utf8).write(to: folder.appendingPathComponent("xcode-error.png"))

        let a = try XCTUnwrap(ScreenshotRenamer.rename(first, to: "Xcode error", in: folder, log: log))
        let b = try XCTUnwrap(ScreenshotRenamer.rename(second, to: "xcode-error", in: folder, dateSuffix: "2026-11-26", log: log))
        XCTAssertEqual(a.lastPathComponent, "xcode-error-2.png", "the existing file is never overwritten")
        XCTAssertEqual(b.lastPathComponent, "xcode-error-2026-11-26.png")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("xcode-error.png"), encoding: .utf8), "mine")
        XCTAssertEqual(log.records().count, 2)

        // A name the user chose is never changed.
        XCTAssertNil(try ScreenshotRenamer.rename(a, to: "something else", in: folder, log: log))
        // Nothing outside the folder is ever renamed.
        let elsewhere = try SyntheticScreenshot.write(to: root, name: "Screenshot 2026-11-26 at 16.40.00.png", title: nil, lines: ["C"])
        XCTAssertNil(try ScreenshotRenamer.rename(elsewhere, to: "outside", in: folder, log: log))

        // Restoring: one original name is taken again, so that one is skipped and stays in the log.
        try Data("new".utf8).write(to: second)
        let result = ScreenshotRenamer.restoreAll(log: log)
        XCTAssertEqual(result.restored.count, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertEqual(log.records().map(\.to), [b.path])
    }

    func testIndexSearchesTextAndNamesIgnoringAccents() throws {
        let index = try ScreenshotIndex(url: root.appendingPathComponent("index.sqlite"))
        func entry(_ id: String, _ name: String, _ text: String, _ day: Int) -> ScreenshotIndex.Entry {
            ScreenshotIndex.Entry(id: id, path: folder.appendingPathComponent(name).path, originalName: name, suggestedName: nil,
                                  nameSource: "text", captured: Date(timeIntervalSince1970: Double(day) * 86_400), text: text, width: 10, height: 10)
        }
        try index.upsert(entry("1", "xcode-no-such-module-error.png", "No such module 'Alamofire'", 1))
        try index.upsert(entry("2", "maksajums.png", "Kļūda: maksājums neizdevās", 2))
        try index.upsert(entry("3", "Screenshot 2026-11-26 at 16.37.53.png", "Flight booking confirmation", 3))
        XCTAssertEqual(index.count, 3)
        XCTAssertEqual(index.search("").map(\.id), ["3", "2", "1"], "newest first")
        XCTAssertEqual(index.search("alamo").map(\.id), ["1"], "prefix search in the text")
        XCTAssertEqual(index.search("xcode module").map(\.id), ["1"], "words from the name")
        XCTAssertEqual(index.search("kluda").map(\.id), ["2"], "accents are ignored")
        XCTAssertEqual(index.search("kļūda").map(\.id), ["2"])
        XCTAssertTrue(index.search("nothing-like-this").isEmpty)
        XCTAssertTrue(index.search("\"").count == 3, "quotes can't break the query")

        try index.move(id: "1", to: folder.appendingPathComponent("renamed-thing.png").path)
        XCTAssertEqual(index.search("renamed").map(\.id), ["1"])
        try index.remove(id: "2")
        XCTAssertTrue(index.search("kluda").isEmpty)
        try index.clear()
        XCTAssertEqual(index.count, 0)
        let mode = try FileManager.default.attributesOfItem(atPath: index.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600, "only this user can read the index")
    }

    // MARK: The service, with a fake reader and namer (no Vision, no model)

    private func service(autoRename: Bool, since: Date = Date().addingTimeInterval(-60)) throws -> ScreenshotService {
        let index = try ScreenshotIndex(url: root.appendingPathComponent("index-\(UUID().uuidString).sqlite"))
        return ScreenshotService(
            index: index, log: RenameLog(url: root.appendingPathComponent("log-\(UUID().uuidString).jsonl")), folder: folder,
            settings: .init(autoRename: autoRename), since: since, customPrefix: nil,
            reader: { url in [ScreenshotNaming.Line(text: "Text of \(url.lastPathComponent.prefix(10))")] },
            namer: { _, lines, _, _, _ in
                ScreenshotReading.Naming(name: ScreenshotNaming.fallbackName(lines: lines + [.init(text: "Xcode build failed")]) ?? "x-y",
                                         source: .text, caption: "A test caption about a lighthouse")
            },
            frontmostApp: { nil },
            settle: { _ in true })
    }

    func testSuggestsButDoesNotRenameByDefault() async throws {
        let shot = try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.37.53.png", title: nil, lines: ["A"])
        let service = try service(autoRename: false)
        await service.scan()
        XCTAssertTrue(FileManager.default.fileExists(atPath: shot.path), "the file keeps its name")
        let entry = try XCTUnwrap(service.index.allEntries().first)
        XCTAssertEqual(entry.suggestedName, "xcode-build-failed")
        XCTAssertEqual(entry.path, shot.path)

        // Renaming one on request, then undoing it.
        let renamed = try await service.renameToSuggestion(id: entry.id)
        XCTAssertEqual(renamed?.lastPathComponent, "xcode-build-failed.png")
        let result = await service.restoreOriginalNames()
        XCTAssertEqual(result.restored.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shot.path))
        XCTAssertEqual(service.index.allEntries().first?.path, shot.path, "the index follows the restore")
    }

    func testAutoRenameRenamesOnlyNewScreenshots() async throws {
        let shot = try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.37.53.png", title: nil, lines: ["A"])
        // Watching started after this file was made: it's indexed only when asked, and never renamed.
        let later = try service(autoRename: true, since: Date().addingTimeInterval(60))
        await later.scan()
        XCTAssertEqual(later.index.count, 0)
        let unindexed = await later.unindexedCount()
        XCTAssertEqual(unindexed, 1)
        await later.indexExisting()
        XCTAssertEqual(later.index.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shot.path), "existing screenshots are never renamed")

        let watching = try service(autoRename: true)
        await watching.scan()
        let entry = try XCTUnwrap(watching.index.allEntries().first)
        XCTAssertEqual(entry.url.lastPathComponent, "xcode-build-failed.png")
        XCTAssertFalse(FileManager.default.fileExists(atPath: shot.path))
    }

    func testPausedDoesNothingAndRebuildReadsEverythingAgain() async throws {
        try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.37.53.png", title: nil, lines: ["A"])
        try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.38.53.png", title: nil, lines: ["B"])
        let service = try service(autoRename: false)
        await service.setPaused(true)
        await service.scan()
        XCTAssertEqual(service.index.count, 0, "paused means nothing is read")
        await service.setPaused(false)
        await service.scan()
        XCTAssertEqual(service.index.count, 2)

        // A renamed file in Finder is followed, a deleted one forgotten.
        let first = try XCTUnwrap(service.index.allEntries().last)
        let moved = folder.appendingPathComponent("my own name.png")
        try FileManager.default.moveItem(at: first.url, to: moved)
        await service.scan()
        XCTAssertEqual(service.index.entry(id: first.id)?.path, moved.path)
        try FileManager.default.removeItem(at: moved)
        await service.scan()
        XCTAssertEqual(service.index.count, 1)

        final class Progress: @unchecked Sendable { var last = (0, 0) }
        let progress = Progress()
        await service.rebuild { progress.last = ($0, $1) }
        XCTAssertEqual(service.index.count, 1)
        XCTAssertEqual(progress.last.0, 1)
    }

    // MARK: The real reader, on synthetic screenshots

    func testRecognisesTextInASyntheticScreenshot() throws {
        let url = try SyntheticScreenshot.write(to: folder, name: "Screenshot 2026-11-26 at 16.37.53.png", title: "Xcode",
                                                lines: ["No such module 'Alamofire'", "ViewController.swift"])
        let lines = try ScreenshotReading.recognizeText(at: url)
        let text = lines.map(\.text).joined(separator: " ")
        XCTAssertTrue(text.contains("Alamofire"), text)
        XCTAssertEqual(lines.first?.text, "Xcode", "lines run top to bottom")
        XCTAssertEqual(ScreenshotNaming.fallbackName(lines: lines), "xcode-no-such-module-alamofire-error")
    }
}

/// Names 20 synthetic screenshots end to end (Vision, then the on-device model or the fallback).
/// Prints a before → after table when POCKET_NAMING_REPORT is set; otherwise skipped (slow, needs the model).
final class ScreenshotNamingReport: XCTestCase {
    static let samples: [(String?, [String])] = [
        ("Xcode", ["ViewController.swift", "No such module 'Alamofire'", "Build failed"]),
        ("Terminal", ["npm ERR! code ERESOLVE", "npm ERR! Could not resolve dependency", "npm ERR! peer react@\"^18\""]),
        ("Safari", ["Flight booking confirmation", "Riga (RIX) to Stockholm (ARN)", "Departure 07:15, Wednesday 3 December", "Seat 14C"]),
        ("Swedbank", ["Maksājuma uzdevums", "Saņēmējs: SIA Piemērs", "Summa: 23,40 EUR", "Statuss: izpildīts"]),
        ("Terminal", ["Traceback (most recent call last):", "File \"train.py\", line 42, in <module>", "KeyError: 'learning_rate'"]),
        ("GitHub", ["Pull request #128", "Add dark mode to settings page", "3 files changed, 2 approvals"]),
        ("System Settings", ["Wi-Fi", "Known networks", "Ask to join networks", "Limit IP address tracking"]),
        ("Calendar", ["Thesis meeting with supervisor", "Thursday, 4 December, 14:00–15:00", "Room 2.14"]),
        (nil, ["Your order has shipped", "Order #48213", "Arrives Monday", "Track package"]),
        ("Spotify", ["Discover Weekly", "Your weekly mixtape of fresh music", "30 songs, 2 hr 4 min"]),
        ("Figma", ["Onboarding flow v3", "Frame 12 — Welcome screen", "Comments (4)"]),
        (nil, ["Lekcija atcelta", "Šodienas lekcija Datorarhitektūrā nenotiks", "Nākamā nodarbība pirmdien"]),
        ("Slack", ["#design", "Can we ship the new icons on Friday?", "Thread: 6 replies"]),
        (nil, ["Invoice", "Invoice number 2026-114", "Total due: 120.00 EUR", "Due date: 15 December 2026"]),
        ("Godot", ["Parser Error: Identifier \"speed\" not declared in the current scope.", "player.gd:17"]),
        (nil, ["Ошибка подключения к сети", "Проверьте соединение и попробуйте снова"]),
        ("YouTube", ["How to build a menu bar app in SwiftUI", "128K views • 2 weeks ago"]),
        ("Docker", ["Error response from daemon: port is already allocated", "Bind for 0.0.0.0:5432 failed"]),
        (nil, ["12:45", "88%", "4,99 €"]),
        (nil, []),
    ]

    func testNamingQualityReport() async throws {
        guard ProcessInfo.processInfo.environment["POCKET_NAMING_REPORT"] != nil else { throw XCTSkip("set POCKET_NAMING_REPORT to run") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-naming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var report = "| # | before | picture + text | text rules only | source | caption |\n|---|---|---|---|---|---|\n"
        for (number, sample) in Self.samples.enumerated() {
            let name = String(format: "Screenshot 2026-11-26 at 16.%02d.%02d.png", number / 60 + 10, number % 60)
            let url = try SyntheticScreenshot.write(to: folder, name: name, title: sample.0, lines: sample.1)
            let lines = try ScreenshotReading.recognizeText(at: url)
            let captured = ScreenshotNaming.captureDate(fromName: name)!
            let image = try ScreenshotReading.cgImage(at: url)
            let full = await ScreenshotReading.name(for: lines, image: image, captured: captured)
            let fallback = await ScreenshotReading.name(for: lines, captured: captured, useModel: false)
            report += "| \(number + 1) | \(name) | \(full.name) | \(fallback.name) | \(full.source.rawValue) | \(full.caption) |\n"
        }
        print("NAMING REPORT\n" + report)
        try report.write(toFile: ProcessInfo.processInfo.environment["POCKET_NAMING_REPORT"]!, atomically: true, encoding: .utf8)
    }
}

// MARK: - Screenshots without text

/// Drawings with no words: shapes and colours, an unlabelled chart, a made-up app window.
enum WordlessScreenshot {
    static func png(_ draw: (CGSize) -> Void) -> Data {
        let size = CGSize(width: 1200, height: 760)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(size)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    static let shapes = png { size in
        NSColor.systemBlue.setFill(); NSRect(origin: .zero, size: size).fill()
        NSColor.systemRed.setFill(); NSBezierPath(ovalIn: NSRect(x: 420, y: 160, width: 420, height: 420)).fill()
    }

    static let chart = png { size in
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        NSColor.black.setFill()
        NSRect(x: 100, y: 80, width: 5, height: 600).fill()
        NSRect(x: 100, y: 80, width: 1000, height: 5).fill()
        for (index, height) in [180, 420, 300, 540, 120].enumerated() {
            NSColor.systemTeal.setFill()
            NSRect(x: 160 + index * 190, y: 85, width: 130, height: height).fill()
        }
    }

    static let interface = png { size in
        NSColor(white: 0.95, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
        NSColor(white: 0.86, alpha: 1).setFill(); NSRect(x: 0, y: size.height - 56, width: size.width, height: 56).fill()
        for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.setFill(); NSBezierPath(ovalIn: NSRect(x: 24 + index * 30, y: Int(size.height) - 38, width: 18, height: 18)).fill()
        }
        NSColor(white: 0.9, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 260, height: size.height - 56).fill()
        NSColor.white.setFill()
        for row in 0..<4 { NSBezierPath(roundedRect: NSRect(x: 320, y: 520 - row * 130, width: 820, height: 100), xRadius: 14, yRadius: 14).fill() }
        NSColor.systemBlue.setFill(); NSBezierPath(roundedRect: NSRect(x: 960, y: 40, width: 180, height: 48), xRadius: 24, yRadius: 24).fill()
    }

    static let all: [(String, Data)] = [("shapes", shapes), ("chart", chart), ("interface", interface)]
}

final class ScreenshotPictureTests: XCTestCase {
    func testModelNamesOnlyPassThePrivacyFilter() {
        XCTAssertTrue(ScreenshotNaming.isPrivacySafe("youtube-video-of-bunnies", phrase: "YouTube video of bunnies", text: ""),
                      "topic words may come from the model's understanding")
        XCTAssertFalse(ScreenshotNaming.isPrivacySafe("invoice-2026-114", phrase: "invoice 2026-114", text: "Invoice"),
                       "numbers must be in the recognised text")
        XCTAssertTrue(ScreenshotNaming.isPrivacySafe("invoice-2026-114", phrase: "invoice 2026-114", text: "Invoice number 2026-114"))
        XCTAssertFalse(ScreenshotNaming.isPrivacySafe("emily-johnson-profile-page", phrase: "Emily Johnson profile page", text: "Profile"),
                       "a person's name the text doesn't show is refused")
    }

    func testNamesThatCopyShownFileNamesOrQuotesAreRefused() async {
        let chat = ["Pocket report", "| Red circle, no text | 0.06 s | red-circle-on-blue-flag.png | model |",
                    "Fix the naming of clipboard screenshots", "No such module 'Alamofire'"].map { ScreenshotNaming.Line(text: $0, confidence: 0.9) }
        let text = chat.map(\.text).joined(separator: "\n")
        XCTAssertTrue(ScreenshotNaming.copiesShownText("red-circle-on-blue-flag", text: text), "a file name in the text")
        XCTAssertTrue(ScreenshotNaming.copiesShownText("red-circle-web-app", text: text), "two words in a row from it")
        XCTAssertTrue(ScreenshotNaming.copiesShownText("alamofire", text: text), "one short quote")
        XCTAssertFalse(ScreenshotNaming.copiesShownText("chat-screenshot-naming", text: text))
        XCTAssertFalse(ScreenshotNaming.copiesShownText("no-such-module-alamofire", text: text), "words beyond the quote are fine")
        XCTAssertFalse(ScreenshotNaming.copiesShownText("invoice-number-2026-114", text: "Invoice number 2026-114"), "numbers aren't file names")
        XCTAssertFalse(ScreenshotNaming.copiesShownText("settings-wi-fi", text: "Wi-Fi"))

        let parrot: ScreenshotReading.Describer = { _, _, _ in .init(caption: "A chat window with a report table.", name: "red-circle-on-blue-flag") }
        let named = await ScreenshotReading.name(for: chat, captured: Date(), frontmostApp: "T3 Code (Beta)", describe: parrot)
        XCTAssertFalse(named.name.contains("red-circle"), named.name)
        XCTAssertFalse(named.name.hasPrefix("t3-code"), "no app prefix: \(named.name)")

        let good: ScreenshotReading.Describer = { _, _, _ in .init(caption: "", name: "Plan for a screenshot naming app and") }
        let fine = await ScreenshotReading.name(for: chat, captured: Date(), frontmostApp: "T3 Code (Beta)", describe: good)
        XCTAssertEqual(fine.name, "plan-for-screenshot-naming-app", "a person's description; articles and a dangling “and” go")
        XCTAssertEqual(fine.source, .model)
    }

    func testTidy() {
        XCTAssertEqual(ScreenshotNaming.tidy("file-list-files-and"), "file-list")
        XCTAssertEqual(ScreenshotNaming.tidy("the-flight-booking"), "flight-booking")
        XCTAssertEqual(ScreenshotNaming.tidy("bar-chart-with-five"), "bar-chart")
        XCTAssertNil(ScreenshotNaming.tidy("and-of"))
    }

    func testAppNames() {
        XCTAssertEqual(ScreenshotNaming.appSlug("T3 Code (Beta)"), "t3-code")
        XCTAssertEqual(ScreenshotNaming.appSlug("Google Chrome"), "google-chrome")
    }

    func testCaptionsLoseIdentifiers() {
        let cleaned = ScreenshotNaming.cleanCaption("An email from anna.berzina@example.com to Emily Johnson about card 4111 1111 1111 1111, see https://x.y/z.",
                                                    text: "")
        XCTAssertFalse(cleaned.contains("@"))
        XCTAssertFalse(cleaned.contains("4111"))
        XCTAssertFalse(cleaned.contains("https"))
        XCTAssertFalse(cleaned.contains("Emily"))
        XCTAssertTrue(cleaned.contains("email"))
        XCTAssertTrue(ScreenshotNaming.cleanCaption("Order 48213 has shipped.", text: "Order 48213").contains("48213"),
                      "numbers the screenshot itself shows stay")
    }

    func testFallsBackFromPictureToAppToDate() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 16, minute: 37, second: 5))!
        let good: ScreenshotReading.Describer = { _, _, _ in .init(caption: "A red circle on a blue background.", name: "red-circle-on-blue") }
        let invented: ScreenshotReading.Describer = { _, _, _ in .init(caption: "A red circle on a blue background.", name: "logo-for-acme-2027") }
        let none: ScreenshotReading.Describer = { _, _, _ in nil }

        let model = await ScreenshotReading.name(for: [], captured: date, frontmostApp: "Figma", describe: good)
        XCTAssertEqual(model.name, "red-circle-on-blue", "the name says what it's about; the app isn't added")
        XCTAssertEqual(model.source, .model)
        XCTAssertEqual(model.caption, "A red circle on a blue background.")

        let fromCaption = await ScreenshotReading.name(for: [], captured: date, frontmostApp: "Figma", describe: invented)
        XCTAssertEqual(fromCaption.name, "red-circle-blue-background", "a name with an unshown number gives way to the caption's words")
        XCTAssertEqual(ScreenshotNaming.captionName("A bar chart with five bars of different heights."), "bar-chart-five-bars")
        XCTAssertEqual(fromCaption.source, .caption)

        let fromApp = await ScreenshotReading.name(for: [], captured: date, frontmostApp: "Figma", describe: none)
        XCTAssertEqual(fromApp.name, "figma-2026-11-27-16-37")
        XCTAssertEqual(fromApp.source, .app)

        let lastResort = await ScreenshotReading.name(for: [], captured: date, describe: none)
        XCTAssertEqual(lastResort.source, .date)

        // Text in a language the model doesn't know is named by the rules, but the caption is kept for search.
        let latvian = [ScreenshotNaming.Line(text: "Lekcija atcelta", confidence: 0.9), ScreenshotNaming.Line(text: "Šodien nebūs", confidence: 0.9)]
        let mixed = await ScreenshotReading.name(for: latvian, captured: date, describe: { _, _, _ in .init(caption: "A notice on a white page.", name: "notice-white-page") })
        XCTAssertEqual(mixed.name, "lekcija-atcelta")
        XCTAssertEqual(mixed.caption, "A notice on a white page.")
    }

    func testOldIndexesGainSearchableCaptions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-old-index-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        sqlite3_exec(db, """
            CREATE TABLE shots (id TEXT PRIMARY KEY, path TEXT NOT NULL, original_name TEXT NOT NULL, suggested_name TEXT,
                name_source TEXT, captured REAL NOT NULL, text TEXT NOT NULL DEFAULT '', width INTEGER, height INTEGER);
            CREATE VIRTUAL TABLE shots_fts USING fts5(id UNINDEXED, name, text, tokenize = 'unicode61 remove_diacritics 2');
            INSERT INTO shots VALUES ('1', '/tmp/a.png', 'a.png', 'old-name', 'text', 1, 'old words', 1, 1);
            INSERT INTO shots_fts VALUES ('1', 'a png', 'old words');
            """, nil, nil, nil)
        sqlite3_close(db)

        let index = try ScreenshotIndex(url: url)
        XCTAssertEqual(index.search("old words").map(\.id), ["1"], "existing rows survive")
        var entry = try XCTUnwrap(index.entry(id: "1"))
        entry.caption = "A lighthouse at sunset"
        try index.upsert(entry)
        XCTAssertEqual(index.search("lighthouse").map(\.id), ["1"])
        XCTAssertEqual(index.search("old-name").map(\.id), ["1"], "the suggested name is searchable too")
    }

    func testServiceStoresCaptionsAndAppNames() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let real = URL(fileURLWithPath: realpath(folder.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? folder.path)
        defer { try? FileManager.default.removeItem(at: real) }
        try WordlessScreenshot.shapes.write(to: real.appendingPathComponent("Screenshot 2026-11-27 at 16.37.05.png"))
        let index = try ScreenshotIndex(url: real.appendingPathComponent("index.sqlite"))
        let service = ScreenshotService(
            index: index, log: RenameLog(url: real.appendingPathComponent("log.jsonl")), folder: real,
            since: Date().addingTimeInterval(-60), customPrefix: nil,
            reader: { _ in [] },
            namer: { _, lines, captured, app, _ in
                await ScreenshotReading.name(for: lines, captured: captured, frontmostApp: app, describe: { _, _, _ in nil })
            },
            frontmostApp: { "Figma" }, settle: { _ in true })
        await service.scan()
        let entry = try XCTUnwrap(index.allEntries().first)
        XCTAssertEqual(entry.nameSource, "app")
        XCTAssertTrue(entry.suggestedName?.hasPrefix("figma-2026-11-27-16-37") ?? false, entry.suggestedName ?? "")
    }

    /// Needs Apple's on-device model with images (macOS 27); skipped where it isn't available.
    func testWordlessScreenshotsGetNamesAndSearchableCaptions() async throws {
        guard ScreenshotReading.modelAvailable, #available(macOS 27.0, *) else { throw XCTSkip("on-device model with images not available") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-wordless-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = try ScreenshotIndex(url: folder.appendingPathComponent("index.sqlite"))
        var lines = ["| kind | name | source | caption |", "|---|---|---|---|"]
        for (number, (kind, data)) in WordlessScreenshot.all.enumerated() {
            let url = folder.appendingPathComponent("Screenshot 2026-11-27 at 16.0\(number).00.png")
            try data.write(to: url)
            let text = try ScreenshotReading.recognizeText(at: url)
            XCTAssertTrue(text.isEmpty, "\(kind) has no words")
            let image = try XCTUnwrap(ScreenshotReading.cgImage(at: url))
            let naming = await ScreenshotReading.name(for: text, image: image, captured: Date())
            XCTAssertFalse(naming.name.hasPrefix("screenshot-"), "\(kind) got only a date: \(naming.name)")
            XCTAssertTrue([.model, .caption].contains(naming.source), "\(kind): \(naming.source)")
            XCTAssertFalse(naming.caption.isEmpty)
            lines.append("| \(kind) | \(naming.name) | \(naming.source.rawValue) | \(naming.caption) |")

            try index.upsert(ScreenshotIndex.Entry(id: kind, path: url.path, originalName: url.lastPathComponent, suggestedName: naming.name,
                                                   nameSource: naming.source.rawValue, captured: Date(), text: "", caption: naming.caption,
                                                   width: 1200, height: 760))
            // A word from what it shows finds it, though it has no text at all.
            let word = try XCTUnwrap(ScreenshotNaming.contentWords(naming.caption).first { $0.count >= 4 })
            XCTAssertTrue(index.search(word).contains { $0.id == kind }, "searching “\(word)” finds the \(kind)")
        }
        print("WORDLESS\n" + lines.joined(separator: "\n"))
        if let out = ProcessInfo.processInfo.environment["POCKET_NAMING_REPORT"] {
            try lines.joined(separator: "\n").write(toFile: out + ".wordless.md", atomically: true, encoding: .utf8)
        }
    }

    func testWordlessScreenshotsWithoutTheModelStillGetAName() async throws {
        for (_, data) in WordlessScreenshot.all {
            let image = try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage)
            let withApp = await ScreenshotReading.name(for: [], image: image, captured: Date(), frontmostApp: "Preview", useModel: false)
            XCTAssertEqual(withApp.source, .app)
            XCTAssertTrue(withApp.name.hasPrefix("preview-"))
            let without = await ScreenshotReading.name(for: [], image: image, captured: Date(), useModel: false)
            XCTAssertEqual(without.source, .date)
            XCTAssertTrue(without.caption.isEmpty)
        }
    }
}
