import AppKit
import XCTest
@testable import PocketCore

@MainActor
final class ClipboardCleanerTests: XCTestCase {
    private var board: NSPasteboard!
    private var frontmost: String?

    override func setUp() {
        // A private pasteboard, so tests never touch the real clipboard.
        board = NSPasteboard(name: NSPasteboard.Name("pocket-clean-\(UUID().uuidString)"))
        frontmost = "com.apple.Safari"
    }

    override func tearDown() {
        board.releaseGlobally()
    }

    private func makeCleaner() -> ClipboardCleaner {
        ClipboardCleaner(pasteboard: board, sourceApp: { [unowned self] in frontmost })
    }

    private func copyRichText(_ text: String) {
        let styled = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.red])
        let rtf = styled.rtf(from: NSRange(location: 0, length: styled.length))!
        board.clearContents()
        board.setData(rtf, forType: .rtf)
        board.setString("<b style=\"color:red\">\(text)</b>", forType: .html)
        board.setString(text, forType: .string)
    }

    private var isFormatted: Bool {
        board.data(forType: .rtf) != nil || board.data(forType: .html) != nil
    }

    func testStripsFormattingFromACopy() {
        let cleaner = makeCleaner()
        copyRichText("Hello\u{00A0}world\u{200B}")
        XCTAssertTrue(cleaner.check())
        XCTAssertFalse(isFormatted, "only plain text is left")
        XCTAssertEqual(board.string(forType: .string), "Hello world")
        XCTAssertFalse(cleaner.check(), "its own write isn't cleaned again")
        XCTAssertEqual(cleaner.cleanedCount, 1)
    }

    private func copyRTFD(_ text: NSAttributedString) throws {
        let data = try XCTUnwrap(text.rtfd(from: NSRange(location: 0, length: text.length)))
        copyRichText(text.string)
        board.setData(data, forType: .rtfd)
    }

    func testStripsRTFDThatHasNoAttachments() throws {
        // Many apps put RTFD on the clipboard even for text alone.
        let cleaner = makeCleaner()
        try copyRTFD(NSAttributedString(string: "Huge", attributes: [.font: NSFont.systemFont(ofSize: 72)]))
        XCTAssertTrue(cleaner.check())
        XCTAssertNil(board.data(forType: .rtfd))
        XCTAssertFalse(isFormatted, "no size, font or colour is left")
        XCTAssertEqual(board.string(forType: .string), "Huge")
    }

    func testKeepsRTFDWithAnAttachment() throws {
        let cleaner = makeCleaner()
        let wrapper = FileWrapper(regularFileWithContents: Data("attached".utf8))
        wrapper.preferredFilename = "note.txt"
        let text = NSMutableAttributedString(string: "See ")
        text.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
        try copyRTFD(text)
        XCTAssertFalse(cleaner.check())
        XCTAssertNotNil(board.data(forType: .rtfd))

        copyRichText("broken")
        board.setData(Data("not rtfd".utf8), forType: .rtfd)
        XCTAssertFalse(cleaner.check(), "unreadable RTFD is kept")
    }

    func testLeavesWhatWasCopiedBeforeStarting() {
        copyRichText("before")
        let cleaner = makeCleaner()
        cleaner.start()
        defer { cleaner.stop() }
        XCTAssertFalse(cleaner.check())
        XCTAssertNotNil(board.data(forType: .rtf))
    }

    func testLeavesPlainTextAlone() {
        let cleaner = makeCleaner()
        board.clearContents()
        board.setString("already\u{00A0}plain", forType: .string)
        let change = board.changeCount
        XCTAssertFalse(cleaner.check())
        XCTAssertEqual(board.changeCount, change, "plain copies aren't read or rewritten")
    }

    func testLeavesImagesFilesAndPasswordsAlone() {
        let cleaner = makeCleaner()

        copyRichText("caption")
        board.setData(NSImage(size: NSSize(width: 4, height: 4)).tiffRepresentation ?? Data([0]), forType: .tiff)
        XCTAssertFalse(cleaner.check(), "text with an image keeps the image")

        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/file.txt") as NSURL])
        board.setString("file.txt", forType: .string)
        board.setData(Data("{\\rtf1 x}".utf8), forType: .rtf)
        XCTAssertFalse(cleaner.check(), "copied files stay files")

        copyRichText("secret")
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        XCTAssertFalse(cleaner.check(), "password managers' copies are never read")
        XCTAssertNotNil(board.data(forType: .rtf))
    }

    func testSkipsAppsWhereStructureMatters() {
        let cleaner = makeCleaner()
        frontmost = "com.apple.iWork.Numbers"
        copyRichText("A1")
        XCTAssertFalse(cleaner.check())
        XCTAssertNotNil(board.data(forType: .rtf))
    }

    func testCleansOnItsOwnWhileRunning() {
        let cleaner = makeCleaner()
        cleaner.start(interval: 0.05)
        defer { cleaner.stop() }
        copyRichText("live")
        let cleaned = expectation(description: "cleaned")
        let board = board!
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
            if board.data(forType: .rtf) == nil { cleaned.fulfill(); timer.invalidate() }
        }
        wait(for: [cleaned], timeout: 2)
        XCTAssertEqual(board.string(forType: .string), "live")
    }

    func testPlainTextRemovesInvisibleClutter() {
        XCTAssertEqual(TextCleanup.plainText("a\u{00A0}b\u{202F}c"), "a b c")
        XCTAssertEqual(TextCleanup.plainText("in\u{00AD}vis\u{200B}ible\u{FEFF}\u{2060}"), "invisible")
        XCTAssertEqual(TextCleanup.plainText("one\r\ntwo\rthree\u{2028}four\u{2029}five\nsix"), "one\ntwo\nthree\nfour\nfive\nsix")
        XCTAssertEqual(TextCleanup.plainText("👨‍👩‍👧 café"), "👨‍👩‍👧 café", "emoji joiners and accents survive")
        XCTAssertEqual(TextCleanup.plainText("  keeps\tspacing  "), "  keeps\tspacing  ")
    }

    func testDecision() {
        let string = "public.utf8-plain-text"
        XCTAssertEqual(TextCleanup.decision(types: [string, "public.html", "org.chromium.source-url"], sourceApp: nil), .clean)
        XCTAssertEqual(TextCleanup.decision(types: [string, "public.rtf"], sourceApp: "com.microsoft.Word"), .clean)
        XCTAssertNotEqual(TextCleanup.decision(types: [string], sourceApp: nil), .clean)
        XCTAssertNotEqual(TextCleanup.decision(types: ["public.html"], sourceApp: nil), .clean, "no plain text to keep")
        XCTAssertEqual(TextCleanup.decision(types: [string, "public.rtf", "com.apple.flat-rtfd"], sourceApp: nil), .cleanUnlessAttachments)
        XCTAssertNotEqual(TextCleanup.decision(types: [string, "public.rtf"], sourceApp: "com.microsoft.Excel"), .clean)
    }
}
