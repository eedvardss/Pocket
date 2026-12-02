import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public struct PhotoError: LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The photo being edited: its original bytes (kept unchanged), a screen-sized copy for fast previews,
/// and the full-size image for export.
public final class PhotoSource: @unchecked Sendable {
    public let data: Data
    /// The file name it came from, without extension ("Pasted image" when pasted).
    public let name: String
    /// Upright pixels.
    public let size: CGSize
    /// A copy no larger than `previewSide` on its longer side, upright.
    public let preview: CGImage
    public let colorSpace: CGColorSpace
    private let lock = NSLock()
    private var cachedFull: CIImage?

    public static let previewSide: CGFloat = 2400

    public init(data: Data, name: String) throws {
        self.data = data
        self.name = name
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
           let full = CIImage(data: data, options: [.applyOrientationProperty: true]), full.extent.width >= 1 {
            let extent = full.extent
            size = CGSize(width: extent.width.rounded(), height: extent.height.rounded())
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(min(Self.previewSide, max(size.width, size.height))),
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw PhotoError("This image couldn’t be read.")
            }
            preview = thumbnail
            let space = thumbnail.colorSpace
            colorSpace = space?.model == .rgb ? space! : CGColorSpace(name: CGColorSpace.sRGB)!
            cachedFull = full.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        } else if let image = NSImage(data: data), image.size.width > 0, let raster = Self.rasterize(image) {
            // Vector files (SVG, PDF, EPS) are drawn once at twice their size.
            size = CGSize(width: raster.width, height: raster.height)
            preview = raster
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            cachedFull = CIImage(cgImage: raster)
        } else {
            throw PhotoError("This file isn’t an image Pocket can open.")
        }
    }

    public convenience init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data, name: url.deletingPathExtension().lastPathComponent)
    }

    /// The full-size image, upright, with its origin at zero.
    public var full: CIImage {
        lock.lock(); defer { lock.unlock() }
        if let cachedFull { return cachedFull }
        let image = CIImage(cgImage: preview)
        cachedFull = image
        return image
    }

    private static func rasterize(_ image: NSImage) -> CGImage? {
        let scale: CGFloat = image.representations.contains { $0 is NSBitmapImageRep } ? 1 : 2
        let width = Int((image.size.width * scale).rounded()), height = Int((image.size.height * scale).rounded())
        guard width > 0, height > 0, width * height < 400_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.current = previous
        return context.makeImage()
    }
}

/// Turns, straightens, warps, adjusts and filters the photo with Core Image. Distances that depend on the
/// image's size (blur, sharpening, grain) are scaled, so the preview copy looks like the full-size export.
public enum PhotoPipeline {
    public static let context = CIContext(options: [.cacheIntermediates: false])

    /// The photo with every photo setting applied, in oriented space at the input's scale. `upright` is
    /// the upright photo at some scale of `document.sourceSize`, origin at zero.
    public static func process(_ upright: CIImage, _ document: PhotoDocument, filter: Bool = true) -> CIImage {
        let scale = upright.extent.width / max(1, document.sourceSize.width)
        var image = orient(upright, document.geometry)
        image = warp(image, document.geometry)
        image = adjust(image, document.adjust, scale: scale, stage: .tone)
        if filter, document.filter != .original, document.filterAmount > 0 {
            image = applyFilter(document.filter, to: image, amount: document.filterAmount / 100, scale: scale)
        }
        image = adjust(image, document.adjust, scale: scale, stage: .finish)
        return image
    }

    /// Renders `image` (oriented space, origin zero) to pixels, optionally only the part in `rect` (top-left
    /// coordinates in that space).
    public static func render(_ image: CIImage, rect: CGRect? = nil, colorSpace: CGColorSpace) -> CGImage? {
        let extent = image.extent
        var region = extent
        if let rect {
            region = CGRect(x: rect.minX, y: extent.height - rect.maxY, width: rect.width, height: rect.height).intersection(extent)
        }
        guard region.width >= 1, region.height >= 1 else { return nil }
        return context.createCGImage(image, from: region.integral, format: .RGBA8, colorSpace: colorSpace)
    }

    // MARK: Geometry

