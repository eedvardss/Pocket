import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import PocketCore

final class RedactionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A 4-page PDF with real text, an annotation and metadata, one page per rotation.
    private func makeSecretPDF() throws -> URL {
        let url = folder.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let info: [CFString: Any] = [kCGPDFContextSubject: "metadata secret", kCGPDFContextAuthor: "Secret Author"]
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, info as CFDictionary))
        for _ in 0..<4 {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: "TOP SECRET 12345", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
            context.textPosition = CGPoint(x: 25, y: 250)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()

        let document = try XCTUnwrap(PDFDocument(url: url))
        for (index, rotation) in [0, 90, 180, 270].enumerated() {
            let page = try XCTUnwrap(document.page(at: index))
            page.rotation = rotation
            let note = PDFAnnotation(bounds: CGRect(x: 20, y: 80, width: 20, height: 20), forType: .text, withProperties: nil)
            note.contents = "hidden secret"
            page.addAnnotation(note)
        }
        XCTAssertTrue(document.write(to: url))
        return url
    }

    func testPDFExportIsFlattenedAcrossRotations() throws {
        let source = try makeSecretPDF()
        let output = folder.appendingPathComponent("out.pdf")
        let document = try RedactionDocument(url: source)
        XCTAssertEqual(document.pageCount, 4)

        // Cover the top 60% of every page.
        let boxes = Dictionary(uniqueKeysWithValues: (0..<4).map { ($0, [CGRect(x: 0, y: 0, width: 1, height: 0.6)]) })
        try document.export(boxes: boxes, to: output, original: source)

        let result = try XCTUnwrap(PDFDocument(url: output))
        XCTAssertEqual(result.pageCount, 4)
        let attributes = result.documentAttributes ?? [:]
        XCTAssertNil(attributes[PDFDocumentAttribute.subjectAttribute])
        XCTAssertNil(attributes[PDFDocumentAttribute.authorAttribute])

        for index in 0..<4 {
            let page = try XCTUnwrap(result.page(at: index))
            XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", "", "page \(index) kept text")
            XCTAssertTrue(page.annotations.isEmpty, "page \(index) kept annotations")
        }

        // Pages keep their on-screen orientation: rotated pages come out landscape.
        let originals = try XCTUnwrap(PDFDocument(url: source))
        for index in 0..<4 {
            let before = RedactionDocument.displaySize(of: try XCTUnwrap(originals.page(at: index)))
            let after = try XCTUnwrap(result.page(at: index)).bounds(for: .mediaBox).size
            XCTAssertEqual(before.width, after.width, accuracy: 0.5)
            XCTAssertEqual(before.height, after.height, accuracy: 0.5)
        }

        // The covered area is black in the output pixels.
        let rendered = try RedactionDocument(url: output)
        let pixels = try XCTUnwrap(rendered.preview(page: 0))
        XCTAssertEqual(try pixel(pixels, x: pixels.width / 2, y: pixels.height / 4), [0, 0, 0])
        XCTAssertNotEqual(try pixel(pixels, x: pixels.width / 2, y: pixels.height * 9 / 10), [0, 0, 0])

        // The original is untouched.
        XCTAssertTrue(originals.page(at: 0)?.string?.contains("TOP SECRET") ?? false)
    }

    func testPNGExportHasExactPixelsAndNoMetadata() throws {
        let source = folder.appendingPathComponent("input.png")
        try writePNG(width: 100, height: 100, to: source, gps: true)
        let output = folder.appendingPathComponent("output.png")

        try RedactionDocument(url: source).export(boxes: [0: [CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.2)]], to: output, original: source)

        let image = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertEqual(try pixel(image, x: 20, y: 30), [0, 0, 0])
        XCTAssertEqual(try pixel(image, x: 59, y: 49), [0, 0, 0])
        XCTAssertEqual(try pixel(image, x: 60, y: 50), [255, 255, 255])
        XCTAssertEqual(try pixel(image, x: 19, y: 29), [255, 255, 255])
        // 0.2 + 0.4 is 0.6000000000000001 in floating point; that must not widen the box by a pixel.
        XCTAssertEqual(try pixel(image, x: 60, y: 40), [255, 255, 255])

        let source2 = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source2, 0, nil) as? [CFString: Any] ?? [:]
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        // ImageIO writes a minimal Exif block with only structural fields; nothing from the source survives.
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let structural: Set<String> = ["ColorSpace", "PixelXDimension", "PixelYDimension"]
        XCTAssertTrue(Set(exif.keys.map { $0 as String }).isSubset(of: structural), "\(exif)")
    }

    func testExportRefusesToOverwriteTheOriginal() throws {
        let source = folder.appendingPathComponent("same.png")
        try writePNG(width: 10, height: 10, to: source)
        let before = try Data(contentsOf: source)
        XCTAssertThrowsError(try RedactionDocument(url: source).export(boxes: [:], to: source, original: source))
        XCTAssertEqual(try Data(contentsOf: source), before)
    }

    func testPixelRectRoundsOutwardsAndRejectsEmptyBoxes() {
        // Bottom-left origin: a box at the top of a 100px image lands at y = 100 - bottom.
        XCTAssertEqual(RedactionDocument.pixelRect(CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.2), width: 100, height: 100),
                       CGRect(x: 20, y: 50, width: 40, height: 20))
        XCTAssertEqual(RedactionDocument.pixelRect(CGRect(x: 0.105, y: 0, width: 0.1, height: 1), width: 10, height: 10),
                       CGRect(x: 1, y: 0, width: 2, height: 10))
        XCTAssertEqual(RedactionDocument.pixelRect(CGRect(x: -1, y: -1, width: 5, height: 5), width: 10, height: 10),
                       CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertNil(RedactionDocument.pixelRect(.zero, width: 10, height: 10))
        XCTAssertNil(RedactionDocument.pixelRect(CGRect(x: 0, y: 0, width: CGFloat.nan, height: 1), width: 10, height: 10))
    }

    func testOpensPastedPDFAndImageData() throws {
        let png = folder.appendingPathComponent("p.png")
        try writePNG(width: 8, height: 8, to: png)
        XCTAssertEqual(try RedactionDocument(data: Data(contentsOf: png)).kind, .image)
        XCTAssertEqual(try RedactionDocument(data: Data(contentsOf: try makeSecretPDF())).kind, .pdf)
        XCTAssertThrowsError(try RedactionDocument(data: Data("not a document".utf8)))
    }

    func testLockedPDFIsRejected() throws {
        let url = folder.appendingPathComponent("locked.pdf")
        let document = try XCTUnwrap(PDFDocument(url: try makeSecretPDF()))
        XCTAssertTrue(document.write(to: url, withOptions: [.userPasswordOption: "pw", .ownerPasswordOption: "owner"]))
        XCTAssertThrowsError(try RedactionDocument(url: url)) { error in
            XCTAssertEqual((error as? PocketError)?.message, "Unlock this PDF before opening it.")
        }
    }

    // MARK: Helpers

    private func writePNG(width: Int, height: Int, to url: URL, gps: Bool = false) throws {
        let context = try XCTUnwrap(RedactionDocument.rgbContext(width: width, height: height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = gps ? [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 56.95]] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// RGB at (x, y) with a top-left origin.
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let context = try XCTUnwrap(RedactionDocument.rgbContext(width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let offset = y * context.bytesPerRow + x * 4
        return [data[offset], data[offset + 1], data[offset + 2]]
    }
}
