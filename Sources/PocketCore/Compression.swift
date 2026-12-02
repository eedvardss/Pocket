import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// How hard to squeeze.
public enum CompressionLevel: String, CaseIterable, Sendable {
    case balanced, smallest, best

    public var title: String {
        switch self {
        case .balanced: "Balanced"
        case .smallest: "Smallest"
        case .best: "Best Quality"
        }
    }

    public var detail: String {
        switch self {
        case .balanced: "much smaller, looks the same"
        case .smallest: "smallest file, some quality lost"
        case .best: "smaller, barely touched"
        }
    }
}

/// What a file is, for compressing it.
public enum CompressionKind: Equatable, Sendable {
    case image, pdf, video, audio, other

    public static func of(_ url: URL) -> CompressionKind {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue { return .other }
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return .other }
        if type.conforms(to: .pdf) { return .pdf }
        // Animated GIFs would lose their animation.
        if type.conforms(to: .gif) { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .other
    }
}

/// One file's outcome.
public struct CompressionResult: Equatable, Sendable {
    public var source: URL
    /// The smaller copy; nil when nothing smaller could be made (the original is all you need).
    public var output: URL?
    public var before: Int64
    public var after: Int64
    /// Why there's no output, or anything worth knowing.
    public var note: String?

    public init(source: URL, output: URL?, before: Int64, after: Int64, note: String?) {
        self.source = source
        self.output = output
        self.before = before
        self.after = after
        self.note = note
    }

    public var saved: Int64 { output == nil ? 0 : max(0, before - after) }
    public var percentSmaller: Int { before > 0 && output != nil ? Int((Double(before - after) / Double(before) * 100).rounded()) : 0 }
}

/// Makes smaller copies of photos, PDFs, videos and sound, next to the originals, and zips anything.
/// Originals are never changed, nothing is ever overwritten, and a copy that isn't smaller isn't kept.
public enum Compressor {
    // MARK: Sizes and names

