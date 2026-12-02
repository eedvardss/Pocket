import AppKit
import ImageIO
import UniformTypeIdentifiers

public enum PhotoExportFormat: String, CaseIterable, Identifiable, Sendable {
    case png, jpeg, heic, avif, tiff

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .avif: "AVIF"
        case .tiff: "TIFF"
        }
    }

    public var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .avif: UTType("public.avif") ?? .heic
        case .tiff: .tiff
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        default: rawValue
        }
    }

    public var isLossy: Bool { self == .jpeg || self == .heic || self == .avif }
    public var keepsTransparency: Bool { self != .jpeg }

    /// What this Mac can write (AVIF needs a recent macOS).
    public var isWritable: Bool {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains(type.identifier)
    }

    /// The format a photo of this type is saved as by default: PNG stays PNG, everything else is JPEG.
    public static func defaultFor(sourceData data: Data) -> PhotoExportFormat {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) as String? else {
            return .png
        }
        if type == UTType.png.identifier { return .png }
        if type == UTType.heic.identifier { return .heic }
        return .jpeg
    }
}

/// The finished picture: the frame, the cropped photo, the layers on top, rounded corners last.
public enum PhotoComposer {
    /// Draws into a context whose y axis points down, in output pixels. `photo` is drawn into `photoRect`
    /// and clipped to the crop.
    public static func drawOutput(_ document: PhotoDocument, photo: CGImage?, photoRect: CGRect, in context: CGContext,
                                  assets: LayerRenderer.Assets) {
        let outer = CGRect(origin: .zero, size: document.outputSize)
        context.saveGState()
        defer { context.restoreGState() }
        let radius = document.corner
        if radius > 0 {
            context.addPath(CGPath(roundedRect: outer, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
        }
        if document.frame.kind != .none {
            context.setFillColor(document.frame.color.cgColor)
            context.fill(outer)
        }
        if let photo {
            context.saveGState()
            context.clip(to: document.photoRectInOutput)
            context.interpolationQuality = .high
            LayerRenderer.drawImage(photo, in: photoRect, context: context)
            context.restoreGState()
        }
        context.concatenate(document.orientedToOutput)
        let backing = photo.map { LayerRenderer.Backing(image: $0, rect: photoRect.applying(document.orientedToOutput.inverted())) }
        LayerRenderer.draw(document.layers, groups: document.allGroups, in: context, assets: assets, backing: backing)
    }

    /// The full-resolution result, scaled to `size` (the output size when nil). JPEG has no transparency,
    /// so pass a `background` for it.
    public static func render(_ document: PhotoDocument, source: PhotoSource, assets: LayerRenderer.Assets,
                              size: CGSize? = nil, background: CGColor? = nil) throws -> CGImage {
        let processed = PhotoPipeline.process(source.full, document)
        guard let photo = PhotoPipeline.render(processed, rect: document.cropRect, colorSpace: source.colorSpace) else {
            throw PhotoError("The photo couldn’t be rendered. It may be too large.")
        }
        let output = document.outputSize
        let target = size ?? output
        let width = max(1, Int(target.width.rounded())), height = max(1, Int(target.height.rounded()))
        let space = source.colorSpace.supportsOutput ? source.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PhotoError("There isn’t enough memory for an image this large.")
        }
        if let background {
            context.setFillColor(background)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / output.width, y: -CGFloat(height) / output.height)
        drawOutput(document, photo: photo, photoRect: document.photoRectInOutput, in: context, assets: assets)
        guard let image = context.makeImage() else { throw PhotoError("The image couldn’t be finished.") }
        return image
    }

    /// Encodes the picture. `quality` is 0…1 and only used by lossy formats.
    public static func encode(_ image: CGImage, as format: PhotoExportFormat, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw PhotoError("This Mac can’t save \(format.title) images.")
        }
        var properties: [CFString: Any] = [:]
        if format.isLossy { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PhotoError("The \(format.title) file couldn’t be written.") }
        return data as Data
    }

    /// Puts the picture on the clipboard as PNG (and as an image for apps that want one).
    public static func copy(_ image: CGImage, to board: NSPasteboard = .general) throws {
        let png = try encode(image, as: .png, quality: 1)
        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { item.setData(tiff, forType: .tiff) }
        board.writeObjects([item])
    }
}

private extension CGColorSpace {
    /// Bitmap contexts only take RGB spaces.
    var supportsOutput: Bool { model == .rgb }
}
