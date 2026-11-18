import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// PNG, vector PDF and SVG export, using the same renderer as the canvas.
public enum SketchExport {
    public static let padding: CGFloat = 32

    /// Page bounds that contain the shapes, with padding.
    public static func bounds(of shapes: [Shape], lookup: [String: Shape]) -> CGRect {
        var rect = CGRect.null
        for shape in shapes {
            if shape.kind == .arrow {
                let layout = Arrows.layout(shape, shapes: lookup)
                rect = rect.union(CGRect.bounding(layout.polyline).insetBy(dx: -shape.strokeWidth * 3 - 8, dy: -shape.strokeWidth * 3 - 8))
            } else {
                rect = rect.union(ShapeGeometry.renderBounds(shape))
            }
        }
        return rect.isNull ? CGRect(x: 0, y: 0, width: 1, height: 1) : rect.insetBy(dx: -padding, dy: -padding).integral
    }

    // MARK: PNG

    public static func png(_ shapes: [Shape], allShapes: [Shape]? = nil, renderer: SketchRenderer, scale: CGFloat = 2, transparent: Bool = false) -> Data? {
        let lookup = Dictionary((allShapes ?? shapes).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let area = bounds(of: shapes, lookup: lookup)
        let width = Int(ceil(area.width * scale)), height = Int(ceil(area.height * scale))
        guard width > 0, height > 0, width * height < 400_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        if !transparent {
            context.setFillColor(renderer.theme.background)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        flipToPage(context, area: area, scale: scale, pixelHeight: CGFloat(height))
        drawShapes(shapes, lookup: lookup, renderer: renderer, context: context)
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: PDF

    /// A true vector PDF: paths stay paths, text stays text.
    public static func pdf(_ shapes: [Shape], allShapes: [Shape]? = nil, renderer: SketchRenderer, transparent: Bool = false) -> Data? {
        let lookup = Dictionary((allShapes ?? shapes).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let area = bounds(of: shapes, lookup: lookup)
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: area.size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, [kCGPDFContextCreator: "Pocket Sketch"] as CFDictionary)
        else { return nil }
        context.beginPDFPage(nil)
        if !transparent {
            context.setFillColor(renderer.theme.background)
            context.fill(mediaBox)
        }
        flipToPage(context, area: area, scale: 1, pixelHeight: area.height)
        drawShapes(shapes, lookup: lookup, renderer: renderer, context: context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    static func flipToPage(_ context: CGContext, area: CGRect, scale: CGFloat, pixelHeight: CGFloat) {
        context.translateBy(x: 0, y: pixelHeight)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -area.minX, y: -area.minY)
    }

    private static func drawShapes(_ shapes: [Shape], lookup: [String: Shape], renderer: SketchRenderer, context: CGContext) {
        // The full lookup lets arrows bound to unexported shapes keep pointing the same way.
        renderer.draw(shapes, in: context, lookup: lookup)
    }

    // MARK: SVG

    /// SVG with real vector paths, built from the same drawing operations as the canvas.
    /// Text becomes glyph outlines, so it looks the same without the fonts installed.
    public static func svg(_ shapes: [Shape], allShapes: [Shape]? = nil, renderer: SketchRenderer, transparent: Bool = true) -> String {
        let lookup = Dictionary((allShapes ?? shapes).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let area = bounds(of: shapes, lookup: lookup)
        let writer = SVGWriter(image: renderer.image)
        let body = writer.write(renderer.operations(shapes, lookup: lookup))
        var background = ""
        if !transparent {
            background = "<rect x=\"\(fmt(area.minX))\" y=\"\(fmt(area.minY))\" width=\"\(fmt(area.width))\" height=\"\(fmt(area.height))\" fill=\"\(SVGWriter.hex(renderer.theme.background))\"/>\n"
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(fmt(area.minX)) \(fmt(area.minY)) \(fmt(area.width)) \(fmt(area.height))" width="\(fmt(area.width))" height="\(fmt(area.height))">
        \(writer.defs.isEmpty ? "" : "<defs>\n\(writer.defs)</defs>\n")\(background)\(body)</svg>

        """
    }

    static func fmt(_ value: CGFloat) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.2f", rounded)
    }
}
