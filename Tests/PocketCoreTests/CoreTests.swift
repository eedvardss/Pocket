import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PocketCore

final class ConversionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func writeRedPNG(_ name: String, alpha: Bool = false) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha ? 0 : 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testImageConversionNeverOverwrites() throws {
        let source = try writeRedPNG("test.png")
        let existing = folder.appendingPathComponent("test.jpg")
        try Data("original".utf8).write(to: existing)

        let result = try XCTUnwrap(try NativeConverter.convert(source, to: "JPG", in: folder, ffmpeg: nil))
        XCTAssertEqual(result.lastPathComponent, "test 2.jpg")
        XCTAssertEqual(try Data(contentsOf: existing), Data("original".utf8))
        let type = CGImageSourceCreateWithURL(result as CFURL, nil).flatMap(CGImageSourceGetType) as String?
        XCTAssertEqual(type, UTType.jpeg.identifier)
    }

    func testTransparentImageIsFlattenedOntoWhiteForJPEG() throws {
        let source = try writeRedPNG("clear.png", alpha: true)
        let result = try XCTUnwrap(try NativeConverter.convert(source, to: "jpg", in: folder, ffmpeg: nil))
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(result as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let context = try XCTUnwrap(RedactionDocument.rgbContext(width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let first = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(first[0], 240)
        XCTAssertGreaterThan(first[1], 240)
    }

    func testUnsupportedFormatsFallThroughToTheWebConverter() throws {
        let source = try writeRedPNG("a.png")
        // WebP isn't writable by ImageIO and isn't a media format, so it's left for the web converter.
        XCTAssertNil(try NativeConverter.convert(source, to: "webp", in: folder, ffmpeg: nil))
        // Media formats without FFmpeg also fall through.
        XCTAssertNil(try NativeConverter.convert(source, to: "mp4", in: folder, ffmpeg: nil))
    }

    func testFFmpegFailureCleansUpAndReports() throws {
        let source = try writeRedPNG("a.png")
        let fakeFFmpeg = URL(fileURLWithPath: "/usr/bin/false")
        XCTAssertThrowsError(try NativeConverter.convert(source, to: "mp3", in: folder, ffmpeg: fakeFFmpeg))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("a.mp3").path))
    }

    func testExtensionNormalisation() throws {
        XCTAssertEqual(try NativeConverter.normalizedExtension(" .PNG\n"), "png")
        XCTAssertThrowsError(try NativeConverter.normalizedExtension("../x"))
        XCTAssertThrowsError(try NativeConverter.normalizedExtension(""))
        XCTAssertThrowsError(try NativeConverter.normalizedExtension("abcdefghijklm"))
    }

    func testFFmpegArguments() {
        let source = URL(fileURLWithPath: "/in/clip.mkv")
        let video = NativeConverter.ffmpegArguments(source: source, destination: URL(fileURLWithPath: "/out/clip.mp4"), ext: "mp4")
        XCTAssertEqual(Array(video.prefix(7)), ["-hide_banner", "-loglevel", "error", "-nostdin", "-n", "-i", "/in/clip.mkv"])
        XCTAssertTrue(video.contains("h264_videotoolbox"))
        XCTAssertEqual(video.last, "/out/clip.mp4")
        let audio = NativeConverter.ffmpegArguments(source: source, destination: URL(fileURLWithPath: "/out/clip.mp3"), ext: "mp3")
        XCTAssertTrue(audio.contains("-vn"))
        XCTAssertFalse(audio.contains("h264_videotoolbox"))
    }
}

final class SupportTests: XCTestCase {
    func testUniqueNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.txt")
        XCTAssertEqual(FileNaming.unique(file), file)
        try Data().write(to: file)
        try Data().write(to: folder.appendingPathComponent("a 2.txt"))
        XCTAssertEqual(FileNaming.unique(file).lastPathComponent, "a 3.txt")
    }

    func testSafeNameStripsDirectories() {
        XCTAssertEqual(FileNaming.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(FileNaming.safeName("out.pdf"), "out.pdf")
        XCTAssertEqual(FileNaming.safeName(".."), "converted")
        XCTAssertEqual(FileNaming.safeName("  "), "converted")
    }

    func testSubprocessDrainsLargeStderr() throws {
        // More than a pipe buffer (64 KB) on stderr must not deadlock.
        let output = try Subprocess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "head -c 300000 /dev/zero | tr '\\0' x >&2; echo done"])
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(output.stdout, "done\n")
        XCTAssertEqual(output.stderr.count, 300_000)
    }

    func testSubprocessPassesStdin() throws {
        let output = try Subprocess.run(URL(fileURLWithPath: "/bin/cat"), [], input: Data("hello".utf8))
        XCTAssertEqual(output.stdout, "hello")
    }
}

final class DownloadTests: XCTestCase {
    func testValidatedLinks() throws {
        XCTAssertEqual(try DownloadRequest.validatedLink("  https://www.youtube.com/watch?v=x \n"), "https://www.youtube.com/watch?v=x")
        XCTAssertNoThrow(try DownloadRequest.validatedLink("https://youtu.be/x"))
        XCTAssertNoThrow(try DownloadRequest.validatedLink("https://x.com/a/status/1"))
        XCTAssertNoThrow(try DownloadRequest.validatedLink("https://www.instagram.com/p/abc/"))
        XCTAssertThrowsError(try DownloadRequest.validatedLink("https://notyoutube.com/x"))
        XCTAssertThrowsError(try DownloadRequest.validatedLink("https://youtube.com.evil.example/x"))
        XCTAssertThrowsError(try DownloadRequest.validatedLink("file:///etc/passwd"))
        XCTAssertThrowsError(try DownloadRequest.validatedLink("youtube.com/watch"))
    }