    public static func size(of url: URL) -> Int64 {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return 0 }
        guard isFolder.boolValue else {
            return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        for case let file as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) ?? .init() {
            if let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    /// "photo.jpg" → "photo-compressed.jpg" beside it, never over an existing file.
    static func destination(for source: URL, extension ext: String) -> URL {
        let name = source.deletingPathExtension().lastPathComponent + "-compressed." + ext
        return FileNaming.unique(source.deletingLastPathComponent().appendingPathComponent(name))
    }

    /// Keeps `output` only if it's smaller than the original.
    static func finish(_ source: URL, output: URL, note: String? = nil) -> CompressionResult {
        let before = size(of: source), after = size(of: output)
        guard after > 0, after < before else {
            try? FileManager.default.removeItem(at: output)
            return CompressionResult(source: source, output: nil, before: before, after: before,
                                     note: "Already as small as it gets")
        }
        return CompressionResult(source: source, output: output, before: before, after: after, note: note)
    }

    /// Compresses one file at `level`. `progress` (0…1) is reported for long jobs (video, sound).
    /// Videos use FFmpeg when it's installed (it reads more kinds of video and takes an exact bitrate),
    /// else macOS's own export.
    public static func compress(_ url: URL, level: CompressionLevel, ffmpeg: URL? = Tools.ffmpeg,
                                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CompressionResult {
        switch CompressionKind.of(url) {
        case .image: return try compressImage(url, level: level)
        case .pdf: return try compressPDF(url, level: level)
        case .video: return try await compressVideo(url, level: level, ffmpeg: ffmpeg, progress: progress)
        case .audio: return try await compressMedia(url, level: level, audioOnly: true, progress: progress)
        case .other:
            let before = size(of: url)
            return CompressionResult(source: url, output: nil, before: before, after: before,
                                     note: "Not a photo, PDF, video or sound file: zip it instead")
        }
    }

    // MARK: Images

    struct ImagePlan {
        var type: UTType
        var ext: String
        var quality: Double
        var maxSide: Int?
    }

    /// The format and quality to write: the same kind of file where possible.
    static func plan(for type: UTType, level: CompressionLevel, opaque: Bool) -> ImagePlan {
        let maxSide = level == .smallest ? 2560 : nil
        if type.conforms(to: .heic) || type.identifier == "public.heif" {
            return ImagePlan(type: .heic, ext: "heic", quality: [.best: 0.8, .balanced: 0.6, .smallest: 0.45][level]!, maxSide: maxSide)
        }
        if type.conforms(to: .png) || !opaque {
            return ImagePlan(type: .png, ext: "png", quality: 1, maxSide: maxSide)
        }
        return ImagePlan(type: .jpeg, ext: "jpg", quality: [.best: 0.88, .balanced: 0.74, .smallest: 0.58][level]!, maxSide: maxSide)
    }

    static func compressImage(_ url: URL, level: CompressionLevel) throws -> CompressionResult {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let typeID = CGImageSourceGetType(source) as String?, let type = UTType(typeID),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw PocketError("“\(url.lastPathComponent)” couldn’t be read as a picture.")
        }
        let hasAlpha = properties[kCGImagePropertyHasAlpha] as? Bool ?? false
        var plan = plan(for: type, level: level, opaque: !hasAlpha)
        let longest = max(width, height)
        let target = min(longest, plan.maxSide ?? longest)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PocketError("“\(url.lastPathComponent)” couldn’t be read as a picture.")
        }
        // Dates and camera details stay; the location and the (now applied) orientation go.
        var metadata: [CFString: Any] = [:]
        if let exif = properties[kCGImagePropertyExifDictionary] { metadata[kCGImagePropertyExifDictionary] = exif }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        metadata[kCGImagePropertyOrientation] = 1

        var data: Data
        if plan.type == .png {
            let opaque = !hasAlpha || PaletteQuantizer.isOpaque(image)
            if level != .best, opaque, let indexed = PaletteQuantizer.quantize(image, colors: 256) {
                image = indexed
            }
            data = try encode(image, type: .png, properties: metadata)
            // Some pictures (a photo saved as PNG) shrink far more as JPEG; only offered beyond Best.
            if level == .smallest, opaque, !type.conforms(to: .png) {
                plan = ImagePlan(type: .jpeg, ext: "jpg", quality: 0.6, maxSide: nil)
                data = try encode(image, type: .jpeg, properties: metadata.merging([kCGImageDestinationLossyCompressionQuality: plan.quality]) { $1 })
            }
        } else {
            data = try encode(image, type: plan.type,
                              properties: metadata.merging([kCGImageDestinationLossyCompressionQuality: plan.quality]) { $1 })
        }
        let output = destination(for: url, extension: plan.ext)
        try data.write(to: output, options: .withoutOverwriting)
        var notes: [String] = []
        if target < longest { notes.append("Resized to \(target) px on the long side") }
        let sourceExt = url.pathExtension.lowercased() == "jpeg" ? "jpg" : url.pathExtension.lowercased()
        if sourceExt != plan.ext { notes.append("Saved as \(plan.ext.uppercased())") }
        return finish(url, output: output, note: notes.isEmpty ? nil : notes.joined(separator: " · "))
    }

