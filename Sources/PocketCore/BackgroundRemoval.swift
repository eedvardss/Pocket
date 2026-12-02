import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import ImageIO
import Vision

/// Cuts the subject out of a picture, leaving the background transparent: macOS's own subject lifting
/// (people, pets, objects) first, and for a plain background (a logo, a signature on paper) the
/// background colour around the edges. Everything runs on the Mac.
public enum BackgroundRemover {
    public enum Method: Equatable, Sendable {
        /// macOS found the subject.
        case subject
        /// The plain colour around the edges was taken away.
        case solidColor
    }

    public struct Result: @unchecked Sendable {
        public var image: CGImage
        public var method: Method
    }

    static let context = CIContext()

    /// The picture with its background made transparent, cropped to the subject when `crop` is on.
    public static func remove(from image: CGImage, crop: Bool = false) throws -> Result {
        if let subject = try? liftSubject(image, crop: crop) {
            return Result(image: subject, method: .subject)
        }
        if let cut = removeSolidBackground(image, crop: crop) {
            return Result(image: cut, method: .solidColor)
        }
        throw PocketError("No subject or plain background was found in this picture.")
    }

    public static func remove(fromFile url: URL, crop: Bool = false) throws -> Result {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 8192,
              ] as CFDictionary) else {
            throw PocketError("“\(url.lastPathComponent)” couldn’t be read as a picture.")
        }
        return try remove(from: image, crop: crop)
    }

    /// Vision's foreground mask: every subject it finds, kept together.
    static func liftSubject(_ image: CGImage, crop: Bool) throws -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return nil }
        let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                         croppedToInstancesExtent: crop)
        let masked = CIImage(cvPixelBuffer: buffer)
        return context.createCGImage(masked, from: masked.extent, format: .RGBA8,
                                     colorSpace: image.colorSpace?.model == .rgb ? image.colorSpace : CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Takes away pixels close to the colour that fills the picture's edges, softly at the boundary.
    /// Nil when the edges aren't one plain colour.
    static func removeSolidBackground(_ image: CGImage, crop: Bool, tolerance: Double = 0.12) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 2, height > 2 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The edge pixels: their median colour, and whether most of them are close to it.
        var edge: [(Int, Int, Int)] = []
        let step = max(1, (width + height) / 400)
        for x in Swift.stride(from: 0, to: width, by: step) {
            for y in [0, height - 1] { let i = (y * width + x) * 4; edge.append((Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))) }
        }
        for y in Swift.stride(from: 0, to: height, by: step) {
            for x in [0, width - 1] { let i = (y * width + x) * 4; edge.append((Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))) }
        }
        func median(_ values: [Int]) -> Int { values.sorted()[values.count / 2] }
        let background = (median(edge.map(\.0)), median(edge.map(\.1)), median(edge.map(\.2)))
        let limit = tolerance * 255 * 1.732
        func distance(_ r: Int, _ g: Int, _ b: Int) -> Double {
            let dr = Double(r - background.0), dg = Double(g - background.1), db = Double(b - background.2)
            return (dr * dr + dg * dg + db * db).squareRoot()
        }
        let close = edge.filter { distance($0.0, $0.1, $0.2) <= limit }.count
        guard Double(close) / Double(edge.count) > 0.8 else { return nil }
        // Fully clear well inside the tolerance, fading to opaque just outside it.
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let d = distance(Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
                let alpha = min(1, max(0, (d - limit * 0.6) / (limit * 0.8)))
                if alpha < 1 {
                    for c in 0..<4 { bytes[i + c] = UInt8(Double(bytes[i + c]) * alpha) }
                }
                if alpha > 0.05 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, let cut = context.makeImage() else { return nil }
        guard crop else { return cut }
        return cut.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}
