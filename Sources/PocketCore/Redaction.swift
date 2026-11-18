import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A document opened for redaction: either a PDF or a single image.
///
/// Redaction is destructive by design. Every page is flattened to pixels, the
/// boxes are burned into those pixels, and a brand-new file is written. No text,
/// annotations, links, attachments or metadata from the original are copied.
/// Immutable after init; callers never use one instance from two threads at once.
public final class RedactionDocument: @unchecked Sendable {
    public enum Kind { case pdf, image }

    /// Boxes are in normalised page coordinates: 0…1, origin at the top-left.
    public typealias Boxes = [Int: [CGRect]]

    public let kind: Kind
    public let pageCount: Int
    private let pdf: PDFDocument?
    private let image: CGImage?

    /// Preview resolution (108 DPI) and export resolution (216 DPI) for PDF pages.
    public static let previewScale: CGFloat = 1.5
    public static let exportScale: CGFloat = 3

    public convenience init(url: URL) throws {
        if Self.isPDF(url) {
            guard let pdf = PDFDocument(url: url) else {
                throw PocketError("Couldn’t open this PDF.")
            }
            try self.init(pdf: pdf)
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw PocketError("Couldn’t open this image.")
            }
            try self.init(imageSource: source)
        }
    }

    public convenience init(data: Data) throws {
        if data.starts(with: Data("%PDF-".utf8)) {
            guard let pdf = PDFDocument(data: data) else {
                throw PocketError("Couldn’t open this PDF.")
            }
            try self.init(pdf: pdf)
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                throw PocketError("Couldn’t open this image.")
            }
            try self.init(imageSource: source)
        }
    }

    private init(pdf: PDFDocument) throws {
        if pdf.isLocked { throw PocketError("Unlock this PDF before opening it.") }
        guard pdf.pageCount > 0 else { throw PocketError("This PDF has no pages.") }
        self.kind = .pdf
        self.pdf = pdf
        self.image = nil
        self.pageCount = pdf.pageCount
    }

    private init(imageSource: CGImageSource) throws {
        guard let image = Self.orientedImage(imageSource) else {
            throw PocketError("Couldn’t read this image.")
        }
        self.kind = .image
        self.pdf = nil
        self.image = image
        self.pageCount = 1
    }

    public static func isPDF(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "pdf"
    }

    /// The page as it appears on screen (rotation applied), for previewing.
    public func preview(page index: Int) -> CGImage? {
        render(page: index, scale: Self.previewScale)
    }

    /// Writes a redacted copy. The original file is never touched.
    public func export(boxes: Boxes, to destination: URL, original: URL?) throws {
        if let original,
           original.standardizedFileURL.resolvingSymlinksInPath()
            == destination.standardizedFileURL.resolvingSymlinksInPath() {
            throw PocketError("Choose a new file to preserve the original.")
        }
        // Write next to the destination first, so a failure never leaves a half-written file.
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".pocket-\(UUID().uuidString).\(destination.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }

        switch kind {
        case .pdf: try writePDF(boxes: boxes, to: temporary)
        case .image: try writePNG(boxes: boxes[0] ?? [], to: temporary)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    // MARK: - Rendering

    private func render(page index: Int, scale: CGFloat) -> CGImage? {
        switch kind {
        case .image:
            return image
        case .pdf:
            guard let page = pdf?.page(at: index) else { return nil }
            let size = Self.displaySize(of: page)
            let width = max(1, Int((size.width * scale).rounded()))
            let height = max(1, Int((size.height * scale).rounded()))
            guard let context = Self.rgbContext(width: width, height: height) else { return nil }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            // draw(with:to:) applies the page's rotation and crop box offset.
            page.draw(with: .cropBox, to: context)
            return context.makeImage()
        }
    }

    /// Page size in points with rotation applied, matching what a viewer shows.
    static func displaySize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        let rotated = abs(page.rotation) % 180 == 90
        return rotated ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Paints the boxes solid black into a fresh RGB bitmap with no alpha channel.
    public static func burn(_ image: CGImage, boxes: [CGRect]) -> CGImage? {
        let width = image.width
        let height = image.height
        guard let context = rgbContext(width: width, height: height) else { return nil }
        context.interpolationQuality = .none
        context.setShouldAntialias(false)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for box in boxes {
            if let pixels = pixelRect(box, width: width, height: height) {
                context.fill(pixels)
            }
        }
        return context.makeImage()
    }

    /// Converts a normalised top-left box to a whole-pixel bottom-left rect.
    /// Edges are rounded outwards so a partly covered pixel is always covered.
    static func pixelRect(_ box: CGRect, width: Int, height: Int) -> CGRect? {
        guard box.width > 0, box.height > 0,
              box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite
        else { return nil }
        // A tiny tolerance absorbs floating-point noise (0.2 + 0.4 = 0.6000000000000001),
        // so boxes on exact pixel edges don't grow by a pixel.
        let tolerance: CGFloat = 1e-6
        let left = max(0, Int(floor(box.minX * CGFloat(width) + tolerance)))
        let top = max(0, Int(floor(box.minY * CGFloat(height) + tolerance)))
        let right = min(width, Int(ceil(box.maxX * CGFloat(width) - tolerance)))
        let bottom = min(height, Int(ceil(box.maxY * CGFloat(height) - tolerance)))
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: height - bottom, width: right - left, height: bottom - top)
    }

    // MARK: - Writing

    private func writePDF(boxes: Boxes, to url: URL) throws {
        guard let pdf, let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw PocketError("Couldn’t create the redacted PDF.") }

        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index),
                  let pixels = render(page: index, scale: Self.exportScale),
                  let burned = Self.burn(pixels, boxes: boxes[index] ?? [])
            else {
                context.closePDF()
                throw PocketError("Couldn’t render page \(index + 1).")
            }
            var mediaBox = CGRect(origin: .zero, size: Self.displaySize(of: page))
            context.beginPage(mediaBox: &mediaBox)
            context.interpolationQuality = .high
            context.draw(burned, in: mediaBox)
            context.endPage()
        }
        context.closePDF()
        try Self.verifyFlattened(url)
    }

    /// Re-opens the export and refuses it if any text, annotation or link survived.
    static func verifyFlattened(_ url: URL) throws {
        guard let check = PDFDocument(url: url) else {
            throw PocketError("Export verification failed: the new PDF couldn’t be read.")
        }
        for index in 0..<check.pageCount {
            guard let page = check.page(at: index) else { continue }
            let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty || !page.annotations.isEmpty {
                throw PocketError("Export verification failed: page \(index + 1) still contains text or annotations.")
            }
        }
    }

    private func writePNG(boxes: [CGRect], to url: URL) throws {
        guard let image, let burned = Self.burn(image, boxes: boxes) else {
            throw PocketError("Couldn’t render the image.")
        }
        // No properties are passed, so no EXIF, GPS or other metadata is written.
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw PocketError("Couldn’t create the PNG.") }
        CGImageDestinationAddImage(destination, burned, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PocketError("Couldn’t write the PNG.")
        }
    }

    // MARK: - Helpers

    static func rgbContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
    }

    /// Full-size image with its EXIF orientation applied.
    public static func orientedImage(_ source: CGImageSource) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0 else {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
