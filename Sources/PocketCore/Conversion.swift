import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fast local conversions: ImageIO for images, FFmpeg for audio and video.
/// Anything these can't handle falls through to the bundled web converter.
public enum NativeConverter {
    public static let videoExtensions: Set<String> = ["mp4", "mov", "mkv", "webm", "avi", "gif"]
    public static let audioExtensions: Set<String> = ["mp3", "wav", "flac", "aac", "m4a", "ogg", "opus"]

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
        if ext == "mp4" || ext == "mov" {
            // Hardware H.264 encoding on Apple silicon.
            arguments += ["-c:v", "h264_videotoolbox", "-b:v", "8M", "-c:a", "aac", "-movflags", "+faststart"]
        }
        if audioExtensions.contains(ext) {
            arguments += ["-vn"]
        }
        return arguments + [destination.path]
    }

    static func convertImage(_ input: CGImageSource, to destination: URL, type: UTType) -> Bool {
        guard var image = RedactionDocument.orientedImage(input) else { return false }
        if opaqueTypes.contains(type.identifier), let flattened = flattenOntoWhite(image) {
            image = flattened
        }
        guard let output = CGImageDestinationCreateWithURL(destination as CFURL, type.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(output, image, nil)
        if CGImageDestinationFinalize(output) { return true }
        try? FileManager.default.removeItem(at: destination)
        return false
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
