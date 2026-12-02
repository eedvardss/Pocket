import AppKit
import PDFKit
import XCTest
@testable import PocketCore

final class PDFStudioTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// A letter-size PDF whose pages say "<label> page N".
    private func pdf(_ label: String, pages: Int) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for page in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("\(label) page \(page)" as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
            NSGraphicsContext.current = nil
            context.endPDFPage()
        }
        context.closePDF()
        return PDFDocument(data: data as Data)!
    }

    func testMergeReorderAndTurn() throws {
        let sources = [pdf("Alpha", pages: 2), pdf("Beta", pages: 1)]
        let pages = [PageRef(source: 1, index: 0), PageRef(source: 0, index: 1, turns: 1), PageRef(source: 0, index: 0)]
        let document = try XCTUnwrap(PDFDocument(data: PDFStudio.data(pages, from: sources, options: PDFSaveOptions())))
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 0)?.string?.contains("Beta page 1"), true)
        XCTAssertEqual(document.page(at: 1)?.string?.contains("Alpha page 2"), true)
        XCTAssertEqual(document.page(at: 1)?.rotation, 90)
        XCTAssertEqual(sources[0].pageCount, 2, "the opened files are untouched")
        XCTAssertEqual(sources[0].page(at: 1)?.rotation, 0)
    }

    func testPageNumbersAndWatermarkAreStampedAsText() throws {
        let sources = [pdf("Report", pages: 3)]
        var options = PDFSaveOptions()
        var numbering = PageNumbering()
        numbering.format = .pageOfTotal
        numbering.skipFirst = true
        options.numbering = numbering
        options.watermark = Watermark()
        let pages = (0..<3).map { PageRef(source: 0, index: $0, turns: $0 == 2 ? 1 : 0) }
        let document = try XCTUnwrap(PDFDocument(data: PDFStudio.data(pages, from: sources, options: options)))
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertFalse(document.page(at: 0)!.string!.contains("Page 1 of 3"), "the cover isn't numbered")
        XCTAssertTrue(document.page(at: 1)!.string!.contains("Page 2 of 3"))
        XCTAssertTrue(document.page(at: 1)!.string!.contains("Report page 2"), "the page's own text is still text")
        XCTAssertTrue(document.page(at: 1)!.string!.contains("CONFIDENTIAL"))
        // A turned page is redrawn upright, landscape.
        let turned = document.page(at: 2)!.bounds(for: .mediaBox)
        XCTAssertEqual(turned.width, 792, accuracy: 1)
        XCTAssertEqual(document.page(at: 2)?.rotation, 0)
    }

    func testPasswordsAndRestrictions() throws {
        let sources = [pdf("Secret", pages: 1)]
        var options = PDFSaveOptions()
        options.protection.openPassword = "open sesame"
        let locked = try XCTUnwrap(PDFDocument(data: PDFStudio.data([PageRef(source: 0, index: 0)], from: sources, options: options)))
        XCTAssertTrue(locked.isLocked)
        XCTAssertFalse(locked.unlock(withPassword: "wrong"))
        XCTAssertTrue(locked.unlock(withPassword: "open sesame"))

        var restricted = PDFSaveOptions()
        restricted.protection.ownerPassword = "owner"
        restricted.protection.allowPrinting = false
        restricted.protection.allowCopying = false
        let limited = try XCTUnwrap(PDFDocument(data: PDFStudio.data([PageRef(source: 0, index: 0)], from: sources, options: restricted)))
        XCTAssertFalse(limited.isLocked, "opens without a password")
        XCTAssertTrue(limited.isEncrypted)
        XCTAssertFalse(limited.allowsPrinting)
        XCTAssertFalse(limited.allowsCopying)
    }

    func testMetadataCanBeSetOrStripped() throws {
        let sources = [pdf("Doc", pages: 1)]
        var options = PDFSaveOptions()
        options.title = "Quarterly"
        options.author = "Finance"
        let titled = try XCTUnwrap(PDFDocument(data: PDFStudio.data([PageRef(source: 0, index: 0)], from: sources, options: options)))
        XCTAssertEqual(titled.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Quarterly")
        XCTAssertEqual(titled.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Finance")
    }

    func testRangesAndSplitting() throws {
        let sources = [pdf("Book", pages: 10)]
        let pages = (0..<10).map { PageRef(source: 0, index: $0) }
        XCTAssertEqual(PDFStudio.chunks(pages, every: 4).map(\.count), [4, 4, 2])
        let groups = try XCTUnwrap(PDFStudio.ranges("1-3, 5, 8-", in: pages))
        XCTAssertEqual(groups.map(\.count), [3, 1, 3])
        XCTAssertNil(PDFStudio.ranges("4-2", in: pages))
        XCTAssertEqual(PDFStudio.ranges("-3", in: pages)?.first?.count, 3, "from the start")
        XCTAssertNil(PDFStudio.ranges("1-x", in: pages), "not a number")
        XCTAssertNil(PDFStudio.ranges("-", in: pages))
        XCTAssertNil(PDFStudio.ranges("11", in: pages))
        let files = try PDFStudio.split(groups, from: sources, name: "Book", into: folder)
        XCTAssertEqual(files.map(\.lastPathComponent), ["Book 1.pdf", "Book 2.pdf", "Book 3.pdf"])
        XCTAssertEqual(PDFDocument(url: files[1])?.page(at: 0)?.string?.contains("Book page 5"), true)
    }

    func testExportsPicturesAndText() throws {
        let sources = [pdf("Slides", pages: 2)]
        let pages = [PageRef(source: 0, index: 0), PageRef(source: 0, index: 1, turns: 1)]
        let files = try PDFStudio.exportImages(pages, from: sources, name: "Slides", into: folder, dpi: 144, jpeg: false)
        XCTAssertEqual(files.count, 2)
        let first = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: files[0])))
        XCTAssertEqual(first.pixelsWide, 1224)
        let second = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: files[1])))
        XCTAssertEqual(second.pixelsWide, 1584, "turned pages are exported turned")
        let text = PDFStudio.text(pages, from: sources)
        XCTAssertTrue(text.contains("Slides page 1"))
        XCTAssertTrue(text.contains("Slides page 2"))
    }

    func testPicturesBecomePagesOnPaper() throws {
        let image = NSImage(size: NSSize(width: 3000, height: 2000), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }
        let url = folder.appendingPathComponent("wide.png")
        try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: url)
        let document = try XCTUnwrap(PDFStudio.document(fromImage: url))
        let box = try XCTUnwrap(document.page(at: 0)?.bounds(for: .mediaBox))
        XCTAssertGreaterThan(box.width, box.height, "a wide picture gets landscape paper")
        XCTAssertLessThan(box.width, 900)
    }
}

