import AVFoundation
import AppKit
import PDFKit
import XCTest
@testable import PocketCore

final class CompressionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-compress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A photo-like picture: smooth gradients with fine noise, which compresses like a real photo.
    private func photo(width: Int = 1200, height: Int = 800) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 7
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_103_515_245 &+ 12345
                let noise = Int(seed >> 27) - 16
                let offset = y * context.bytesPerRow + x * 4
                data[offset] = UInt8(clamping: x * 255 / width + noise)
                data[offset + 1] = UInt8(clamping: y * 255 / height + noise)
                data[offset + 2] = UInt8(clamping: 128 + noise)
            }
        }
        return context.makeImage()!
    }

    /// A screenshot-like picture: a few flat colours.
    private func screenshot() -> CGImage {
        let context = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        for index in 0..<40 {
            context.setFillColor(CGColor(srgbRed: Double(index % 5) / 5, green: 0.3, blue: Double(index % 7) / 7, alpha: 1))
            context.fill(CGRect(x: 20 + index * 21, y: 30 + (index % 9) * 50, width: 18, height: 40))
        }
        return context.makeImage()!
    }

    private func write(_ image: CGImage, _ name: String, type: UTType, quality: Double = 1) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testKinds() throws {
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.JPG")), .image)
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.heic")), .image)
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.pdf")), .pdf)
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.mov")), .video)
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.wav")), .audio)
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.gif")), .other, "animations would be lost")
        XCTAssertEqual(CompressionKind.of(URL(fileURLWithPath: "/a/b.docx")), .other)
        XCTAssertEqual(CompressionKind.of(folder), .other)
    }

    func testJPEGGetsSmallerAtEveryLevelAndKeepsTheOriginal() async throws {
        let source = try write(photo(), "beach.jpg", type: .jpeg, quality: 1)
        let original = try Data(contentsOf: source)
        var sizes: [CompressionLevel: Int64] = [:]
        for level in CompressionLevel.allCases {
            let result = try await Compressor.compress(source, level: level)
            let output = try XCTUnwrap(result.output, level.rawValue)
            XCTAssertEqual(output.pathExtension, "jpg")
            XCTAssertTrue(output.lastPathComponent.hasPrefix("beach-compressed"))
            XCTAssertLessThan(result.after, result.before)
            XCTAssertNotNil(NSImage(contentsOf: output))
            sizes[level] = result.after
        }
        XCTAssertLessThan(sizes[.smallest]!, sizes[.balanced]!)
        XCTAssertLessThan(sizes[.balanced]!, sizes[.best]!)
        XCTAssertEqual(try Data(contentsOf: source), original, "the original is untouched")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, ["beach-compressed 2.jpg", "beach-compressed 3.jpg", "beach-compressed.jpg", "beach.jpg"], "nothing overwritten")
    }

    func testSmallestCapsTheSize() async throws {
        let source = try write(photo(width: 4000, height: 1000), "wide.heic", type: .heic, quality: 1)
        let result = try await Compressor.compress(source, level: .smallest)
        let output = try XCTUnwrap(result.output)
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: output)))
        XCTAssertEqual(image.pixelsWide, 2560)
        XCTAssertEqual(output.pathExtension, "heic")
        XCTAssertNotNil(result.note)
    }

    /// Every pixel as sRGB bytes, decoded by Core Graphics (AppKit's colour readers adjust some PNGs).
    private func rgba(_ url: URL) throws -> (bytes: [UInt8], width: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (bytes, image.width)
    }

    func testScreenshotPNGWithFewColoursIsExactAndSmaller() async throws {
        let image = screenshot()
        let source = try write(image, "screen.png", type: .png)
        let result = try await Compressor.compress(source, level: .balanced)
        let output = try XCTUnwrap(result.output)
        XCTAssertEqual(output.pathExtension, "png")
        XCTAssertLessThan(result.after, result.before)
        // Every pixel is exactly as it was.
        XCTAssertEqual(try rgba(source).bytes, try rgba(output).bytes)
    }

    func testPhotoSavedAsPNGIsQuantizedCloseToTheOriginal() async throws {
        let source = try write(photo(width: 600, height: 400), "gradient.png", type: .png)
        let result = try await Compressor.compress(source, level: .balanced)
        let output = try XCTUnwrap(result.output)
        XCTAssertLessThan(Double(result.after), Double(result.before) * 0.7, "a palette PNG is much smaller")
        let before = try rgba(source), after = try rgba(output)
        // Averaged over a patch, colours stay close (the dithering trades exact pixels for smooth areas).
        func average(_ image: (bytes: [UInt8], width: Int), _ x0: Int, _ y0: Int) -> [Double] {
            var sums = [0.0, 0.0, 0.0]
            for y in y0..<(y0 + 8) { for x in x0..<(x0 + 8) { for c in 0..<3 {
                sums[c] += Double(image.bytes[(y * image.width + x) * 4 + c]) / 255
            } } }
            return sums.map { $0 / 64 }
        }
        for (x, y) in [(10, 10), (300, 200), (580, 380)] {
            let a = average(before, x, y), c = average(after, x, y)
            for channel in 0..<3 { XCTAssertEqual(a[channel], c[channel], accuracy: 0.03, "\(x),\(y)") }
        }
        // Best Quality never changes a pixel.
        let best = try await Compressor.compress(source, level: .best)
        if let output = best.output {
            XCTAssertEqual(try rgba(output).bytes, before.bytes)
        }
    }

    func testAlreadySmallFilesAreLeftAlone() async throws {
        let source = try write(photo(width: 200, height: 100), "tiny.jpg", type: .jpeg, quality: 0.2)
        let result = try await Compressor.compress(source, level: .best)
        XCTAssertNil(result.output)
        XCTAssertEqual(result.note, "Already as small as it gets")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["tiny.jpg"], "no larger copy left behind")
    }

    func testPDFPicturesAreScaledDownAndTextStays() async throws {
        // A scan: a large photo on a letter-size page, with real text under it.
        let pdf = folder.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.draw(photo(width: 2400, height: 1600), in: CGRect(x: 0, y: 300, width: 612, height: 408))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Invoice 2026" as NSString).draw(at: NSPoint(x: 50, y: 100), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        NSGraphicsContext.current = nil
        context.endPDFPage()
        context.closePDF()
        var sizes: [CompressionLevel: Int64] = [:]
        for level in CompressionLevel.allCases {
            let result = try await Compressor.compress(pdf, level: level)
            let output = try XCTUnwrap(result.output, level.rawValue)
            XCTAssertLessThan(result.after, result.before / 2, level.rawValue)
            XCTAssertEqual(PDFDocument(url: output)?.string?.contains("Invoice 2026"), true, "text stays text")
            sizes[level] = result.after
        }
        XCTAssertLessThan(sizes[.smallest]!, sizes[.balanced]!)
        XCTAssertLessThan(sizes[.balanced]!, sizes[.best]!)
    }

    func testSoundBecomesAAC() async throws {
        let wav = folder.appendingPathComponent("tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            // Closed (and its header finished) at the end of this block.
            let file = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                                                  AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 3)!
            buffer.frameLength = buffer.frameCapacity
            for frame in 0..<Int(buffer.frameLength) {
                let value = Float(sin(Double(frame) * 2 * .pi * 440 / 44_100)) * 0.3
                buffer.floatChannelData![0][frame] = value
                buffer.floatChannelData![1][frame] = value
            }
            try file.write(from: buffer)
        }
        let result = try await Compressor.compress(wav, level: .balanced)
        let output = try XCTUnwrap(result.output)
        XCTAssertEqual(output.pathExtension, "m4a")
        XCTAssertLessThan(Double(result.after), Double(result.before) / 3)
    }

    /// Moving noise at a very high bitrate, as a phone might record.
    private func makeVideo(_ name: String = "clip.mov", frames: Int = 60) async throws -> URL {
        let movie = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1280,
            kCVPixelBufferHeightKey as String: 720,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var seed: UInt32 = 3
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer!)
            for y in 0..<720 {
                for x in 0..<1280 {
                    seed = seed &* 1_103_515_245 &+ 12345
                    let offset = y * row + x * 4
                    base[offset] = UInt8((x + frame * 8) & 255)
                    base[offset + 1] = UInt8(truncatingIfNeeded: y + Int(seed >> 28))
                    base[offset + 2] = UInt8(truncatingIfNeeded: (x ^ y) + frame)
                    base[offset + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return movie
    }

    func testVideoIsReencodedSmallerByMacOS() async throws {
        let movie = try await makeVideo()
        let progress = LockedValues()
        let result = try await Compressor.compress(movie, level: .balanced, ffmpeg: nil) { progress.add($0) }
        let output = try XCTUnwrap(result.output)
        XCTAssertEqual(output.pathExtension, "mov")
        XCTAssertLessThan(result.after, result.before)
        let duration = try await AVURLAsset(url: output).load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.1)
        XCTAssertEqual(progress.values.last, 1)
    }

    /// The case macOS can't read on its own: HEVC tagged "hev1" in an MP4 (common in downloaded films).
    func testFFmpegHandlesVideoMacOSCannotRead() async throws {
        guard let ffmpeg = Tools.ffmpeg else { throw XCTSkip("FFmpeg isn't installed") }
        let movie = try await makeVideo()
        let hev1 = folder.appendingPathComponent("film.mp4")
        let make = Process()
        make.executableURL = ffmpeg
        make.arguments = ["-v", "error", "-i", movie.path, "-c:v", "libx265", "-x265-params", "log-level=none", "-b:v", "20M",
                          "-tag:v", "hev1", hev1.path]
        try make.run()
        make.waitUntilExit()
        try XCTSkipIf(make.terminationStatus != 0, "this FFmpeg can't write HEVC")
        let progress = LockedValues()
        let result = try await Compressor.compress(hev1, level: .smallest, ffmpeg: ffmpeg) { progress.add($0) }
        let output = try XCTUnwrap(result.output, result.note ?? "")
        XCTAssertEqual(output.pathExtension, "mp4")
        XCTAssertLessThan(result.after, result.before)
        let tracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .video)
        let size = try await XCTUnwrap(tracks.first).load(.naturalSize)
        XCTAssertEqual(size.height, 720, "already 720p, so kept")
        let playable = try await AVURLAsset(url: output).load(.isPlayable)
        XCTAssertTrue(playable, "tagged so QuickTime plays it")
        XCTAssertEqual(progress.values.last, 1)
    }

    func testCancellingStopsAndKeepsNothing() async throws {
        guard let ffmpeg = Tools.ffmpeg else { throw XCTSkip("FFmpeg isn't installed") }
        let movie = try await makeVideo(frames: 240)
        let job = Task { try await Compressor.compress(movie, level: .best, ffmpeg: ffmpeg) }
        try await Task.sleep(for: .milliseconds(300))
        job.cancel()
        do {
            _ = try await job.value
            XCTFail("should have been cancelled")
        } catch is CancellationError {
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["clip.mov"], "the half-made file is gone")
    }

    func testVideoTargets() {
        XCTAssertEqual(Compressor.videoTarget(.balanced, width: 3840, height: 2160).height, 1080)
        XCTAssertEqual(Compressor.videoTarget(.smallest, width: 1080, height: 1920).width, 720, "portrait: the short side")
        XCTAssertEqual(Compressor.videoTarget(.best, width: 3840, height: 2160).width, 3840)
        let film = Compressor.videoTarget(.balanced, width: 1920, height: 1036)
        XCTAssertEqual(film.width, 1920)
        XCTAssertLessThan(film.bitrate, 4_500_000)
    }

    func testZipOneFolderOrSeveralFiles() throws {
        let inner = folder.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let text = String(repeating: "Pocket compresses text well. ", count: 2000)
        try text.write(to: inner.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try text.write(to: folder.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let one = try Compressor.zip([inner])
        XCTAssertEqual(one.output?.lastPathComponent, "Notes.zip")
        XCTAssertLessThan(one.after, one.before / 10)
        let several = try Compressor.zip([inner, folder.appendingPathComponent("b.txt")])
        XCTAssertEqual(several.output?.lastPathComponent, "Archive.zip")
        let listing = Process()
        listing.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listing.arguments = ["-Z1", several.output!.path]
        let pipe = Pipe()
        listing.standardOutput = pipe
        try listing.run()
        listing.waitUntilExit()
        let names = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!.split(separator: "\n").map(String.init)
        XCTAssertEqual(Set(names), ["Notes/", "Notes/a.txt", "b.txt"], "the contents, not links to them")
    }

    func testZippingSeveralKeepsLinksInsideAsLinks() throws {
        // A folder with a link pointing outside it: the outside file must not end up in the archive.
        let outside = folder.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "private".write(to: outside.appendingPathComponent("private.txt"), atomically: true, encoding: .utf8)
        let project = folder.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "code".write(to: project.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("link"), withDestinationURL: outside)
        try "notes".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let result = try Compressor.zip([project, folder.appendingPathComponent("notes.txt")])
        let listing = Process()
        listing.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listing.arguments = ["-Z1", result.output!.path]
        let pipe = Pipe()
        listing.standardOutput = pipe
        try listing.run()
        listing.waitUntilExit()
        let names = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
        XCTAssertFalse(names.contains("private.txt"), names)
        XCTAssertTrue(names.contains("proj/main.txt"), names)
    }

    func testCancellingAVideoStraightAwayDoesNotCrash() async throws {
        guard let ffmpeg = Tools.ffmpeg else { throw XCTSkip("FFmpeg isn't installed") }
        let movie = try await makeVideo()
        let job = Task { try await Compressor.compress(movie, level: .smallest, ffmpeg: ffmpeg) }
        job.cancel()
        _ = try? await job.value
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertFalse(left.contains { $0.contains("-compressed") }, "nothing half-made is kept: \(left)")
    }
}

/// Progress values reported from another thread.
final class LockedValues: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    func add(_ value: Double) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return stored }
}
