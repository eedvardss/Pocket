import CoreGraphics
@testable import PocketCore
import XCTest

final class BeautifyTests: XCTestCase {
    /// A plain, opaque "screenshot": solid colour with a dark band across the top, like a title bar.
    private func screenshot(width: Int = 400, height: Int = 300) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 30, width: width, height: 30))
        return context.makeImage()!
    }

    /// A window as macOS captures it: the window in the middle, clear all around (where its shadow would be).
    private func windowCapture() -> CGImage {
        let context = CGContext(data: nil, width: 500, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 0.2))
        context.fill(CGRect(x: 40, y: 30, width: 420, height: 340))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 50, y: 50, width: 400, height: 300))
        return context.makeImage()!
    }

    /// RGBA at (x, y), y counted from the top.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let pixels = Beautifier.rgba(image)!
        let index = (y * image.width + x) * 4
        return Array(pixels[index..<index + 4])
    }

    func testRoomAroundThePictureGrowsWithPadding() throws {
        let shot = screenshot()
        var sizes: [CGSize] = []
        for padding in BeautifyStyle.Padding.allCases {
            let result = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(padding: padding)))
            sizes.append(CGSize(width: result.width, height: result.height))
            XCTAssertEqual(result.width - 400, result.height - 300, "the same room on every side")
        }
        XCTAssertEqual(sizes[1], CGSize(width: 400 + 72, height: 300 + 72), "medium is 9% of the longer side each way")
        XCTAssertLessThan(sizes[0].width, sizes[1].width)
        XCTAssertLessThan(sizes[1].width, sizes[2].width)
    }

    func testFixedSizesHaveTheirProportionsAndStillFitThePicture() throws {
        for (size, ratio) in [(BeautifyStyle.Size.wide, 16.0 / 9.0), (.standard, 4.0 / 3.0), (.square, 1.0)] {
            for shot in [screenshot(width: 400, height: 300), screenshot(width: 300, height: 600), screenshot(width: 900, height: 200)] {
                let result = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(size: size)))
                XCTAssertEqual(Double(result.width) / Double(result.height), ratio, accuracy: 0.01, "\(size) for \(shot.width)×\(shot.height)")
                XCTAssertGreaterThanOrEqual(result.width, shot.width)
                XCTAssertGreaterThanOrEqual(result.height, shot.height)
            }
        }
    }

    func testThePictureIsCentredUntouchedWithRoundedCorners() throws {
        let shot = screenshot()
        let result = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(backdrop: .clear, shadow: false)))
        let pad = (result.width - 400) / 2
        XCTAssertEqual(pixel(result, pad + 200, pad + 150), pixel(shot, 200, 150), "the middle is the screenshot, unchanged")
        XCTAssertEqual(pixel(result, pad + 200, pad + 10), pixel(shot, 200, 10), "the title bar is at the top, not flipped")
        XCTAssertEqual(pixel(result, pad, pad)[3], 0, "the corner is rounded off")
        XCTAssertEqual(pixel(result, pad + 20, pad + 20)[3], 255)
        XCTAssertEqual(pixel(result, 2, 2)[3], 0, "a transparent backdrop is transparent")

        let square = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(backdrop: .clear, corners: .none, shadow: false)))
        XCTAssertEqual(pixel(square, pad, pad), pixel(shot, 0, 0), "square corners when rounding is off")
    }

    func testCornersGetRounderStepByStep() throws {
        let shot = screenshot()
        // How far along the top edge the corner is cut away: grows with each step.
        var cut: [Int] = []
        for corners in BeautifyStyle.Corners.allCases {
            let result = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(backdrop: .clear, corners: corners, shadow: false)))
            let pad = (result.width - 400) / 2
            cut.append((0..<150).first { pixel(result, pad + $0, pad)[3] == 255 } ?? 150)
        }
        XCTAssertEqual(cut[0], 0, "square corners aren't cut at all")
        XCTAssertEqual(cut, cut.sorted(), "\(cut)")
        XCTAssertEqual(Set(cut).count, cut.count, "every step is rounder than the last: \(cut)")
        XCTAssertGreaterThan(cut.last!, 30, "the roundest is clearly round")
    }

    func testRandomBackdropsDifferBySeedAndRepeatForTheSameOne() throws {
        let shot = screenshot()
        func corner(_ seed: UInt64) throws -> [UInt8] {
            let result = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(backdrop: .random, padding: .large, seed: seed)))
            return pixel(result, 12, 12) + pixel(result, result.width - 12, result.height - 12)
        }
        XCTAssertEqual(try corner(42), try corner(42), "the same seed draws the same backdrop, so saving matches the preview")
        let others = try Set((1...6).map { try corner(UInt64($0) * 7919).description })
        XCTAssertGreaterThan(others.count, 4, "different seeds look different")
    }

    func testStylesSavedBeforeCornerLevelsStillOpen() throws {
        let old = #"{"backdrop":"ocean","padding":"large","size":"square","rounded":false,"shadow":true}"#
        let style = try JSONDecoder().decode(BeautifyStyle.self, from: Data(old.utf8))
        XCTAssertEqual(style.backdrop, .ocean)
        XCTAssertEqual(style.corners, .none, "rounding off becomes square corners")
        let rounded = try JSONDecoder().decode(BeautifyStyle.self, from: Data(#"{"rounded":true}"#.utf8))
        XCTAssertEqual(rounded.corners, .small)
        XCTAssertEqual(rounded.backdrop, .midnight, "anything missing keeps its default")
        let again = try JSONDecoder().decode(BeautifyStyle.self, from: JSONEncoder().encode(BeautifyStyle(corners: .extraLarge, seed: 99)))
        XCTAssertEqual(again.corners, .extraLarge)
        XCTAssertEqual(again.seed, 99)
    }

    func testShadowFallsBelowThePicture() throws {
        let result = try XCTUnwrap(Beautifier.render(screenshot(), style: BeautifyStyle(backdrop: .clear)))
        let pad = (result.width - 400) / 2
        let below = pixel(result, result.width / 2, pad + 300 + 8)
        let above = pixel(result, result.width / 2, pad - 8)
        XCTAssertGreaterThan(below[3], above[3], "the shadow is darker below than above, as if lit from above")
        XCTAssertGreaterThan(below[3], 20)
    }

    func testBackdropsLookDifferent() throws {
        let shot = screenshot()
        var corners: [[UInt8]] = []
        for backdrop in BeautifyStyle.Backdrop.allCases where backdrop != .clear {
            let result = try XCTUnwrap(Beautifier.render(shot, style: BeautifyStyle(backdrop: backdrop)))
            let corner = pixel(result, 10, 10)
            XCTAssertEqual(corner[3], 255, "\(backdrop) fills the picture")
            corners.append(corner)
        }
        XCTAssertEqual(Set(corners.map { $0.description }).count, corners.count, "every backdrop has its own colour")
    }

    func testBlurredBackdropTakesItsColoursFromThePicture() throws {
        let result = try XCTUnwrap(Beautifier.render(screenshot(), style: BeautifyStyle(backdrop: .blur, padding: .large)))
        let side = pixel(result, 4, result.height / 2)
        XCTAssertGreaterThan(side[2], side[0], "the blue of the screenshot shows through around it")
    }

    func testWindowCapturesKeepTheirOwnShapeAndShadow() throws {
        let capture = windowCapture()
        XCTAssertTrue(Beautifier.isShaped(capture))
        XCTAssertFalse(Beautifier.isShaped(screenshot()))
        let bounds = try XCTUnwrap(Beautifier.visibleBounds(capture))
        XCTAssertEqual(bounds, CGRect(x: 40, y: 30, width: 420, height: 340), "the clear margin is trimmed, the shadow kept")
        let result = try XCTUnwrap(Beautifier.render(capture, style: BeautifyStyle(backdrop: .clear, padding: .small)))
        let pad = (result.width - 420) / 2
        XCTAssertEqual(result.height, 340 + pad * 2)
        XCTAssertEqual(pixel(result, pad + 15, pad + 25), [255, 255, 255, 255], "the window's corner isn't rounded off again")
    }
}
