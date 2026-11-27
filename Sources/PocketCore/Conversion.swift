import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fast local conversions: ImageIO for images, FFmpeg for audio and video.
/// Anything these can't handle falls through to the bundled web converter.
public enum NativeConverter {
    public static let videoExtensions: Set<String> = Set(videoTargets)
    public static let audioExtensions: Set<String> = Set(audioTargets)

    /// What each kind of file can become here, most useful first. Each pair is checked by a real
    /// conversion in ConversionMatrixTests.
    public static let videoTargets = ["mp4", "mov", "m4v", "mkv", "webm", "gif", "avi"]
    public static let audioTargets = ["mp3", "m4a", "wav", "flac", "aac", "ogg", "opus"]
    public static let imageTargets = ["png", "jpg", "heic", "pdf", "tiff", "avif", "gif", "bmp", "ico"]
    /// A PDF's first page as a picture.
    public static let pdfTargets = ["png", "jpg", "heic", "tiff"]

    /// Every format a file with this extension can be converted into (never its own), most useful first.
    /// Empty for kinds of file only the web converter knows.
    public static func targets(forExtension rawExtension: String) -> [String] {
        let ext = rawExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let targets: [String]
        if ext == "gif" {
            // An animation: into video (it has no sound), or its first frame as a picture.
            targets = videoTargets + imageTargets
        } else if videoExtensions.contains(ext) || type?.conforms(to: .movie) == true {
            // Video, or just its sound.
            targets = videoTargets + audioTargets
        } else if audioExtensions.contains(ext) || type?.conforms(to: .audio) == true {
            targets = audioTargets
        } else if type?.conforms(to: .pdf) == true {
            targets = pdfTargets
        } else if type?.conforms(to: .image) == true {
            targets = imageTargets
        } else {
            targets = []
        }
        var seen: Set<String> = [ext, ext == "jpeg" ? "jpg" : ext]
        return targets.filter { seen.insert($0).inserted }
    }

    /// Formats that can't hold transparency, so images are flattened onto white first.
    static let opaqueTypes: Set<String> = [UTType.jpeg.identifier, UTType.bmp.identifier]

    /// Lower-cases and trims an extension the user typed (".PNG " → "png").
    public static func normalizedExtension(_ raw: String) throws -> String {
        let ext = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". \n\t"))
        guard !ext.isEmpty, ext.count <= 12, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else {
            throw PocketError("Enter a file extension, such as mp4 or png.")
        }
        return ext
    }

    /// The image type ImageIO can write for this extension, if any.
    public static func writableImageType(_ ext: String) -> UTType? {
        guard let type = UTType(filenameExtension: ext) else { return nil }
        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return writable.contains(type.identifier) ? type : nil
    }

    /// Converts natively when possible. Returns nil when the job needs the web converter.
    /// Throws only when a native path applied and failed.
    public static func convert(_ source: URL, to rawExtension: String, in folder: URL, ffmpeg: URL?) throws -> URL? {
        let ext = try normalizedExtension(rawExtension)
        let destination = FileNaming.unique(
            folder.appendingPathComponent(source.deletingPathExtension().lastPathComponent + "." + ext)
        )

        if let type = writableImageType(ext),
           let input = CGImageSourceCreateWithURL(source as CFURL, nil),
           CGImageSourceGetType(input) != nil,
           convertImage(input, to: destination, type: type) {
            return destination
        }
        // A PDF's first page as a picture.
        if let type = writableImageType(ext), source.pathExtension.lowercased() == "pdf",
           let page = renderFirstPage(source), write(page, to: destination, type: type) {
            return destination
        }

        let isMedia = videoExtensions.contains(ext) || audioExtensions.contains(ext)
        guard isMedia, let ffmpeg else { return nil }
        let result = try Subprocess.run(ffmpeg, ffmpegArguments(source: source, destination: destination, ext: ext))
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: destination)
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PocketError(detail.isEmpty ? "FFmpeg couldn’t convert this file." : String(detail.suffix(1500)))
        }
        return destination
    }

    public static func ffmpegArguments(source: URL, destination: URL, ext: String) -> [String] {
        var arguments = ["-hide_banner", "-loglevel", "error", "-nostdin", "-n", "-i", source.path]
        if ext == "mp4" || ext == "mov" || ext == "m4v" {
            // Hardware H.264 encoding on Apple silicon.
            arguments += ["-c:v", "h264_videotoolbox", "-b:v", "8M", "-c:a", "aac", "-movflags", "+faststart"]
        }
        if audioExtensions.contains(ext) {
            arguments += ["-vn"]
        } else if videoExtensions.contains(ext), ext != "gif" {
            // The pixel format every player and encoder takes (a GIF's own can't go into WebM).
            arguments += ["-pix_fmt", "yuv420p"]
        }
        return arguments + [destination.path]
    }

    static func convertImage(_ input: CGImageSource, to destination: URL, type: UTType) -> Bool {
        guard let image = RedactionDocument.orientedImage(input) else { return false }
        return write(image, to: destination, type: type)
    }

    /// The first page of a PDF at twice its size, on white.
    static func renderFirstPage(_ url: URL) -> CGImage? {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let scale: CGFloat = 2
        let width = Int((box.width * scale).rounded()), height = Int((box.height * scale).rounded())
        guard width > 0, height > 0, let context = RedactionDocument.rgbContext(width: width, height: height) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    static func write(_ picture: CGImage, to destination: URL, type: UTType) -> Bool {
        var image = picture
        if opaqueTypes.contains(type.identifier), let flattened = flattenOntoWhite(image) {
            image = flattened
        }
        // An icon must be square and a standard size up to 256 pixels: fit the picture inside one, on clear.
        if type.identifier == UTType.ico.identifier, let icon = squareIcon(image) {
            image = icon
        }
        guard let output = CGImageDestinationCreateWithURL(destination as CFURL, type.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(output, image, nil)
        if CGImageDestinationFinalize(output) { return true }
        try? FileManager.default.removeItem(at: destination)
        return false
    }

    static func squareIcon(_ image: CGImage) -> CGImage? {
        // ImageIO writes only the standard icon sizes.
        let largest = max(image.width, image.height)
        let side = [16, 32, 48, 64, 128, 256].first { $0 >= largest } ?? 256
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = CGFloat(side) / CGFloat(max(image.width, image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                                       width: size.width, height: size.height))
        return context.makeImage()
    }

    static func flattenOntoWhite(_ image: CGImage) -> CGImage? {
        guard let context = RedactionDocument.rgbContext(width: image.width, height: image.height) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }
}