    static func encode(_ image: CGImage, type: UTType, properties: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw PocketError("This Mac can’t write \(type.preferredFilenameExtension?.uppercased() ?? "that") files.")
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PocketError("The picture couldn’t be written.") }
        return data as Data
    }

    // MARK: PDFs

    /// The settings of macOS's own "Reduce File Size" filter (Preview's), gentler or harder per level:
    /// pictures inside are scaled to at most this many dots per inch and saved as JPEG; text and drawings
    /// stay sharp.
    static func pdfFilter(_ level: CompressionLevel) -> QuartzFilter? {
        let (quality, resolution, maxSide): (Double, Int, Int) = switch level {
        case .best: (0.85, 300, 4000)
        case .balanced: (0.72, 200, 3000)
        case .smallest: (0.55, 120, 1800)
        }
        let properties: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1,
            "Name": "Pocket Compress",
            "FilterData": ["ColorSettings": ["ImageSettings": [
                "Compression Quality": quality,
                "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": ["ImageResolution": resolution, "ImageScaleInterpolate": true,
                                       "ImageSizeMax": maxSide, "ImageSizeMin": 0],
            ]]],
        ]
        return QuartzFilter(properties: properties)
    }

    static func compressPDF(_ url: URL, level: CompressionLevel) throws -> CompressionResult {
        guard let document = PDFDocument(url: url) else { throw PocketError("“\(url.lastPathComponent)” couldn’t be opened as a PDF.") }
        guard !document.isLocked else { throw PocketError("“\(url.lastPathComponent)” is protected by a password.") }
        let output = destination(for: url, extension: "pdf")
        var options: [PDFDocumentWriteOption: Any] = [:]
        if let filter = pdfFilter(level) { options[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter }
        guard document.write(to: output, withOptions: options) else {
            throw PocketError("The smaller PDF couldn’t be written.")
        }
        return finish(url, output: output)
    }

    // MARK: Video

    /// What a video is, from ffprobe when it's there (it reads everything), else AVFoundation.
    struct VideoInfo {
        var duration: Double
        var width: Int
        var height: Int
        var codec: String
        var audioCodec: String?
    }

    static func videoInfo(_ url: URL, ffmpeg: URL?) async -> VideoInfo? {
        if let probe = ffmpeg?.deletingLastPathComponent().appendingPathComponent("ffprobe"),
           FileManager.default.isExecutableFile(atPath: probe.path),
           let output = try? await run(probe, ["-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height:format=duration",
                                               "-of", "json", url.path]),
           let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any] {
            let streams = json["streams"] as? [[String: Any]] ?? []
            let video = streams.first { $0["codec_type"] as? String == "video" }
            let audio = streams.first { $0["codec_type"] as? String == "audio" }
            let duration = Double((json["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
            if let video, let width = video["width"] as? Int, let height = video["height"] as? Int, duration > 0 {
                return VideoInfo(duration: duration, width: width, height: height, codec: video["codec_name"] as? String ?? "video",
                                 audioCodec: audio?["codec_name"] as? String)
            }
        }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize) else { return nil }
        let format = try? await track.load(.formatDescriptions).first
        let fourCC = format.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
        let codec = [kCMVideoCodecType_HEVC: "hevc", kCMVideoCodecType_H264: "h264"][fourCC] ?? "video"
        return VideoInfo(duration: duration, width: Int(abs(size.width)), height: Int(abs(size.height)), codec: codec, audioCodec: nil)
    }

    /// The size and video bitrate a level aims for: Best keeps the size, Balanced fits 1080p, Smallest 720p
    /// (measured on the shorter side, so portrait videos are treated the same).
    static func videoTarget(_ level: CompressionLevel, width: Int, height: Int) -> (width: Int, height: Int, bitrate: Int) {
        let limit: Int? = switch level {
        case .best: nil
        case .balanced: 1080
        case .smallest: 720
        }
        let short = min(width, height)
        let scale = limit.map { min(1, Double($0) / Double(max(1, short))) } ?? 1
        let even = { (value: Double) in max(2, Int((value / 2).rounded()) * 2) }
        let w = even(Double(width) * scale), h = even(Double(height) * scale)
        let factor = Double(w * h) / Double(1920 * 1080)
        let base: Double = switch level {
        case .best: 8_000_000
        case .balanced: 4_500_000
        case .smallest: 3_600_000
        }
        return (w, h, max(400_000, Int(base * factor)))
    }

    static func megabits(_ bitsPerSecond: Double) -> String {
        String(format: bitsPerSecond >= 10_000_000 ? "%.0f Mbps" : "%.1f Mbps", bitsPerSecond / 1_000_000)
    }

    static func compressVideo(_ url: URL, level: CompressionLevel, ffmpeg: URL?,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> CompressionResult {
        let before = size(of: url)
        let info = await videoInfo(url, ffmpeg: ffmpeg)
        if let info {
            // Already as lean as the level would make it: say so, rather than re-encoding for hours.
            let bitrate = Double(before) * 8 / info.duration
            let target = videoTarget(level, width: info.width, height: info.height)
            if bitrate <= Double(target.bitrate) * 1.15 + 250_000 {
                let codec = info.codec == "hevc" ? "HEVC" : info.codec == "h264" ? "H.264" : info.codec.uppercased()
                return CompressionResult(source: url, output: nil, before: before, after: before,
                                         note: "Already well compressed (\(codec), \(megabits(bitrate)))")
            }
        }
        if let ffmpeg, let info {
            return try await compressVideoWithFFmpeg(url, level: level, info: info, ffmpeg: ffmpeg, progress: progress)
        }
        do {
            return try await compressMedia(url, level: level, audioOnly: false, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PocketError(ffmpeg == nil
                ? "macOS can’t re-encode this video. Install FFmpeg (brew install ffmpeg) and try again."
                : "This video couldn’t be re-encoded.")
        }
    }

    static func compressVideoWithFFmpeg(_ url: URL, level: CompressionLevel, info: VideoInfo, ffmpeg: URL,
                                        progress: @escaping @Sendable (Double) -> Void) async throws -> CompressionResult {
        let target = videoTarget(level, width: info.width, height: info.height)
        // MP4 unless it was a MOV; MKV, WebM and AVI become MP4.
        let ext = url.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
        let output = destination(for: url, extension: ext)
        var arguments = ["-hide_banner", "-nostdin", "-n", "-i", url.path, "-map", "0:v:0", "-map", "0:a?",
                         // The Mac's hardware HEVC encoder, tagged so QuickTime and iPhones play it.
                         "-c:v", "hevc_videotoolbox", "-b:v", "\(target.bitrate)", "-maxrate", "\(target.bitrate * 3 / 2)",
                         "-bufsize", "\(target.bitrate * 2)", "-tag:v", "hvc1"]
        if target.width != info.width || target.height != info.height {
            // By a factor of the picture as FFmpeg sees it (already turned upright), so portrait phone
            // videos, stored on their side with a rotation tag, keep their shape.
            let factor = String(format: "%.6f", Double(target.width) / Double(max(1, info.width)))
            arguments += ["-vf", "scale=trunc(iw*\(factor)/2)*2:trunc(ih*\(factor)/2)*2"]
        }
        // AAC sound is kept as it is; anything else becomes AAC.
        arguments += info.audioCodec == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
        arguments += ["-movflags", "+faststart", "-progress", "pipe:1", "-nostats", output.path]
        do {
            try await runFFmpeg(ffmpeg, arguments, duration: info.duration, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        progress(1)
        var notes: [String] = []
        if target.width != info.width { notes.append("\(target.height)p") }
        notes.append("HEVC")
        return finish(url, output: output, note: notes.joined(separator: " · "))
    }

    /// Runs FFmpeg, reporting progress from its `-progress` output, and stops it if the task is cancelled.
    static func runFFmpeg(_ ffmpeg: URL, _ arguments: [String], duration: Double,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = arguments
        let out = Pipe(), errors = Pipe()
        process.standardOutput = out
        process.standardError = errors
        let buffer = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { handle in
            for line in buffer.append(handle.availableData) where line.hasPrefix("out_time_us=") {
                if let micros = Double(line.dropFirst("out_time_us=".count)), duration > 0 {
                    progress(min(0.99, max(0, micros / 1_000_000 / duration)))
                }
            }
        }
        // FFmpeg talks a lot on stderr; only the end matters for an error message.
        let tail = LineBuffer(keep: 6)
        errors.fileHandleForReading.readabilityHandler = { handle in _ = tail.append(handle.availableData) }
        // FFmpeg catches the stop signal and exits "normally", so remember that it was asked to stop.
        let stopped = LineBuffer()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { process in
                    out.fileHandleForReading.readabilityHandler = nil
                    errors.fileHandleForReading.readabilityHandler = nil
                    if process.terminationReason == .uncaughtSignal || stopped.flagged {
                        continuation.resume(throwing: CancellationError())
                    } else if process.terminationStatus != 0 {
                        let detail = tail.lines.last { !$0.isEmpty } ?? "FFmpeg stopped (\(process.terminationStatus))"
                        continuation.resume(throwing: PocketError("The video couldn’t be re-encoded: \(detail)"))
                    } else {
                        continuation.resume()
                    }
                }
                if stopped.flagged {
                    process.terminationHandler = nil
                    continuation.resume(throwing: CancellationError())
                    return
                }
                do {
                    try process.run()
                    // Cancelled between the check and the start: stop it now.
                    if stopped.flagged { process.terminate() }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            stopped.flag()
            // Terminating a process that hasn't started raises an exception that ends the app.
            if process.isRunning { process.terminate() }
        }
    }

    /// Runs a tool and returns what it printed.
    static func run(_ tool: URL, _ arguments: [String]) async throws -> Data {
        try await Task.detached {
            let process = Process()
            process.executableURL = tool
            process.arguments = arguments
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data
        }.value
    }

    // MARK: Video and sound

    static func compressMedia(_ url: URL, level: CompressionLevel, audioOnly: Bool,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> CompressionResult {
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isReadable)) == true else {
            throw PocketError("macOS can’t read “\(url.lastPathComponent)”. Convert it to MP4 or MOV first.")
        }
        let preset: String
        let type: AVFileType
        let ext: String
        if audioOnly {
            preset = AVAssetExportPresetAppleM4A
            type = .m4a
            ext = "m4a"
        } else {
            preset = switch level {
            case .best: AVAssetExportPresetHEVCHighestQuality
            case .balanced: AVAssetExportPresetHEVC1920x1080
            case .smallest: AVAssetExportPreset1280x720
            }
            let mp4 = ["mp4", "m4v"].contains(url.pathExtension.lowercased())
            type = mp4 ? .mp4 : .mov
            ext = mp4 ? "mp4" : "mov"
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw PocketError("“\(url.lastPathComponent)” can’t be re-encoded on this Mac.")
        }
        session.shouldOptimizeForNetworkUse = true
        let output = destination(for: url, extension: ext)
        let watcher = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let exportProgress) = state { progress(exportProgress.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        do {
            try await session.export(to: output, as: type)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        progress(1)
        return finish(url, output: output, note: audioOnly ? "Saved as AAC (M4A)" : nil)
    }

    // MARK: Zip

    /// One .zip of everything: beside the first item, named after it (or "Archive" for several).
    /// `started` gets the running tool, so the caller can stop it.
    public static func zip(_ urls: [URL], started: (Process) -> Void = { _ in }) throws -> CompressionResult {
        guard let first = urls.first else { throw PocketError("Choose something to zip.") }
        let folder = first.deletingLastPathComponent()
        let name = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let output = FileNaming.unique(folder.appendingPathComponent(name + ".zip"))
        let before = urls.reduce(0) { $0 + size(of: $1) }
        let process = Process()
        var staging: URL?
        defer { if let staging { try? FileManager.default.removeItem(at: staging) } }
        if urls.count == 1 {
            // Finder's own way: keeps the folder name and Mac metadata in __MACOSX-free form.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, output.path]
        } else {
            // Several items, maybe from different folders: zip them from a staging folder of copies (clones
            // on APFS, so no extra space), storing links inside them as links, never following them out.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-zip-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            staging = folder
            var names: [String] = []
            for url in urls {
                var name = url.lastPathComponent
                var index = 2
                while names.contains(name) {
                    name = url.deletingPathExtension().lastPathComponent + " \(index)" + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
                    index += 1
                }
                names.append(name)
                try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(name))
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = folder
            process.arguments = ["-r", "-y", "-q", "-X", output.path] + names
        }
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        started(process)
        // Read while it runs: a full pipe would stop the tool and hang here.
        let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: output)
            if process.terminationReason == .uncaughtSignal { throw CancellationError() }
            throw PocketError("The archive couldn’t be made. \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let after = size(of: output)
        return CompressionResult(source: first, output: output, before: before, after: after,
                                 note: after >= before ? "Already compressed inside, so the zip isn’t smaller" : nil)
    }
}

/// Reduces a picture to at most 256 colours for a palette PNG: exact when it has that few already, else
/// median cut with error diffusion. Opaque pictures only (palette PNGs here have no transparency). The
/// picture's own colour space is kept, so colours come back exactly as they were.
public enum PaletteQuantizer {
    static func space(of image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// RGBA bytes of the picture, 8 bits a channel, in its own colour space.
    static func pixels(_ image: CGImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space(of: image),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (bytes, width, height) : nil
    }

    public static func isOpaque(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        default: break
        }
        guard let (bytes, _, _) = pixels(image) else { return false }
        var index = 3
        while index < bytes.count {
            if bytes[index] != 255 { return false }
            index += 4
        }
        return true
    }

    @inline(__always) static func packed(_ bytes: [UInt8], _ pixel: Int) -> UInt32 {
        UInt32(bytes[pixel * 4]) << 16 | UInt32(bytes[pixel * 4 + 1]) << 8 | UInt32(bytes[pixel * 4 + 2])
    }

    public static func quantize(_ image: CGImage, colors: Int) -> CGImage? {
        guard let (bytes, width, height) = pixels(image), width * height > 0 else { return nil }
        let count = width * height
        // Few colours already: an exact palette, nothing lost.
        var exact: [UInt32: UInt8] = [:]
        var palette: [UInt32] = []
        for pixel in 0..<count {
            let key = packed(bytes, pixel)
            if exact[key] == nil {
                guard palette.count < colors else { palette = []; break }
                exact[key] = UInt8(palette.count)
                palette.append(key)
            }
        }
        var indices = [UInt8](repeating: 0, count: count)
        if !palette.isEmpty {
            for pixel in 0..<count { indices[pixel] = exact[packed(bytes, pixel)]! }
        } else {
            palette = medianCut(bytes, count: count, colors: colors)
            dither(bytes, width: width, height: height, palette: palette, into: &indices)
        }
        return indexedImage(indices, width: width, height: height, palette: palette, base: space(of: image))
    }

    @inline(__always) static func channel(_ color: UInt32, _ index: Int) -> Int { Int((color >> UInt32(16 - index * 8)) & 0xFF) }

    /// Splits the colour space where it's widest until there are `colors` boxes; each box's average is a
    /// palette colour. Works on a sample of at most ~250 000 pixels.
    static func medianCut(_ bytes: [UInt8], count: Int, colors: Int) -> [UInt32] {
        let step = max(1, count / 250_000)
        var samples: [UInt32] = []
        samples.reserveCapacity(count / step + 1)
        var pixel = 0
        while pixel < count {
            samples.append(packed(bytes, pixel))
            pixel += step
        }
        struct Box { var start: Int; var end: Int; var channel: Int; var score: Int }
        func measure(_ start: Int, _ end: Int) -> Box {
            var low = (255, 255, 255), high = (0, 0, 0)
            for index in start..<end {
                let color = samples[index]
                let r = channel(color, 0), g = channel(color, 1), b = channel(color, 2)
                low = (min(low.0, r), min(low.1, g), min(low.2, b))
                high = (max(high.0, r), max(high.1, g), max(high.2, b))
            }
            let ranges = (high.0 - low.0, high.1 - low.1, high.2 - low.2)
            let channel = ranges.0 >= ranges.1 && ranges.0 >= ranges.2 ? 0 : ranges.1 >= ranges.2 ? 1 : 2
            let range = [ranges.0, ranges.1, ranges.2][channel]
            // Wide boxes holding many pixels are split first.
            return Box(start: start, end: end, channel: channel, score: end - start > 1 ? range * Int(Double(end - start).squareRoot()) : 0)
        }
        var boxes = [measure(0, samples.count)]
        while boxes.count < colors {
            guard let best = boxes.indices.max(by: { boxes[$0].score < boxes[$1].score }), boxes[best].score > 0 else { break }
            let box = boxes[best]
            let shift = UInt32(16 - box.channel * 8)
            samples[box.start..<box.end].sort { ($0 >> shift) & 0xFF < ($1 >> shift) & 0xFF }
            let middle = (box.start + box.end) / 2
            boxes[best] = measure(box.start, middle)
            boxes.append(measure(middle, box.end))
        }
        return boxes.map { box in
            var r = 0, g = 0, b = 0
            for index in box.start..<box.end {
                let color = samples[index]
                r += channel(color, 0); g += channel(color, 1); b += channel(color, 2)
            }
            let n = max(1, box.end - box.start)
            return UInt32(r / n) << 16 | UInt32(g / n) << 8 | UInt32(b / n)
        }
    }

    /// Maps every pixel to the nearest palette colour, spreading the difference to its neighbours
    /// (Floyd–Steinberg, a little softened so flat areas stay clean). A 5-bit lookup table keeps it fast.
    static func dither(_ bytes: [UInt8], width: Int, height: Int, palette: [UInt32], into indices: inout [UInt8]) {
        var table = [Int16](repeating: -1, count: 32 * 32 * 32)
        let colors = palette.map { (channel($0, 0), channel($0, 1), channel($0, 2)) }
        func nearest(_ r: Int, _ g: Int, _ b: Int) -> Int {
            let key = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
            if table[key] >= 0 { return Int(table[key]) }
            var best = 0, bestDistance = Int.max
            for (index, color) in colors.enumerated() {
                let dr = r - color.0, dg = g - color.1, db = b - color.2
                let distance = 2 * dr * dr + 4 * dg * dg + 3 * db * db
                if distance < bestDistance { bestDistance = distance; best = index }
            }
            table[key] = Int16(best)
            return best
        }
        // Errors, sixteenths, for this row and the next; one pixel of padding on each side.
        let stride = (width + 2) * 3
        var current = [Int](repeating: 0, count: stride), next = current
        for y in 0..<height {
            for x in 0..<width {
                let pixel = y * width + x, at = (x + 1) * 3
                let r = min(255, max(0, Int(bytes[pixel * 4]) + current[at] / 16))
                let g = min(255, max(0, Int(bytes[pixel * 4 + 1]) + current[at + 1] / 16))
                let b = min(255, max(0, Int(bytes[pixel * 4 + 2]) + current[at + 2] / 16))
                let index = nearest(r, g, b)
                indices[pixel] = UInt8(index)
                let chosen = colors[index]
                let errors = ((r - chosen.0) * 13 / 16, (g - chosen.1) * 13 / 16, (b - chosen.2) * 13 / 16)
                current[at + 3] += errors.0 * 7; current[at + 4] += errors.1 * 7; current[at + 5] += errors.2 * 7
                next[at - 3] += errors.0 * 3; next[at - 2] += errors.1 * 3; next[at - 1] += errors.2 * 3
                next[at] += errors.0 * 5; next[at + 1] += errors.1 * 5; next[at + 2] += errors.2 * 5
                next[at + 3] += errors.0; next[at + 4] += errors.1; next[at + 5] += errors.2
            }
            swap(&current, &next)
            for index in next.indices { next[index] = 0 }
        }
    }

    static func indexedImage(_ indices: [UInt8], width: Int, height: Int, palette: [UInt32], base: CGColorSpace) -> CGImage? {
        var table = palette.flatMap { [UInt8(channel($0, 0)), UInt8(channel($0, 1)), UInt8(channel($0, 2))] }
        guard let space = table.withUnsafeMutableBufferPointer({ buffer in
            CGColorSpace(indexedBaseSpace: base, last: palette.count - 1, colorTable: buffer.baseAddress!)
        }), let provider = CGDataProvider(data: Data(indices) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Collects text arriving in pieces into whole lines (FFmpeg's progress and errors).
final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = ""
    private(set) var lines: [String] = []
    private let keep: Int?

    private var isFlagged = false

    init(keep: Int? = nil) { self.keep = keep }

    func flag() { lock.lock(); isFlagged = true; lock.unlock() }
    var flagged: Bool { lock.lock(); defer { lock.unlock() }; return isFlagged }

    /// Adds `data` and returns the lines it completed.
    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        partial += String(decoding: data, as: UTF8.self)
        var parts = partial.components(separatedBy: .newlines)
        partial = parts.removeLast()
        let complete = parts.map { $0.trimmingCharacters(in: .whitespaces) }
        if let keep {
            lines = Array((lines + complete).suffix(keep))
        }
        return complete
    }
}
