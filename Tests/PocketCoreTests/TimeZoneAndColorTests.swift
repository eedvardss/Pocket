import AppKit
import XCTest
@testable import PocketCore

final class TimeZoneTests: XCTestCase {
    func testFindingPlaces() {
        XCTAssertEqual(ZoneLookup.city(named: "tokyo")?.zone, "Asia/Tokyo")
        XCTAssertEqual(ZoneLookup.city(named: "NYC")?.zone, "America/New_York")
        XCTAssertEqual(ZoneLookup.city(named: "san francisco")?.zone, "America/Los_Angeles")
        XCTAssertEqual(ZoneLookup.city(named: "São Paulo")?.zone, "America/Sao_Paulo")
        XCTAssertEqual(ZoneLookup.city(named: "riga")?.zone, "Europe/Riga")
        XCTAssertEqual(ZoneLookup.search("lon").first?.name, "London")
        XCTAssertTrue(ZoneLookup.search("new").contains { $0.name == "New York" })
        XCTAssertNil(ZoneLookup.city(named: "atlantis"))
    }

    func testReadingTimes() {
        let pm = ZoneLookup.parse("3pm")
        XCTAssertEqual(pm.hour, 15)
        XCTAssertNil(pm.city)
        let tokyo = ZoneLookup.parse("9:30 tokyo")
        XCTAssertEqual(tokyo.hour, 9)
        XCTAssertEqual(tokyo.minute, 30)
        XCTAssertEqual(tokyo.city?.zone, "Asia/Tokyo")
        let tomorrow = ZoneLookup.parse("tomorrow noon in New York")
        XCTAssertEqual(tomorrow.hour, 12)
        XCTAssertEqual(tomorrow.dayOffset, 1)
        XCTAssertEqual(tomorrow.city?.zone, "America/New_York")
        XCTAssertEqual(ZoneLookup.parse("12 am").hour, 0)
        XCTAssertEqual(ZoneLookup.parse("17:45").hour, 17)
        XCTAssertNil(ZoneLookup.parse("london").hour, "just a place")
        XCTAssertEqual(ZoneLookup.parse("london").rest, "london")
        XCTAssertNil(ZoneLookup.parse("25:00").hour)
        let dotted = ZoneLookup.parse("8.30 tokyo")
        XCTAssertEqual(dotted.hour, 8)
        XCTAssertEqual(dotted.minute, 30)
        XCTAssertEqual(dotted.city?.zone, "Asia/Tokyo")
        XCTAssertEqual(ZoneLookup.parse("8.30pm").hour, 20)
    }

    func testTheMomentAndOffsets() throws {
        let utc = TimeZone(identifier: "UTC")!
        // 2026-06-01 10:00 UTC.
        let now = Date(timeIntervalSince1970: 1_780_308_000)
        let moment = ZoneLookup.moment(ZoneLookup.parse("9am tokyo"), now: now, here: utc)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(calendar.component(.hour, from: moment), 9)
        XCTAssertEqual(ZoneLookup.offset(of: TimeZone(identifier: "Asia/Tokyo")!, from: utc, at: now), "+9h")
        XCTAssertEqual(ZoneLookup.offset(of: TimeZone(identifier: "Asia/Kolkata")!, from: utc, at: now), "+5h 30m")
        XCTAssertEqual(ZoneLookup.offset(of: utc, from: utc, at: now), "same time")
    }
}

final class ColorCodeTests: XCTestCase {
    func testReadsEveryKindOfCode() throws {
        XCTAssertEqual(ColorValue.parse("#FF8800")?.hex, "#FF8800")
        XCTAssertEqual(ColorValue.parse("#f80")?.hex, "#FF8800")
        XCTAssertEqual(ColorValue.parse("ff8800")?.hex, "#FF8800")
        XCTAssertEqual(ColorValue.parse("#FF880080")?.hex, "#FF880080")
        XCTAssertEqual(ColorValue.parse("rgb(255, 136, 0)")?.hex, "#FF8800")
        XCTAssertEqual(ColorValue.parse("rgb(255 136 0 / 50%)")?.hex, "#FF880080")
        XCTAssertEqual(ColorValue.parse("rgba(255,136,0,0.5)")?.hex, "#FF880080")
        XCTAssertEqual(ColorValue.parse("hsl(32, 100%, 50%)")?.hex, "#FF8800")
        XCTAssertEqual(ColorValue.parse("hsl(32deg 100% 50%)")?.hex, "#FF8800")
        let oklch = try XCTUnwrap(ColorValue.parse("oklch(75.5% 0.18 58)"))
        XCTAssertEqual(oklch.r, 1, accuracy: 0.03)
        XCTAssertNil(ColorValue.parse("123"), "a short number isn't a colour")
        XCTAssertNil(ColorValue.parse("hello"))
        XCTAssertNil(ColorValue.parse("rgb(300, 0, 0)"))
    }

    func testWritesEveryFormatAndRoundTrips() throws {
        let orange = ColorValue(r: 1, g: 136.0 / 255, b: 0)
        XCTAssertEqual(orange.rgb, "rgb(255, 136, 0)")
        XCTAssertEqual(orange.hsl, "hsl(32, 100%, 50%)")
        XCTAssertTrue(orange.oklch.hasPrefix("oklch("))
        XCTAssertEqual(orange.swiftUI, "Color(red: 1, green: 0.533, blue: 0)")
        for code in [orange.hex, orange.rgb, orange.hsl, orange.oklch] {
            XCTAssertEqual(ColorValue.parse(code)?.hex, "#FF8800", code)
        }
        XCTAssertEqual(ColorValue(r: 0, g: 0, b: 0).contrast(with: ColorValue(r: 1, g: 1, b: 1)), 21, accuracy: 0.01)
    }

    @MainActor
    func testHistoryKeepsCopiedCodesWithoutDuplicates() {
        let defaults = UserDefaults(suiteName: "colors-\(UUID().uuidString)")!
        let history = ColorHistory(defaults: defaults)
        let board = NSPasteboard(name: NSPasteboard.Name("colors-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let watcher = CopiedColorWatcher(history: history, pasteboard: board)
        board.clearContents()
        board.setString("rgb(10, 132, 255)", forType: .string)
        XCTAssertNotNil(watcher.check(force: true))
        XCTAssertEqual(history.copied.first?.code, "rgb(10, 132, 255)")
        XCTAssertEqual(history.copied.first?.color.hex, "#0A84FF")
        board.clearContents()
        board.setString("Just a sentence, not a colour.", forType: .string)
        XCTAssertNil(watcher.check(force: true))
        board.clearContents()
        board.setString("#0a84ff", forType: .string)
        watcher.check(force: true)
        XCTAssertEqual(history.copied.count, 1, "the same colour moves to the top instead of repeating")
        XCTAssertEqual(history.copied.first?.code, "#0a84ff")
        // Numbers and words that happen to be hex (a 2FA code, "decade") aren't colours.
        for text in ["123456", "decade", "20261202"] {
            board.clearContents()
            board.setString(text, forType: .string)
            XCTAssertNil(watcher.check(force: true), text)
        }
        // Pocket's own copies aren't "copied colours".
        board.clearContents()
        board.setString("#123456", forType: .string)
        watcher.ownChanges.insert(board.changeCount)
        XCTAssertNil(watcher.check(force: true))
        // Kept between launches.
        XCTAssertEqual(ColorHistory(defaults: defaults).copied.count, 1)
    }
}
