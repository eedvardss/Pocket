import AppKit
import CoreText
import PDFKit
import UniformTypeIdentifiers
import Vision

/// One page of the document being put together: a page of one of the opened files, turned.
public struct PageRef: Identifiable, Equatable, Hashable, Sendable {
    public var id = UUID()
    /// Which opened file (index into the sources).
    public var source: Int
    /// The page in that file.
    public var index: Int
    /// Extra clockwise turn, in quarter turns.
    public var turns = 0

    public init(source: Int, index: Int, turns: Int = 0) {
        self.source = source
        self.index = index
        self.turns = turns
    }
}

/// Page numbers stamped on every page.
public struct PageNumbering: Equatable, Sendable {
    public enum Position: String, CaseIterable, Sendable {
        case bottomCenter = "Bottom Centre", bottomRight = "Bottom Right", bottomLeft = "Bottom Left"
        case topCenter = "Top Centre", topRight = "Top Right", topLeft = "Top Left"
    }

    public enum Format: String, CaseIterable, Sendable {
        case number = "1", ofTotal = "1 of 12", page = "Page 1", pageOfTotal = "Page 1 of 12", dashed = "– 1 –"
    }

    public var position: Position = .bottomCenter
    public var format: Format = .number
    public var start = 1
    public var size: Double = 10
    /// Leave the first page (a cover) unnumbered.
    public var skipFirst = false

    public init() {}

    public func text(page: Int, of total: Int) -> String {
        let n = page + start - 1, last = total + start - 1
        switch format {
        case .number: return "\(n)"
        case .ofTotal: return "\(n) of \(last)"
        case .page: return "Page \(n)"
        case .pageOfTotal: return "Page \(n) of \(last)"
        case .dashed: return "– \(n) –"
        }
    }
}

/// Text stamped across every page.
public struct Watermark: Equatable, Sendable {
    public var text = "CONFIDENTIAL"
    public var opacity: Double = 0.15
    /// As a fraction of the page's shorter side.
    public var size: Double = 0.12
    public var diagonal = true
    public var color: NSColor = .systemRed

    public init() {}
}

/// Who may do what with the saved file.
public struct PDFProtection: Equatable, Sendable {
    /// Needed to open it at all.
    public var openPassword = ""
    /// Needed to change the restrictions; restrictions only apply when this is set.
    public var ownerPassword = ""
    public var allowPrinting = true
    public var allowCopying = true

    public init() {}

    public var isEmpty: Bool { openPassword.isEmpty && ownerPassword.isEmpty }
}

/// Everything about the saved file beyond its pages.
public struct PDFSaveOptions: Sendable {
    public var numbering: PageNumbering?
    public var watermark: Watermark?
    public var protection = PDFProtection()
    public var compression: CompressionLevel?
    public var title: String?
    public var author: String?
    /// Drop title, author, creator and other document info.
    public var stripMetadata = false

    public init() {}
}

/// Builds PDFs from pages of opened files: merging, reordering, turning, stamping, protecting, compressing,
/// splitting, and exporting pages as pictures or text. Opened files are never changed.
public enum PDFStudio {
    // MARK: Opening