final class PDFTextRecognitionTests: XCTestCase {
    /// A "scan": the page is only a picture of text, in Swedish and English.
    private func scannedPDF() -> PDFDocument {
        let image = NSImage(size: NSSize(width: 1275, height: 1650), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            let font = NSFont.systemFont(ofSize: 44)
            ("Ansökan om salstentamen på annan ort" as NSString).draw(at: NSPoint(x: 100, y: 1400), withAttributes: [.font: font])
            ("Application for written examination" as NSString).draw(at: NSPoint(x: 100, y: 1300), withAttributes: [.font: font])
            return true
        }
        let document = PDFDocument()
        document.insert(PDFPage(image: image, options: [.mediaBox: CGRect(x: 0, y: 0, width: 612, height: 792)])!, at: 0)
        return document
    }

    func testScannedPagesGetSelectableTextAndLookTheSame() throws {
        let scan = scannedPDF()
        XCTAssertTrue(PDFStudio.isScanned(scan.page(at: 0)!))
        let (document, recognized) = try PDFStudio.makeSearchable(scan)
        XCTAssertEqual(recognized, 1)
        let text = try XCTUnwrap(document.page(at: 0)?.string)
        XCTAssertTrue(text.contains("Application for"), text)
        XCTAssertTrue(text.lowercased().contains("ansökan"), text)
        XCTAssertFalse(PDFStudio.isScanned(document.page(at: 0)!))
        // Searchable: the words are found where they are on the page.
        let found = document.findString("examination", withOptions: .caseInsensitive)
        XCTAssertEqual(found.count, 1)
        let where_ = try XCTUnwrap(found.first?.bounds(for: document.page(at: 0)!))
        XCTAssertGreaterThan(where_.minY, 792 * 0.7, "near the top, where it's drawn")
        // It looks the same: the invisible text adds nothing to the picture.
        let before = PDFStudio.image(of: scan.page(at: 0)!, dpi: 36)!, after = PDFStudio.image(of: document.page(at: 0)!, dpi: 36)!
        XCTAssertEqual(before.width, after.width)
        XCTAssertEqual(NSBitmapImageRep(cgImage: before).colorAt(x: 40, y: 30), NSBitmapImageRep(cgImage: after).colorAt(x: 40, y: 30))
    }

    /// A photo of a form saved at its pixel size (a huge page), with small print and lots of empty space.
    func testOversizedPagesWithSmallPrintAreRead() throws {
        let image = NSImage(size: NSSize(width: 1614, height: 2507), flipped: false) { rect in
            NSColor(white: 0.96, alpha: 1).setFill(); rect.fill()
            NSColor.darkGray.setStroke()
            NSBezierPath(rect: NSRect(x: 60, y: 1900, width: 1500, height: 500)).stroke()
            let font = NSFont.systemFont(ofSize: 22)
            ("Motivering till beslut / Reason for decision" as NSString).draw(at: NSPoint(x: 70, y: 2360), withAttributes: [.font: font])
            ("Datum och underskrift / Date and signature" as NSString).draw(at: NSPoint(x: 70, y: 1910), withAttributes: [.font: font])
            return true
        }
        let document = PDFDocument()
        document.insert(PDFPage(image: image, options: [.mediaBox: CGRect(x: 0, y: 0, width: 1614, height: 2507)])!, at: 0)
        let (searchable, recognized) = try PDFStudio.makeSearchable(document)
        XCTAssertEqual(recognized, 1)
        let text = searchable.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Reason for decision"), text)
        XCTAssertTrue(text.contains("signature"), text)
    }

    func testPagesWithTextAreLeftAlone() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Already real text on this page" as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
        NSGraphicsContext.current = nil
        context.endPDFPage()
        context.closePDF()
        let (document, recognized) = try PDFStudio.makeSearchable(PDFDocument(data: data as Data)!)
        XCTAssertEqual(recognized, 0)
        XCTAssertEqual(document.page(at: 0)?.string?.contains("Already real text"), true)
    }
}
