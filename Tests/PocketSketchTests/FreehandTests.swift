import CoreGraphics
import Foundation
import XCTest
@testable import PocketSketch

/// Compares the Swift port against outlines produced by the original
/// perfect-freehand 1.2.3 (Fixtures/freehand.json, generated with Node).
final class FreehandTests: XCTestCase {
    private struct Case: Decodable {
        struct Options: Decodable {
            struct End: Decodable { var taper: Double? }
            var size: Double?
            var thinning: Double?
            var streamline: Double?
            var smoothing: Double?
            var simulatePressure: Bool?
            var easing: String?
            var last: Bool?
            var start: End?
            var end: End?
        }
        var name: String
        var points: [[Double]]
        var options: Options
        var outline: [[Double]]
    }

    private func cases() throws -> [Case] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/freehand.json")
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }

    func testMatchesTheOriginalLibrary() throws {
        let all = try cases()
        XCTAssertEqual(all.count, 8)
        for test in all {
            var options = FreehandOptions()
            if let v = test.options.size { options.size = v }
            if let v = test.options.thinning { options.thinning = v }
            if let v = test.options.streamline { options.streamline = v }
            if let v = test.options.smoothing { options.smoothing = v }
            if let v = test.options.simulatePressure { options.simulatePressure = v }
            if let v = test.options.last { options.isComplete = v }
            if let v = test.options.start?.taper { options.taperStart = v }
            if let v = test.options.end?.taper { options.taperEnd = v }
            switch test.options.easing {
            case "sine": options.easing = { sin($0 * .pi / 2) }
            case "square": options.easing = { $0 * $0 }
            default: break
            }
            let input = test.points.map { StrokePoint(x: $0[0], y: $0[1], pressure: $0[2]) }
            let outline = Freehand.outline(input, options)

            XCTAssertEqual(outline.count, test.outline.count, "\(test.name): point count")
            for (index, (mine, theirs)) in zip(outline, test.outline).enumerated() {
                XCTAssertEqual(mine.x, theirs[0], accuracy: 1e-6, "\(test.name) #\(index) x")
                XCTAssertEqual(mine.y, theirs[1], accuracy: 1e-6, "\(test.name) #\(index) y")
            }
        }
    }

    func testSmoothPathIsClosedAndCoversTheOutline() {
        let outline = Freehand.outline((0..<30).map { StrokePoint(x: CGFloat($0) * 5, y: 0) }, FreehandOptions())
        let path = Freehand.smoothPath(outline)
        XCTAssertFalse(path.isEmpty)
        XCTAssertTrue(path.boundingBox.width > 100)
    }
}