    private static func normalized(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    static func orient(_ image: CIImage, _ geometry: Geometry) -> CIImage {
        var image = image
        for _ in 0..<(geometry.quarterTurns % 4) {
            // Clockwise on screen is a negative angle with Core Image's upward y axis.
            image = normalized(image.transformed(by: CGAffineTransform(rotationAngle: -.pi / 2)))
        }
        if geometry.flipH { image = normalized(image.transformed(by: CGAffineTransform(scaleX: -1, y: 1))) }
        if geometry.flipV { image = normalized(image.transformed(by: CGAffineTransform(scaleX: 1, y: -1))) }
        // Rotations land a hair off whole pixels.
        let extent = image.extent
        return image.cropped(to: CGRect(x: 0, y: 0, width: extent.width.rounded(), height: extent.height.rounded()))
    }

    /// How much a straightened photo is enlarged so it still fills its rectangle.
    public static func straightenScale(_ degrees: Double, size: CGSize) -> CGFloat {
        let angle = abs(degrees) * .pi / 180
        let (w, h) = (size.width, size.height)
        guard w > 0, h > 0 else { return 1 }
        return max((w * cos(angle) + h * sin(angle)) / w, (w * sin(angle) + h * cos(angle)) / h)
    }

    static func warp(_ image: CIImage, _ geometry: Geometry) -> CIImage {
        guard geometry.hasWarp else { return image }
        let bounds = image.extent
        let (w, h) = (bounds.width, bounds.height)
        var result = image
        if geometry.straighten != 0 {
            let k = straightenScale(geometry.straighten, size: bounds.size)
            let transform = CGAffineTransform(translationX: w / 2, y: h / 2)
                .rotated(by: -geometry.straighten * .pi / 180)
                .scaledBy(x: k, y: k)
                .translatedBy(x: -w / 2, y: -h / 2)
            result = result.clampedToExtent().transformed(by: transform).cropped(to: bounds)
        }
        if geometry.perspectiveV != 0 || geometry.perspectiveH != 0 {
            // Only ever widens an edge, so the warped photo still covers the whole rectangle.
            var topLeft = CGPoint(x: 0, y: h), topRight = CGPoint(x: w, y: h)
            var bottomLeft = CGPoint.zero, bottomRight = CGPoint(x: w, y: 0)
            let dv = abs(geometry.perspectiveV) / 100 * 0.3 * w
            if geometry.perspectiveV > 0 { topLeft.x -= dv; topRight.x += dv } else { bottomLeft.x -= dv; bottomRight.x += dv }
            let dh = abs(geometry.perspectiveH) / 100 * 0.3 * h
            if geometry.perspectiveH > 0 { topRight.y += dh; bottomRight.y -= dh } else { topLeft.y += dh; bottomLeft.y -= dh }
            result = result.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": CIVector(cgPoint: topLeft), "inputTopRight": CIVector(cgPoint: topRight),
                "inputBottomLeft": CIVector(cgPoint: bottomLeft), "inputBottomRight": CIVector(cgPoint: bottomRight),
            ]).cropped(to: bounds)
        }
        return result
    }

    // MARK: Adjustments

    enum Stage { case tone, finish }

    static func adjust(_ image: CIImage, _ a: Adjustments, scale: CGFloat, stage: Stage) -> CIImage {
        let bounds = image.extent
        var image = image
        switch stage {
        case .tone:
            if a.exposure != 0 {
                image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a.exposure / 100 * 2])
            }
            if a.brightness != 0 || a.contrast != 0 || a.saturation != 0 {
                image = image.applyingFilter("CIColorControls", parameters: [
                    kCIInputBrightnessKey: a.brightness / 100 * 0.25,
                    kCIInputContrastKey: 1 + a.contrast / 100 * (a.contrast > 0 ? 0.5 : 0.6),
                    kCIInputSaturationKey: 1 + a.saturation / 100,
                ])
            }
            if a.highlights != 0 || a.shadows != 0 {
                let s = a.shadows / 100 * 0.14, hi = a.highlights / 100 * 0.14
                image = image.applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputPoint1": CIVector(x: 0.25, y: 0.25 + s),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5 + (s + hi) / 4),
                    "inputPoint3": CIVector(x: 0.75, y: 0.75 + hi),
                    "inputPoint4": CIVector(x: 1, y: 1),
                ])
            }
            if a.vibrance != 0 {
                image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": a.vibrance / 100])
            }
            if a.temperature != 0 || a.tint != 0 {
                // A lower target neutral warms the picture; a negative tint offset turns it magenta.
                image = image.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6500 - a.temperature / 100 * 2500, y: -a.tint / 100 * 60),
                ])
            }
        case .finish:
            if a.sharpness > 0 {
                image = image.applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: max(0.5, 2.5 * scale), kCIInputIntensityKey: a.sharpness / 100 * 1.2,
                ])
            }
            if a.blur > 0 {
                let radius = a.blur / 100 * min(bounds.width, bounds.height) * 0.025
                image = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            }
            if a.vignette != 0 {
                image = vignette(image, amount: a.vignette / 100, bounds: bounds)
            }
            if a.grain > 0 {
                image = grain(image, amount: a.grain / 100, scale: scale, bounds: bounds)
            }
        }
        return image.cropped(to: bounds)
    }

    static func vignette(_ image: CIImage, amount: Double, bounds: CGRect) -> CIImage {
        let radius = hypot(bounds.width, bounds.height) / 2
        return image.applyingFilter("CIVignetteEffect", parameters: [
            kCIInputCenterKey: CIVector(x: bounds.midX, y: bounds.midY),
            kCIInputRadiusKey: radius * 0.95,
            kCIInputIntensityKey: amount,
            "inputFalloff": 0.6,
        ])
    }

    static func grain(_ image: CIImage, amount: Double, scale: CGFloat, bounds: CGRect) -> CIImage {
        guard let random = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
        // Grey noise around mid-grey: soft light leaves mid-grey alone, so only the noise shows.
        let spread = amount * 0.45
        let noise = random
            .transformed(by: CGAffineTransform(scaleX: max(1, 1.4 * scale), y: max(1, 1.4 * scale)))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: spread, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: spread, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: spread, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0.5 - spread / 2, y: 0.5 - spread / 2, z: 0.5 - spread / 2, w: 0),
            ])
            .cropped(to: bounds)
        return noise.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
    }

    // MARK: Filters

    /// One of the looks, mixed with the unfiltered picture by `amount` (0…1).
    public static func applyFilter(_ filter: PhotoFilter, to image: CIImage, amount: Double, scale: CGFloat) -> CIImage {
        let bounds = image.extent
        let looked = look(filter, image, scale: scale).cropped(to: bounds)
        guard amount < 1 else { return looked }
        return image.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: looked, kCIInputTimeKey: amount])
            .cropped(to: bounds)
    }

    private static func controls(_ image: CIImage, brightness: Double = 0, contrast: Double = 1, saturation: Double = 1) -> CIImage {
        image.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation,
        ])
    }

    private static func warmth(_ image: CIImage, kelvin: Double) -> CIImage {
        image.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: kelvin, y: 0),
        ])
    }

    private static func curve(_ image: CIImage, _ points: [CGFloat]) -> CIImage {
        image.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: points[0]), "inputPoint1": CIVector(x: 0.25, y: points[1]),
            "inputPoint2": CIVector(x: 0.5, y: points[2]), "inputPoint3": CIVector(x: 0.75, y: points[3]),
            "inputPoint4": CIVector(x: 1, y: points[4]),
        ])
    }

    private static func look(_ filter: PhotoFilter, _ image: CIImage, scale: CGFloat) -> CIImage {
        let bounds = image.extent
        switch filter {
        case .original:
            return image
        case .cinematic:
            // Teal shadows, warm highlights, a little less colour and more punch.
            let graded = controls(image, contrast: 1.2, saturation: 0.78).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.06, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1.0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.9, w: 0),
                "inputBiasVector": CIVector(x: -0.04, y: 0.01, z: 0.07, w: 0),
            ])
            return vignette(graded, amount: 0.35, bounds: bounds)
        case .warm:
            return controls(warmth(image, kelvin: 4300), saturation: 1.1)
        case .cool:
            return controls(warmth(image, kelvin: 10500), saturation: 0.94)
        case .vintage:
            let base = image.applyingFilter("CIPhotoEffectTransfer")
            return curve(controls(base, contrast: 0.92, saturation: 0.85), [0.06, 0.28, 0.52, 0.76, 0.95])
        case .noir:
            return image.applyingFilter("CIPhotoEffectNoir")
        case .fade:
            return image.applyingFilter("CIPhotoEffectFade")
        case .dramatic:
            let punchy = controls(image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.15]),
                                  contrast: 1.35, saturation: 0.78)
            return vignette(punchy, amount: 0.7, bounds: bounds)
        case .mono:
            return image.applyingFilter("CIPhotoEffectMono")
        case .sepia:
            return image.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 0.9])
        case .film:
            let base = controls(image.applyingFilter("CIPhotoEffectInstant"), contrast: 1.06)
            return grain(base, amount: 0.35, scale: scale, bounds: bounds)
        case .matte:
            return curve(controls(image, contrast: 0.94, saturation: 0.88), [0.09, 0.3, 0.52, 0.74, 0.93])
        }
    }

    /// Small previews of every filter, made from the centre of a small copy of the photo.
    public static func thumbnails(of image: CIImage, side: CGFloat = 132) -> [PhotoFilter: CGImage] {
        let extent = image.extent
        let crop = min(extent.width, extent.height)
        let square = image.cropped(to: CGRect(x: extent.midX - crop / 2, y: extent.midY - crop / 2, width: crop, height: crop))
        let small = normalized(square.transformed(by: CGAffineTransform(scaleX: side / crop, y: side / crop)))
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        var result: [PhotoFilter: CGImage] = [:]
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        for filter in PhotoFilter.allCases {
            let looked = look(filter, small, scale: side / crop).cropped(to: small.extent)
            result[filter] = context.createCGImage(looked, from: small.extent, format: .RGBA8, colorSpace: space)
        }
        return result
    }
}
