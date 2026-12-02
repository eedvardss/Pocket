import PocketCore
import SwiftUI
import XCTest
@testable import Pocket

@MainActor
final class CompressWindowTests: XCTestCase {
    private let photo = URL(fileURLWithPath: "/tmp/Holiday.jpg")
    private let video = URL(fileURLWithPath: "/tmp/Clip.mov")
    private let notes = URL(fileURLWithPath: "/tmp/Notes.docx")

    func testRowsDependOnWhatIsChosen() {
        let model = CompressModel()
        XCTAssertEqual(model.items.map(\.id), ["choose"])
        model.set([photo, video])
        XCTAssertEqual(model.items.map(\.id), ["balanced", "smallest", "best", "zip"])
        XCTAssertEqual(model.items.first?.section, "Make smaller copies")
        model.set([notes])
        XCTAssertEqual(model.items.map(\.id), ["zip"], "documents can only be zipped")
    }

    func testResultsShowSizesAndWhatWasLeftAlone() {
        let model = CompressModel()
        let output = URL(fileURLWithPath: "/tmp/Holiday-compressed.jpg")
        model.preview(files: [photo, video], results: [
            CompressionResult(source: photo, output: output, before: 4_200_000, after: 1_100_000, note: nil),
            CompressionResult(source: video, output: nil, before: 9_000_000, after: 9_000_000, note: "Already as small as it gets"),
        ], failures: [(notes, "Not readable")])
        let items = model.items
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].title, "Holiday-compressed.jpg")
        XCTAssertEqual(items[0].detail, "4,2 MB → 1,1 MB · 74% smaller".replacingOccurrences(of: ",", with: Locale.current.decimalSeparator ?? "."))
        XCTAssertEqual(items[0].file, output)
        XCTAssertNil(items[1].action, "nothing to show for a file left alone")
        XCTAssertEqual(items[1].detail, "Already as small as it gets")
        XCTAssertEqual(items[2].detail, "Not readable")
        XCTAssertEqual(items.last?.id, "again")
        XCTAssertEqual(model.saved, 3_100_000)
    }

    func testDesign() throws {
        let empty = CompressModel()
        let chosen = CompressModel()
        chosen.set([photo, video, URL(fileURLWithPath: "/tmp/Scan.pdf")])
        let done = CompressModel()
        done.preview(files: [photo, video], results: [
            CompressionResult(source: photo, output: URL(fileURLWithPath: "/tmp/Holiday-compressed.jpg"), before: 4_200_000, after: 1_100_000, note: nil),
            CompressionResult(source: video, output: URL(fileURLWithPath: "/tmp/Clip-compressed.mov"), before: 84_000_000, after: 21_500_000, note: nil),
            CompressionResult(source: URL(fileURLWithPath: "/tmp/Scan.pdf"), output: nil, before: 300_000, after: 300_000, note: "Already as small as it gets"),
        ])
        try SpotlightRendering.renderTool("Compress", states: [
            ("1 choose", false, AnyView(CompressView(model: empty))),
            ("2 chosen", true, AnyView(CompressView(model: chosen))),
            ("3 done", true, AnyView(CompressView(model: done))),
        ], readme: ["3 done": "compress"])
    }
}
