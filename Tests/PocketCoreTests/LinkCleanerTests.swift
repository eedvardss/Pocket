import AppKit
import XCTest
@testable import PocketCore

final class LinkCleanerTests: XCTestCase {
    private func clean(_ link: String) -> String? { LinkCleanup.clean(URL(string: link)!)?.absoluteString }

    func testTrackersGoAndEverythingElseStays() {
        XCTAssertEqual(clean("https://shop.example.com/item?id=42&utm_source=news&utm_medium=email&color=red"),
                       "https://shop.example.com/item?id=42&color=red")
        XCTAssertEqual(clean("https://example.com/?fbclid=IwAR0abc"), "https://example.com/")
        XCTAssertEqual(clean("https://example.com/a?gclid=x&msclkid=y#section"), "https://example.com/a#section")
        XCTAssertNil(clean("https://example.com/search?q=tomatoes&page=2"), "nothing to take out")
        XCTAssertNil(clean("mailto:someone@example.com"))
    }

    func testSiteSpecificShareCodes() {
        XCTAssertEqual(clean("https://youtu.be/dQw4w9WgXcQ?si=AbCdEf&t=42"), "https://youtu.be/dQw4w9WgXcQ?t=42", "the time stays")
        XCTAssertEqual(clean("https://www.youtube.com/watch?v=dQw4w9WgXcQ&feature=share&si=x"), "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(clean("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=1234abcd"), "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(clean("https://x.com/user/status/123?s=46&t=AbCd"), "https://x.com/user/status/123")
        XCTAssertEqual(clean("https://www.instagram.com/p/Cx123/?igsh=MWQ1ZGUx"), "https://www.instagram.com/p/Cx123/")
        XCTAssertEqual(clean("https://www.amazon.com/Some-Thing/dp/B0C1234567/ref=sr_1_3?crid=2X&keywords=lamp&qid=17&sr=8-3"),
                       "https://www.amazon.com/Some-Thing/dp/B0C1234567")
        XCTAssertEqual(clean("https://www.linkedin.com/posts/someone_activity-1?trk=public&lipi=abc"), "https://www.linkedin.com/posts/someone_activity-1")
        // `t` on other sites isn't touched.
        XCTAssertNil(clean("https://example.com/watch?t=42"))
    }

    func testEverythingElseIsLeftExactlyAsWritten() {
        XCTAssertEqual(LinkCleanup.cleanString("https://example.com/search?q=c%2B%2B&utm_source=x"), "https://example.com/search?q=c%2B%2B")
        XCTAssertEqual(LinkCleanup.cleanString("https://example.com/a?sig=abc%2Fdef&fbclid=1"), "https://example.com/a?sig=abc%2Fdef")
        XCTAssertEqual(LinkCleanup.cleanString("https://bücher.de/suche?q=käse&gclid=2"), "https://bücher.de/suche?q=käse")
        XCTAssertEqual(LinkCleanup.cleanString("https://example.com:8443/p?utm_medium=x&page=2#top"), "https://example.com:8443/p?page=2#top")
        XCTAssertEqual(LinkCleanup.cleanString("https://example.com/p#/route?x=1"), nil, "a single-page app's route isn't tracking")
    }

    func testRedirectsAreUnwrapped() {
        XCTAssertEqual(clean("https://www.google.com/url?sa=t&url=https%3A%2F%2Fexample.com%2Fpage%3Futm_source%3Dg&ved=2ah"),
                       "https://example.com/page")
        XCTAssertEqual(clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2F%3Ffbclid%3Dx&h=AT0"), "https://example.org/")
    }

    func testTextKeepsEverythingButTheTrackers() {
        let text = "Look at this: https://example.com/a?utm_source=x&id=1 and also https://example.com/b, thanks!"
        XCTAssertEqual(LinkCleanup.cleanText(text), "Look at this: https://example.com/a?id=1 and also https://example.com/b, thanks!")
        XCTAssertNil(LinkCleanup.cleanText("No links here, just words."))
    }

    @MainActor
    func testClipboardCopiesAreCleanedOnlyWhenPlain() {
        let board = NSPasteboard(name: NSPasteboard.Name("links-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let cleaner = ClipboardLinkCleaner(pasteboard: board)
        // A link copied in Safari: the URL type, its title and the text.
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("https://example.com/?utm_campaign=x", forType: .URL)
        item.setString("https://example.com/?utm_campaign=x", forType: .string)
        item.setString("Example", forType: NSPasteboard.PasteboardType("public.url-name"))
        board.writeObjects([item])
        XCTAssertTrue(cleaner.check(force: true))
        XCTAssertEqual(board.string(forType: .string), "https://example.com/")
        XCTAssertEqual(board.string(forType: .URL), "https://example.com/")
        XCTAssertEqual(board.string(forType: NSPasteboard.PasteboardType("public.url-name")), "Example")
        XCTAssertFalse(cleaner.check(force: true), "its own change isn't cleaned again")
        // Formatted text with links is left alone (Clean Copied Text handles formatting).
        board.clearContents()
        board.setString("https://example.com/?utm_source=x", forType: .string)
        board.setData(Data("<a href='x'>x</a>".utf8), forType: .html)
        XCTAssertFalse(cleaner.check(force: true))
        // A password manager's copy is never touched.
        board.clearContents()
        board.setString("https://example.com/?utm_source=x", forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        XCTAssertFalse(cleaner.check(force: true))
    }
}
