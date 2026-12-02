import CoreGraphics
import CoreImage
import Foundation

/// How a beautified screenshot looks: what's behind it, how much room it gets, the picture's shape.
public struct BeautifyStyle: Equatable, Codable, Sendable {
    public enum Backdrop: String, CaseIterable, Codable, Sendable {
        case midnight, dawn, ocean, forest, sunset, blur, light, dark, clear

        public var title: String {
            switch self {
            case .blur: "Blurred"
            case .clear: "Transparent"
            default: rawValue.capitalized
            }
        }
    }

    public enum Padding: String, CaseIterable, Codable, Sendable {
        case small, medium, large

        public var title: String { rawValue.capitalized }
        /// Room on each side, as a share of the picture's longer side.
        var share: CGFloat {
            switch self {
            case .small: 0.05
            case .medium: 0.09
            case .large: 0.15
            }
        }
    }

    /// The finished picture's proportions: just around the screenshot, or a fixed shape for posting.
    public enum Size: String, CaseIterable, Codable, Sendable {
        case fit, wide, standard, square

        public var title: String {
            switch self {
            case .fit: "Fit"
            case .wide: "16:9"
            case .standard: "4:3"
            case .square: "Square"
            }
        }

        var ratio: CGFloat? {
            switch self {
            case .fit: nil
            case .wide: 16.0 / 9.0
            case .standard: 4.0 / 3.0
            case .square: 1
            }
        }
    }

    public var backdrop = Backdrop.midnight
    public var padding = Padding.medium
    public var size = Size.fit
    public var rounded = true
    public var shadow = true

    public init(backdrop: Backdrop = .midnight, padding: Padding = .medium, size: Size = .fit, rounded: Bool = true, shadow: Bool = true) {
        self.backdrop = backdrop
        self.padding = padding
        self.size = size
        self.rounded = rounded
        self.shadow = shadow
    }
}