    /// Paper for pictures turned into pages: A4, or US Letter where that's used.
    public static var paper: CGSize {
        Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595.28, height: 841.89)
    }

    /// A PDF from a picture: one page, the picture fitted to the paper (turned to match its shape).
    public static func document(fromImage url: URL) -> PDFDocument? {
        guard let image = NSImage(contentsOf: url), image.size.width > 0 else { return nil }
        var paper = paper
        if image.size.width > image.size.height { paper = CGSize(width: paper.height, height: paper.width) }
        guard let page = PDFPage(image: image, options: [
            .mediaBox: CGRect(origin: .zero, size: paper), .upscaleIfSmaller: false, .compressionQuality: 0.9,
        ]) else { return nil }
        let document = PDFDocument()
        document.insert(page, at: 0)
        return document
    }

    // MARK: Building

    /// A new document of `pages` (copies; the sources are untouched), each turned as asked.
    public static func assemble(_ pages: [PageRef], from sources: [PDFDocument]) -> PDFDocument {
        let output = PDFDocument()
        for ref in pages {
            guard sources.indices.contains(ref.source), let page = sources[ref.source].page(at: ref.index)?.copy() as? PDFPage else { continue }
            page.rotation = (page.rotation + ref.turns * 90) % 360
            output.insert(page, at: output.pageCount)
        }
        return output
    }

    /// The finished file's bytes. Stamps are drawn onto each page (text stays text); without stamps the
    /// pages are copied as they are, links and notes included.
    public static func data(_ pages: [PageRef], from sources: [PDFDocument], options: PDFSaveOptions) throws -> Data {
        var document = assemble(pages, from: sources)
        guard document.pageCount > 0 else { throw PocketError("There are no pages to save.") }
        if options.numbering != nil || options.watermark != nil {
            guard let stamped = stamp(document, numbering: options.numbering, watermark: options.watermark) else {
                throw PocketError("The pages couldn’t be stamped.")
            }
            document = stamped
        }
        var attributes = options.stripMetadata ? [:] : (sources.first?.documentAttributes ?? [:])
        if let title = options.title, !title.isEmpty { attributes[PDFDocumentAttribute.titleAttribute] = title }
        if let author = options.author, !author.isEmpty { attributes[PDFDocumentAttribute.authorAttribute] = author }
        attributes[PDFDocumentAttribute.producerAttribute] = options.stripMetadata ? nil : "Pocket"
        document.documentAttributes = attributes

        var writeOptions: [PDFDocumentWriteOption: Any] = [:]
        let protection = options.protection
        if !protection.openPassword.isEmpty { writeOptions[.userPasswordOption] = protection.openPassword }
        if !protection.ownerPassword.isEmpty {
            writeOptions[.ownerPasswordOption] = protection.ownerPassword
            // PDFKit's permissions are a C enum of bits, not a Swift option set.
            var bits = [PDFAccessPermissions.allowsDocumentAssembly, .allowsContentAccessibility, .allowsCommenting, .allowsFormFieldEntry]
            if protection.allowPrinting { bits += [.allowsLowQualityPrinting, .allowsHighQualityPrinting] }
            if protection.allowCopying { bits.append(.allowsContentCopying) }
            writeOptions[.accessPermissionsOption] = bits.reduce(UInt(0)) { $0 | $1.rawValue }
        } else if !protection.openPassword.isEmpty {
            // An open password alone: whoever opens it may do everything.
            writeOptions[.ownerPasswordOption] = protection.openPassword
        }
        if let level = options.compression, let filter = Compressor.pdfFilter(level) {
            writeOptions[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter
        }
        guard let data = document.dataRepresentation(options: writeOptions) else {
            throw PocketError("The PDF couldn’t be written.")
        }
        return data
    }

    /// Redraws every page with page numbers and a watermark on top.
    static func stamp(_ document: PDFDocument, numbering: PageNumbering?, watermark: Watermark?) -> PDFDocument? {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        let total = document.pageCount
        for index in 0..<total {
            guard let page = document.page(at: index) else { continue }
            // The page as it's seen, turned upright.
            let bounds = page.bounds(for: .cropBox)
            let turned = page.rotation % 180 != 0
            let size = turned ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            var box = CGRect(origin: .zero, size: size)
            context.beginPage(mediaBox: &box)
            context.saveGState()
            page.transform(context, for: .cropBox)
            page.draw(with: .cropBox, to: context)
            context.restoreGState()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            if let watermark, !watermark.text.isEmpty { drawWatermark(watermark, in: box) }
            if let numbering, !(numbering.skipFirst && index == 0) {
                drawNumber(numbering.text(page: index + 1, of: total), numbering, in: box)
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPage()
        }
        context.closePDF()
        return PDFDocument(data: data as Data)
    }

    public static func drawNumber(_ text: String, _ style: PageNumbering, in box: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: style.size), .foregroundColor: NSColor(white: 0.2, alpha: 1),
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let margin = max(18, box.width * 0.05)
        let x: CGFloat = switch style.position {
        case .bottomLeft, .topLeft: margin
        case .bottomRight, .topRight: box.width - margin - size.width
        case .bottomCenter, .topCenter: (box.width - size.width) / 2
        }
        let top = [.topCenter, .topRight, .topLeft].contains(style.position)
        let y = top ? box.height - margin - size.height : margin
        string.draw(at: CGPoint(x: x, y: y))
    }

    public static func drawWatermark(_ watermark: Watermark, in box: CGRect) {
        let size = min(box.width, box.height) * watermark.size
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: watermark.color.withAlphaComponent(watermark.opacity),
        ]
        let string = NSAttributedString(string: watermark.text, attributes: attributes)
        let textSize = string.size()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: box.midX, y: box.midY)
        if watermark.diagonal { context.rotate(by: atan2(box.height, box.width)) }
        string.draw(at: CGPoint(x: -textSize.width / 2, y: -textSize.height / 2))
        context.restoreGState()
    }

    // MARK: Splitting and exporting

    /// Page groups for splitting: every `n` pages.
    public static func chunks(_ pages: [PageRef], every n: Int) -> [[PageRef]] {
        let n = max(1, n)
        return stride(from: 0, to: pages.count, by: n).map { Array(pages[$0..<min(pages.count, $0 + n)]) }
    }

    /// Page groups from ranges like "1-3, 5, 8-10" (1-based); nil when they don't make sense.
    public static func ranges(_ text: String, in pages: [PageRef]) -> [[PageRef]]? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty else { return nil }
        var groups: [[PageRef]] = []
        for part in parts where !part.isEmpty {
            let dashes: Set<Character> = ["-", "–"]
            let pieces = part.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                .flatMap { $0.split(separator: "–", maxSplits: 1, omittingEmptySubsequences: false) }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(pieces.count) else { return nil }
            // "8-" runs to the end, "-3" from the start; anything that isn't a number is refused.
            let first: Int, last: Int
            if pieces.count == 1 {
                guard let page = Int(pieces[0]) else { return nil }
                first = page
                last = page
            } else {
                guard let start = pieces[0].isEmpty ? 1 : Int(pieces[0]), let end = pieces[1].isEmpty ? pages.count : Int(pieces[1]),
                      !(pieces[0].isEmpty && pieces[1].isEmpty) else { return nil }
                first = start
                last = end
            }
            _ = dashes
            guard first >= 1, last >= first, last <= pages.count else { return nil }
            groups.append(Array(pages[(first - 1)..<last]))
        }
        return groups.isEmpty ? nil : groups
    }

    /// Writes each group as its own PDF in `folder`: "name 1.pdf", "name 2.pdf"…
    public static func split(_ groups: [[PageRef]], from sources: [PDFDocument], name: String, into folder: URL,
                             options: PDFSaveOptions = PDFSaveOptions()) throws -> [URL] {
        var written: [URL] = []
        do {
            for (index, group) in groups.enumerated() {
                let url = FileNaming.unique(folder.appendingPathComponent("\(name) \(index + 1).pdf"))
                try data(group, from: sources, options: options).write(to: url, options: .withoutOverwriting)
                written.append(url)
            }
        } catch {
            // All or nothing: half a split is more confusing than none.
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return written
    }

    /// A page drawn as a picture at `dpi`, upright and on white.
    public static func image(of page: PDFPage, dpi: Double, turns: Int = 0) -> CGImage? {
        let bounds = page.bounds(for: .cropBox)
        let rotation = (page.rotation + turns * 90) % 360
        let turned = rotation % 180 != 0
        let scale = dpi / 72
        let width = Int(((turned ? bounds.height : bounds.width) * scale).rounded())
        let height = Int(((turned ? bounds.width : bounds.height) * scale).rounded())
        guard width > 0, height > 0, width * height < 400_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        // Extra turns are applied around the page here, never by changing the page itself (which other
        // code, such as thumbnails, may be reading at the same time).
        if turns % 4 != 0 {
            let upright = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
            context.translateBy(x: upright.width / 2, y: upright.height / 2)
            context.rotate(by: -CGFloat(turns % 4) * .pi / 2)
            let before = page.rotation % 180 != 0 ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            context.translateBy(x: -before.width / 2, y: -before.height / 2)
        }
        page.transform(context, for: .cropBox)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }

    /// Every page as a PNG or JPEG in `folder`: "name 1.png"…
    public static func exportImages(_ pages: [PageRef], from sources: [PDFDocument], name: String, into folder: URL,
                                    dpi: Double, jpeg: Bool) throws -> [URL] {
        var urls: [URL] = []
        for (number, ref) in pages.enumerated() {
            guard let page = sources[ref.source].page(at: ref.index), let image = image(of: page, dpi: dpi, turns: ref.turns) else { continue }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let data = jpeg ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
                                  : rep.representation(using: .png, properties: [:]) else { continue }
            let url = FileNaming.unique(folder.appendingPathComponent("\(name) \(number + 1).\(jpeg ? "jpg" : "png")"))
            try data.write(to: url, options: .withoutOverwriting)
            urls.append(url)
        }
        guard !urls.isEmpty else { throw PocketError("No pages could be drawn.") }
        return urls
    }

    /// All the text, page by page.
    public static func text(_ pages: [PageRef], from sources: [PDFDocument]) -> String {
        pages.compactMap { sources[$0.source].page(at: $0.index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// A blank page the size of `like` (or the paper size).
    public static func blankDocument(like page: PDFPage?) -> PDFDocument {
        let size = page?.bounds(for: .mediaBox).size ?? paper
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let document = PDFDocument()
        if let blank = PDFPage(image: image, options: [.mediaBox: CGRect(origin: .zero, size: size)]) { document.insert(blank, at: 0) }
        return document
    }
}

// MARK: - Making scanned pages searchable

extension PDFStudio {
    /// A page with no real text on it (a scan or a photo of paper).
    public static func isScanned(_ page: PDFPage) -> Bool {
        (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count < 12
    }

    /// One recognition at a time: two at once (a warm-up and a real one) can come back empty.
    private static let recognitionLock = NSLock()

    /// The text macOS reads on a picture: each line and where it is (0…1, origin bottom left).
    static func recognize(_ image: CGImage) throws -> [(text: String, box: CGRect)] {
        recognitionLock.lock()
        defer { recognitionLock.unlock() }
        return try recognizeUnlocked(image)
    }

    private static func recognizeUnlocked(_ image: CGImage) throws -> [(text: String, box: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return nil }
            return (candidate.string, observation.boundingBox)
        }
    }

    /// Reads a whole page: at once, and if that finds next to nothing (small print on a big, mostly empty
    /// page is easily missed), again in overlapping strips, keeping each line once.
    static func recognizePage(_ image: CGImage) throws -> [(text: String, box: CGRect)] {
        let whole = try recognize(image)
        guard whole.count < 3 else { return whole }
        let strips = 4, overlap = 0.08
        let height = Double(image.height), width = Double(image.width)
        var lines = whole
        for strip in 0..<strips {
            // Strips from the top; boxes come back with their origin at the bottom left.
            let top = max(0, Double(strip) / Double(strips) - overlap)
            let bottom = min(1, Double(strip + 1) / Double(strips) + overlap)
            let rect = CGRect(x: 0, y: top * height, width: width, height: (bottom - top) * height).integral
            guard let piece = image.cropping(to: rect) else { continue }
            for line in try recognize(piece) {
                // Back into the whole page's coordinates.
                let box = CGRect(x: line.box.minX, y: (1 - bottom) + line.box.minY * (bottom - top),
                                 width: line.box.width, height: line.box.height * (bottom - top))
                let duplicate = lines.contains { other in
                    let shared = other.box.intersection(box)
                    return !shared.isNull && shared.width * shared.height > 0.3 * min(box.width * box.height, other.box.width * other.box.height)
                }
                if !duplicate { lines.append((line.text, box)) }
            }
        }
        return lines
    }

    /// Dots per inch for reading a page's text: 300, or less for oversized pages (a photo of paper saved
    /// at its pixel size), so the picture is about 3000 pixels on its long side.
    static func readingDPI(for page: PDFPage) -> Double {
        let box = page.bounds(for: .cropBox)
        return min(300, 3000 / Double(max(box.width, box.height, 1)) * 72)
    }

    /// A one-page PDF: the page as it was, with the text macOS reads on it laid over invisibly, so it can
    /// be selected, copied and searched while looking exactly the same. Nil when no text was found. (The
    /// document is returned, not its page: a page whose document is gone loses its text.)
    static func searchablePage(_ page: PDFPage) throws -> PDFDocument? {
        guard let image = image(of: page, dpi: readingDPI(for: page)) else { return nil }
        let lines = try recognizePage(image)
        guard !lines.isEmpty else { return nil }
        let bounds = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPage(mediaBox: &box)
        context.saveGState()
        page.transform(context, for: .cropBox)
        page.draw(with: .cropBox, to: context)
        context.restoreGState()
        context.setTextDrawingMode(.invisible)
        for line in lines {
            let rect = CGRect(x: line.box.minX * size.width, y: line.box.minY * size.height,
                              width: line.box.width * size.width, height: line.box.height * size.height)
            guard rect.width > 1, rect.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, rect.height * 0.9, nil)
            let string = NSAttributedString(string: line.text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let ctLine = CTLineCreateWithAttributedString(string)
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            guard width > 0 else { continue }
            // Stretched to the line's real width, so selecting covers what you see.
            context.saveGState()
            context.textMatrix = .identity
            context.translateBy(x: rect.minX, y: rect.minY + rect.height * 0.18)
            context.scaleBy(x: rect.width / CGFloat(width), y: 1)
            context.textPosition = .zero
            CTLineDraw(ctLine, context)
            context.restoreGState()
        }
        context.endPage()
        context.closePDF()
        return PDFDocument(data: data as Data)
    }

    /// Gets text recognition ready in the background. The first use after the app is built or updated
    /// prepares macOS's model, which can take half a minute; afterwards a page takes a fraction of a second.
    /// Call it as soon as reading text looks likely (a scanned PDF opened).
    public static func warmUpTextRecognition() {
        guard !warmedUp.swap(true) else { return }
        DispatchQueue.global(qos: .utility).async {
            let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.setFillColor(.white)
            context?.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            if let image = context?.makeImage() { _ = try? recognize(image) }
        }
    }

    private static let warmedUp = AtomicFlag()

    /// A copy of the document whose scanned pages carry their text (pages that already had text are
    /// copied as they are). `progress` gets 0…1; stops early when `cancelled` says so.
    public static func makeSearchable(_ document: PDFDocument, progress: @escaping @Sendable (Double) -> Void = { _ in },
                                      cancelled: @escaping @Sendable () -> Bool = { false }) throws -> (document: PDFDocument, recognized: Int) {
        let output = PDFDocument()
        var recognized = 0
        for index in 0..<document.pageCount {
            if cancelled() { throw CancellationError() }
            progress(Double(index) / Double(document.pageCount))
            guard let page = document.page(at: index) else { continue }
            if isScanned(page), let searchable = try searchablePage(page), let newPage = searchable.page(at: 0) {
                output.insert(newPage, at: output.pageCount)
                recognized += 1
            } else if let copy = page.copy() as? PDFPage {
                output.insert(copy, at: output.pageCount)
            }
            progress(Double(index + 1) / Double(document.pageCount))
        }
        return (output, recognized)
    }
}

/// A flag set once, from any thread.
final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    /// Sets the flag; returns what it was before.
    func swap(_ new: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let old = value
        value = new
        return old
    }
}