    func testRequestEncodesTheFieldsDownloadPyReads() throws {
        let request = DownloadRequest(url: "https://youtu.be/x", directory: "/tmp", kind: .pictures, quality: .p720, ffmpeg: "/opt/ffmpeg", node: nil)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["url"] as? String, "https://youtu.be/x")
        XCTAssertEqual(json["kind"] as? String, "Pictures")
        XCTAssertEqual(json["quality"] as? String, "720p")
        XCTAssertEqual(json["ffmpeg"] as? String, "/opt/ffmpeg")
    }

    func testProgressReports() {
        XCTAssertEqual(DownloadProgress.parse(#"POCKET {"title": "A | title", "fraction": 0.38}"#), DownloadProgress(title: "A | title", fraction: 0.38))
        XCTAssertEqual(DownloadProgress.parse(#"POCKET {"title": null, "fraction": null}"#), DownloadProgress())
        XCTAssertEqual(DownloadProgress.parse(#"POCKET {"title": " ", "fraction": 1.7}"#), DownloadProgress(title: nil, fraction: 1))
        XCTAssertNil(DownloadProgress.parse("WARNING: something"))
        XCTAssertNil(DownloadProgress.parse("POCKET not json"))
    }

    func testTitleFromSavedFileName() {
        XCTAssertEqual(DownloadProgress.title(fromFileName: "Baby bunnies [Bunny42] [1080p].mp4"), "Baby bunnies")
        XCTAssertEqual(DownloadProgress.title(fromFileName: "Keynote [part 2] intro [abc].png"), "Keynote [part 2] intro")
        XCTAssertEqual(DownloadProgress.title(fromFileName: "plain.jpg"), "plain")
    }

    func testResponseDecoding() throws {
        let ok = try JSONDecoder().decode(DownloadResponse.self, from: Data(#"{"path":"/a/b.mp4"}"#.utf8))
        XCTAssertEqual(ok.path, "/a/b.mp4")
        let failed = try JSONDecoder().decode(DownloadResponse.self, from: Data(#"{"error":"nope"}"#.utf8))
        XCTAssertEqual(failed.error, "nope")
    }
}

final class LyricsTests: XCTestCase {
    func testLRCParsing() {
        let lines = LRC.parse("[ar:Artist]\n[offset:-100]\n[00:01.2][00:03.200]Hello\n[00:02]\n[00:99.00]bad\n[00:04.250]End")
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].time, 1.1, accuracy: 0.00001)
        XCTAssertTrue(lines[1].text.isEmpty)
        XCTAssertNil(LRC.index(lines, at: 0))
        XCTAssertEqual(LRC.index(lines, at: 2), 1)
        XCTAssertEqual(LRC.index(lines, at: 3.2), 2)
        XCTAssertEqual(LRC.index(lines, at: 100), 3)
        XCTAssertNil(LRC.index([], at: 100))
    }

    func testResultMatching() {
        let track = SpotifyTrack(id: "test", title: "Song", artist: "Artist", album: "Album", duration: 180, position: 0, playing: true)
        XCTAssertTrue(LyricsResult(trackName: "song", artistName: "artist", duration: 181, instrumental: false, syncedLyrics: "[00:01]Hello").matches(track))
        XCTAssertTrue(LyricsResult(trackName: "Sóng!", artistName: "ARTIST", duration: 178, instrumental: false, syncedLyrics: "x").matches(track))
        XCTAssertFalse(LyricsResult(trackName: "Wrong", artistName: "Artist", duration: 180, instrumental: false, syncedLyrics: "x").matches(track))
        XCTAssertFalse(LyricsResult(trackName: "Song", artistName: "Other", duration: 180, instrumental: false, syncedLyrics: "x").matches(track))
        XCTAssertFalse(LyricsResult(trackName: "Song", artistName: "Artist", duration: 240, instrumental: false, syncedLyrics: "x").matches(track))
    }
}

final class PasteboardTests: XCTestCase {
    private var board: NSPasteboard!

    override func setUp() {
        board = NSPasteboard(name: NSPasteboard.Name("PocketTest-\(UUID().uuidString)"))
    }

    override func tearDown() {
        board.releaseGlobally()
    }

    func testReadsEachKindOfClipboardContent() {
        board.clearContents()
        XCTAssertNil(PastedDocument.read(from: board))

        let pdf = Data("%PDF-1.7 test".utf8)
        board.clearContents()
        board.setData(pdf, forType: .pdf)
        XCTAssertEqual(PastedDocument.read(from: board), .data(pdf))

        let png = Data([0x89, 0x50, 0x4E, 0x47])
        board.clearContents()
        board.setData(png, forType: .png)
        XCTAssertEqual(PastedDocument.read(from: board), .data(png))

        let file = URL(fileURLWithPath: "/tmp/example.pdf")
        board.clearContents()
        board.writeObjects([file as NSURL])
        XCTAssertEqual(PastedDocument.read(from: board), .file(file))

        board.clearContents()
        board.setString("  https://example.com/image.png ", forType: .string)
        XCTAssertEqual(PastedDocument.read(from: board), .link(URL(string: "https://example.com/image.png")!))

        board.clearContents()
        board.setString("just words", forType: .string)
        XCTAssertNil(PastedDocument.read(from: board))
    }
}