/// Puts a screenshot on a backdrop with room around it, rounded corners and a soft shadow, ready to share.
/// Everything scales with the picture, so a small preview and the full-size result look the same.
public enum Beautifier {
    /// A window captured by macOS (⇧⌘4, Space) already has its rounded corners and its own shadow, with clear
    /// pixels around them; those are kept as they are rather than rounded and shadowed again.
    public static func isShaped(_ image: CGImage) -> Bool {
        guard image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst else { return false }
        let w = image.width, h = image.height
        // Only the four corner pixels are read.
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: w - 1, y: 0), CGPoint(x: 0, y: h - 1), CGPoint(x: w - 1, y: h - 1)]
        return corners.allSatisfy { corner in
            guard let pixel = image.cropping(to: CGRect(origin: corner, size: CGSize(width: 1, height: 1))),
                  let rgba = rgba(pixel) else { return false }
            return rgba[3] == 0
        }
    }

    /// The part of `image` that isn't fully transparent.
    static func visibleBounds(_ image: CGImage) -> CGRect? {
        guard let pixels = rgba(image) else { return nil }
        let w = image.width, h = image.height
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w
            for x in 0..<w where pixels[(row + x) * 4 + 3] != 0 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Top-left origin, as CGImage.cropping(to:) wants.
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// The finished picture, in sRGB with transparency.
    public static func render(_ input: CGImage, style: BeautifyStyle) -> CGImage? {
        let shaped = isShaped(input)
        let image = shaped ? (visibleBounds(input).flatMap { input.cropping(to: $0) } ?? input) : input
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let long = max(w, h)
        let pad = (long * style.padding.share).rounded()
        var canvas = CGSize(width: w + pad * 2, height: h + pad * 2)
        if let ratio = style.size.ratio {
            if canvas.width / canvas.height > ratio {
                canvas.height = (canvas.width / ratio).rounded()
            } else {
                canvas.width = (canvas.height * ratio).rounded()
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        drawBackdrop(style.backdrop, in: context, size: canvas, picture: image)

        let frame = CGRect(x: ((canvas.width - w) / 2).rounded(), y: ((canvas.height - h) / 2).rounded(), width: w, height: h)
        let radius = shaped || !style.rounded ? 0 : min(max(long * 0.0125, 8), 64)
        let shape = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if style.shadow && !shaped {
            let light = [.dawn, .light, .clear].contains(style.backdrop)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -long * 0.012), blur: long * 0.035,
                              color: CGColor(gray: 0, alpha: light ? 0.28 : 0.5))
            context.addPath(shape)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.addPath(shape)
        context.clip()
        if !shaped {
            // Whatever is see-through in a plain screenshot shows white, as it would in a window.
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(frame)
        }
        context.draw(image, in: frame)
        context.restoreGState()
        return context.makeImage()
    }

    // MARK: Backdrops

    private struct Glow {
        var color: (CGFloat, CGFloat, CGFloat)
        /// Centre, from the canvas's centre, as shares of its width and height (y down).
        var x: CGFloat, y: CGFloat
        /// Diameter, as a share of the canvas's longer side.
        var size: CGFloat
    }

    private struct Palette {
        var top: (CGFloat, CGFloat, CGFloat)
        var bottom: (CGFloat, CGFloat, CGFloat)
        var glows: [(CGFloat, CGFloat, CGFloat)]
        var strength: CGFloat
    }

    private static func palette(_ backdrop: BeautifyStyle.Backdrop) -> Palette? {
        switch backdrop {
        case .midnight:
            Palette(top: (0.07, 0.06, 0.16), bottom: (0.03, 0.05, 0.10),
                    glows: [(0.42, 0.25, 0.95), (0.05, 0.55, 0.85), (0.90, 0.25, 0.55)], strength: 0.55)
        case .dawn:
            Palette(top: (0.93, 0.92, 0.99), bottom: (0.97, 0.93, 0.95),
                    glows: [(0.62, 0.55, 1.0), (0.45, 0.78, 1.0), (1.0, 0.62, 0.75)], strength: 0.6)
        case .ocean:
            Palette(top: (0.02, 0.12, 0.22), bottom: (0.01, 0.06, 0.12),
                    glows: [(0.0, 0.55, 0.75), (0.15, 0.85, 0.75), (0.25, 0.35, 0.95)], strength: 0.6)
        case .forest:
            Palette(top: (0.04, 0.13, 0.09), bottom: (0.02, 0.07, 0.05),
                    glows: [(0.20, 0.65, 0.35), (0.70, 0.85, 0.30), (0.05, 0.55, 0.55)], strength: 0.55)
        case .sunset:
            Palette(top: (0.20, 0.06, 0.16), bottom: (0.10, 0.04, 0.12),
                    glows: [(1.0, 0.45, 0.25), (0.95, 0.25, 0.55), (1.0, 0.75, 0.30)], strength: 0.6)
        case .blur, .light, .dark, .clear:
            nil
        }
    }

    private static let places: [(x: CGFloat, y: CGFloat, size: CGFloat)] = [(-0.32, -0.30, 0.75), (0.38, 0.28, 0.70), (0.30, -0.38, 0.45)]

    static func drawBackdrop(_ backdrop: BeautifyStyle.Backdrop, in context: CGContext, size: CGSize, picture: CGImage) {
        let full = CGRect(origin: .zero, size: size)
        switch backdrop {
        case .clear:
            return
        case .light:
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1))
            context.fill(full)
        case .dark:
            context.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            context.fill(full)
        case .blur:
            if let blurred = blurredFill(picture, size: size) {
                context.draw(blurred, in: full)
            } else {
                drawBackdrop(.dark, in: context, size: size, picture: picture)
            }
        default:
            guard let palette = palette(backdrop) else { return }
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            func color(_ c: (CGFloat, CGFloat, CGFloat), _ alpha: CGFloat) -> CGColor {
                CGColor(colorSpace: space, components: [c.0, c.1, c.2, alpha])!
            }
            // Top left to bottom right (Core Graphics' y runs up).
            let base = CGGradient(colorsSpace: space, colors: [color(palette.top, 1), color(palette.bottom, 1)] as CFArray, locations: [0, 1])!
            context.drawLinearGradient(base, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])
            let long = max(size.width, size.height)
            for (index, glow) in palette.glows.enumerated() {
                let place = places[index % places.count]
                let centre = CGPoint(x: size.width / 2 + place.x * size.width, y: size.height / 2 - place.y * size.height)
                let gradient = CGGradient(colorsSpace: space, colors: [color(glow, palette.strength), color(glow, 0)] as CFArray,
                                          locations: [0, 1])!
                context.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre,
                                           endRadius: long * place.size / 2, options: [])
            }
        }
    }

    /// The picture itself, filling the canvas, heavily blurred and a little richer, as frosted glass behind it.
    private static func blurredFill(_ picture: CGImage, size: CGSize) -> CGImage? {
        let source = CIImage(cgImage: picture)
        let scale = max(size.width / source.extent.width, size.height / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let offset = CGAffineTransform(translationX: -(scaled.extent.width - size.width) / 2, y: -(scaled.extent.height - size.height) / 2)
        let blurred = scaled.transformed(by: offset)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: max(size.width, size.height) * 0.04)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35, kCIInputBrightnessKey: -0.06])
            .cropped(to: CGRect(origin: .zero, size: size))
        return CIContext().createCGImage(blurred, from: CGRect(origin: .zero, size: size),
                                         format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    // MARK: Pixels

    /// The image as 8-bit RGBA, top row first.
    static func rgba(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? pixels : nil
    }
}

extension Beautifier {
    /// A small square of a backdrop, for choosing one (the blurred one is made from `picture`).
    public static func swatch(_ backdrop: BeautifyStyle.Backdrop, picture: CGImage, side: Int = 64) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        drawBackdrop(backdrop, in: context, size: CGSize(width: side, height: side), picture: picture)
        return context.makeImage()
    }

    /// `image` scaled down so its longer side is at most `longest` pixels (for quick previews).
    public static func scaled(_ image: CGImage, longest: Int) -> CGImage {
        let long = max(image.width, image.height)
        guard long > longest else { return image }
        let scale = CGFloat(longest) / CGFloat(long)
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage() ?? image
    }
}
