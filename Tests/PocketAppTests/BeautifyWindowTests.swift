import AppKit
import PocketCore
import SwiftUI
import XCTest
@testable import Pocket

@MainActor
final class BeautifyWindowTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "pocket-beautify-\(UUID().uuidString)")! }

    static func screenshot(_ title: String = "Calendar", _ lines: [String] = ["Design review with the team", "Thursday, 4 December, 14:00"]) -> CGImage {
        NSBitmapImageRep(data: SyntheticScreenshotImage.png(title: title, lines: lines))!.cgImage!
    }

    private func waitForPreview(_ model: BeautifyModel, toBe width: Int) async throws {
        for _ in 0..<100 where model.preview?.width != width { try await Task.sleep(for: .milliseconds(20)) }
    }

    func testOffersAPictureFirstThenTheStyle() async throws {
        let model = BeautifyModel(defaults: defaults())
        XCTAssertEqual(model.items.map(\.id), ["choose", "paste"])
        XCTAssertNil(model.preview)

        model.show(Self.screenshot(), name: "Calendar", source: nil)
        XCTAssertEqual(model.items.map(\.id), ["copy", "save", "again"], "copying comes first, ready for ↩")
        XCTAssertEqual(model.swatches.count, BeautifyStyle.Backdrop.allCases.count)
        let preview = try XCTUnwrap(model.preview, "the preview is there as soon as the picture is")
        XCTAssertLessThanOrEqual(max(preview.width, preview.height), 1300, "previews are made from a smaller copy")

        // S steps through the shapes; the preview follows.
        XCTAssertTrue(model.handle(.typed("s")))
        XCTAssertEqual(model.style.size, .wide)
        let wide = preview.height * 16 / 9
        try await waitForPreview(model, toBe: wide)
        let shown = try XCTUnwrap(model.preview)
        XCTAssertEqual(Double(shown.width) / Double(shown.height), 16.0 / 9.0, accuracy: 0.01)
        XCTAssertTrue(model.handle(.typed("b")))
        XCTAssertEqual(model.style.backdrop, .dawn, "B moves to the next background")
        XCTAssertTrue(model.handle(.typed("D")))
        XCTAssertFalse(model.style.shadow)
        XCTAssertFalse(model.handle(.typed("x")), "other keys aren't taken")
    }

    func testRemembersTheStyle() {
        let store = defaults()
        let model = BeautifyModel(defaults: store)
        model.style.backdrop = .sunset
        model.style.shadow = false
        let again = BeautifyModel(defaults: store)
        XCTAssertEqual(again.style.backdrop, .sunset)
        XCTAssertFalse(again.style.shadow)
    }

    /// The picture always gets its room: everything fits under the window's top on this screen.
    func testThePictureIsNeverSqueezedOut() throws {
        let model = BeautifyModel(defaults: defaults())
        model.show(Self.screenshot(), name: "Calendar", source: nil)
        let screen = try XCTUnwrap(NSScreen.main)
        let room = screen.frame.height * 0.8 - (screen.visibleFrame.minY - screen.frame.minY)
        XCTAssertLessThanOrEqual(SpotlightRendering.size(BeautifyView(model: model)).height, room)
        XCTAssertGreaterThanOrEqual(BeautifyPreview.pictureHeight, 150)
    }

    func testIsSpotlightWidth() {
        let model = BeautifyModel(defaults: defaults())
        XCTAssertEqual(SpotlightRendering.size(BeautifyView(model: model)).width, Spot.width, accuracy: 0.5)
        model.show(Self.screenshot(), name: "Calendar", source: nil)
        XCTAssertEqual(SpotlightRendering.size(BeautifyView(model: model)).width, Spot.width, accuracy: 0.5)
    }

    func testDesignRenders() throws {
        guard ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] != nil
              || ProcessInfo.processInfo.environment["POCKET_README_OUT"] != nil else { return }
        let empty = BeautifyModel(defaults: defaults())
        let midnight = BeautifyModel(defaults: defaults())
        midnight.show(Self.screenshot(), name: "Calendar", source: nil)
        let sunset = BeautifyModel(defaults: defaults())
        sunset.style = BeautifyStyle(backdrop: .sunset, size: .wide)
        sunset.show(Self.screenshot("Xcode", ["No such module 'Alamofire'", "Build failed"]), name: "Xcode", source: nil)
        try SpotlightRendering.renderTool("Beautify", states: [
            ("1 choose", false, AnyView(BeautifyView(model: empty))),
            ("2 midnight", true, AnyView(BeautifyView(model: midnight))),
            ("3 sunset 16:9", false, AnyView(BeautifyView(model: sunset))),
        ], canvas: CGSize(width: 960, height: 1000), readme: ["2 midnight": "beautify"])
        // What Beautify makes, at full size, for the README.
        if let out = ProcessInfo.processInfo.environment["POCKET_README_OUT"],
           let result = Beautifier.render(Self.screenshot(), style: BeautifyStyle(backdrop: .midnight, padding: .medium)),
           let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("beautify-result.png"))
        }
    }
}
