import AppKit
import XCTest
@testable import PocketCore

final class BackgroundRemovalTests: XCTestCase {
    private func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8 {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return bytes[3]
    }

    func testLiftsAnAnimalFromItsBackground() throws {
        let url = URL(fileURLWithPath: "/Library/User Pictures/Animals/Parrot.heic")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no sample picture") }
        let result = try BackgroundRemover.remove(fromFile: url)
        XCTAssertEqual(result.method, .subject)
        let image = result.image
        // Corners are see-through; the middle (the bird) isn't.
        XCTAssertEqual(alpha(image, 2, 2), 0)
        XCTAssertGreaterThan(alpha(image, image.width / 2, image.height / 2), 200)
        if let out = ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] {
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out).appendingPathComponent("parrot-cutout.png"))
        }
        let cropped = try BackgroundRemover.remove(fromFile: url, crop: true)
        XCTAssertLessThanOrEqual(cropped.image.width, image.width)
    }

    func testPlainBackgroundIsTakenAway() throws {
        // Dark "ink" on off-white paper: no subject for Vision, a plain background.
        let context = CGContext(data: nil, width: 300, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 120))
        context.setStrokeColor(CGColor(srgbRed: 0.05, green: 0.1, blue: 0.4, alpha: 1))
        context.setLineWidth(6)
        context.move(to: CGPoint(x: 30, y: 60)); context.addCurve(to: CGPoint(x: 270, y: 60), control1: CGPoint(x: 100, y: 120), control2: CGPoint(x: 200, y: 0))
        context.strokePath()
        let image = context.makeImage()!
        let cut = try XCTUnwrap(BackgroundRemover.removeSolidBackground(image, crop: false))
        XCTAssertEqual(alpha(cut, 5, 5), 0, "paper gone")
        XCTAssertEqual(alpha(cut, 30, 60), 255, "ink kept")
        let cropped = try XCTUnwrap(BackgroundRemover.removeSolidBackground(image, crop: true))
        XCTAssertLessThan(cropped.width, 260)
    }

    func testBusyPicturesWithoutASubjectSayNo() {
        // Random noise: neither a subject nor plain edges.
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var seed: UInt32 = 1
        for y in 0..<64 { for x in 0..<64 {
            seed = seed &* 1_103_515_245 &+ 12345
            context.setFillColor(CGColor(srgbRed: Double(seed >> 24) / 255, green: Double((seed >> 16) & 255) / 255, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: x, y: y, width: 1, height: 1))
        } }
        XCTAssertNil(BackgroundRemover.removeSolidBackground(context.makeImage()!, crop: false))
    }
}
