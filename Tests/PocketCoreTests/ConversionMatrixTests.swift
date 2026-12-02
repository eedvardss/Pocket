import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PocketCore

/// Every format Convert offers really converts: tiny generated inputs of each kind go through the native
/// converter into every target offered for them, and media results are decoded again to prove they're
/// whole. Runs only where FFmpeg is installed (as Convert itself needs).
final class ConversionMatrixTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-convert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testOfferedTargetsPerKind() {
        XCTAssertEqual(NativeConverter.targets(forExtension: "mp4"),
                       ["mov", "m4v", "mkv", "webm", "gif", "avi", "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus"])
        XCTAssertEqual(NativeConverter.targets(forExtension: "MOV").prefix(3), ["mp4", "m4v", "mkv"])
        XCTAssertEqual(NativeConverter.targets(forExtension: "wav"), ["mp3", "m4a", "flac", "aac", "ogg", "opus"])
        XCTAssertEqual(NativeConverter.targets(forExtension: "png"), ["jpg", "heic", "pdf", "tiff", "avif", "gif", "bmp", "ico"])
        XCTAssertEqual(NativeConverter.targets(forExtension: "jpeg").first, "png", "jpeg is jpg: not offered to itself")
        XCTAssertFalse(NativeConverter.targets(forExtension: "jpeg").contains("jpg"))
        XCTAssertEqual(NativeConverter.targets(forExtension: "pdf"), ["png", "jpg", "heic", "tiff"])
        XCTAssertFalse(NativeConverter.targets(forExtension: "gif").contains { NativeConverter.audioTargets.contains($0) }, "a GIF has no sound")
        XCTAssertEqual(NativeConverter.targets(forExtension: "docx"), [], "left to the web converter")
    }

    func testEveryOfferedPairConverts() throws {
        guard let ffmpeg = Tools.ffmpeg else { throw XCTSkip("FFmpeg isn't installed") }
        // Inputs: one clip, one sound and one picture made here, the rest converted from them.
        let clip = folder.appendingPathComponent("clip.mp4"), sound = folder.appendingPathComponent("sound.wav")
        try run(ffmpeg, ["-f", "lavfi", "-i", "testsrc=size=96x64:rate=10", "-f", "lavfi", "-i", "sine=frequency=440",
                         "-t", "0.6", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-c:a", "aac", "-shortest", clip.path])
        try run(ffmpeg, ["-f", "lavfi", "-i", "sine=frequency=440", "-t", "0.6", sound.path])
        let picture = folder.appendingPathComponent("picture.png")
        try writePicture(to: picture)
        let page = folder.appendingPathComponent("page.pdf")
        try writePDF(to: page)

        var inputs = [clip, sound, picture, page]
        let sources = folder.appendingPathComponent("sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        for (from, targets) in [(clip, NativeConverter.videoTargets.filter { $0 != "mp4" }),
                                (sound, NativeConverter.audioTargets),
                                (picture, NativeConverter.imageTargets.filter { $0 != "png" && $0 != "pdf" })] {
            for target in targets {
                inputs.append(try XCTUnwrap(try NativeConverter.convert(from, to: target, in: sources, ffmpeg: ffmpeg), "make a .\(target) input"))
            }
        }

        var failures: [String] = []
        var count = 0
        for input in inputs {
            let out = folder.appendingPathComponent("out-\(input.pathExtension)-\(UUID().uuidString.prefix(6))")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for target in NativeConverter.targets(forExtension: input.pathExtension) {
                count += 1
                let pair = "\(input.pathExtension) → \(target)"
                do {
                    guard let result = try NativeConverter.convert(input, to: target, in: out, ffmpeg: ffmpeg) else {
                        failures.append("\(pair): not converted")
                        continue
                    }
                    let size = (try? result.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard size > 100 else { failures.append("\(pair): empty result"); continue }
                    if NativeConverter.videoExtensions.contains(target) || NativeConverter.audioExtensions.contains(target) {
                        let decoded = try Subprocess.run(ffmpeg, ["-v", "error", "-i", result.path, "-f", "null", "-"])
                        if decoded.status != 0 { failures.append("\(pair): doesn't decode: \(decoded.stderr.prefix(200))") }
                    } else if CGImageSourceCreateWithURL(result as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) == nil
                                && target != "pdf" {
                        failures.append("\(pair): not a readable picture")
                    }
                } catch {
                    failures.append("\(pair): \(error.localizedDescription.prefix(200))")
                }
            }
        }
        XCTAssertGreaterThan(count, 150)
        XCTAssertEqual(failures, [], "every offered format converts")
    }

    private func run(_ ffmpeg: URL, _ arguments: [String]) throws {
        let result = try Subprocess.run(ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y"] + arguments)
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    private func writePicture(to url: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        context.setFillColor(CGColor(red: 1, green: 0.6, blue: 0.1, alpha: 0.7))
        context.fillEllipse(in: CGRect(x: 10, y: 8, width: 30, height: 30))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func writePDF(to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 200, height: 260)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 20, y: 200, width: 160, height: 20))
        context.endPDFPage()
        context.closePDF()
    }
}
