import AppKit
import PocketCore
import SwiftUI
import XCTest
@testable import Pocket

@MainActor
final class BeautifyWindowTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "pocket-beautify-\(UUID().uuidString)")! }
    /// A clipboard of the test's own, so the real one is never looked at.
    private func board() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name("pocket-beautify-\(UUID().uuidString)")) }

    static func screenshot(_ title: String = "Calendar", _ lines: [String] = ["Design review with the team", "Thursday, 4 December, 14:00"]) -> CGImage {
        NSBitmapImageRep(data: SyntheticScreenshotImage.png(title: title, lines: lines))!.cgImage!
    }

    private func waitForPreview(_ model: BeautifyModel, toBe width: Int) async throws {
        for _ in 0..<100 where model.preview?.width != width { try await Task.sleep(for: .milliseconds(20)) }
    }

    func testOffersAPictureFirstThenTheStyle() async throws {
        let model = BeautifyModel(defaults: defaults(), pasteboard: board())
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
        XCTAssertTrue(model.handle(.typed("r")))
        XCTAssertEqual(model.style.corners, .medium, "R makes the corners rounder")
        let firstSeed = model.style.seed
        XCTAssertTrue(model.handle(.typed("n")))
        XCTAssertEqual(model.style.backdrop, .random)
        XCTAssertNotEqual(model.style.seed, firstSeed, "N draws a new random backdrop")
        let secondSeed = model.style.seed
        model.choose(.random)
        XCTAssertNotEqual(model.style.seed, secondSeed, "choosing Random again draws another")
        XCTAssertFalse(model.handle(.typed("x")), "other keys aren't taken")
    }

    func testGoingBackForAnotherPicture() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("pocket-beautify-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let model = BeautifyModel(defaults: defaults(), pasteboard: board)
        XCTAssertEqual(model.items.first?.id, "choose", "with nothing copied, choosing comes first")

        model.show(Self.screenshot(), name: "Calendar", source: nil)
        // Esc puts the picture away rather than closing the window; a second Esc closes it.
        XCTAssertTrue(model.handle(.escape))
        XCTAssertNil(model.original)
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.handle(.escape))

        // A newly copied picture is offered first, and ↩ pastes it.
        let png = SyntheticScreenshotImage.png(title: "Xcode", lines: ["Build failed"])
        board.clearContents()
        board.setData(png, forType: .png)
        XCTAssertEqual(model.items.first?.id, "paste")
        XCTAssertEqual(model.items.first?.detail, "the picture you copied")
        XCTAssertTrue(model.handle(.enter))
        XCTAssertEqual(model.name, "Screenshot")
        XCTAssertNotNil(model.preview)

        // Another Picture goes back to the start too.
        model.selection = try XCTUnwrap(model.items.firstIndex { $0.id == "again" })
        XCTAssertTrue(model.handle(.enter))
        XCTAssertNil(model.original)

        // ⌘V replaces whatever is showing, and Copy writes the finished PNG (to this test's own clipboard).
        model.show(Self.screenshot(), name: "Calendar", source: nil)
        XCTAssertTrue(model.handle(.command("v")))
        XCTAssertEqual(model.name, "Screenshot")
        XCTAssertTrue(model.handle(.command("c")))
        for _ in 0..<100 where !model.copied { try await Task.sleep(for: .milliseconds(20)) }
        let copied = try XCTUnwrap(board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) })
        XCTAssertGreaterThan(copied.pixelsWide, 1200, "the full-size picture, with room around it")
    }

    func testRemembersTheStyle() {
        let store = defaults()
        let model = BeautifyModel(defaults: store, pasteboard: board())
        model.style.backdrop = .sunset
        model.style.shadow = false
        model.style.corners = .large
        let again = BeautifyModel(defaults: store, pasteboard: board())
        XCTAssertEqual(again.style.backdrop, .sunset)
        XCTAssertFalse(again.style.shadow)
        XCTAssertEqual(again.style.corners, .large)
    }

    /// The picture always gets its room: everything fits under the window's top on this screen.
    func testThePictureIsNeverSqueezedOut() throws {
        let model = BeautifyModel(defaults: defaults(), pasteboard: board())
        model.show(Self.screenshot(), name: "Calendar", source: nil)
        let screen = try XCTUnwrap(NSScreen.main)
        let room = screen.frame.height * 0.8 - (screen.visibleFrame.minY - screen.frame.minY)
        XCTAssertLessThanOrEqual(SpotlightRendering.size(BeautifyView(model: model)).height, room)
        XCTAssertGreaterThanOrEqual(BeautifyPreview.pictureHeight, 150)
    }

    func testIsSpotlightWidth() {
        let model = BeautifyModel(defaults: defaults(), pasteboard: board())
        XCTAssertEqual(SpotlightRendering.size(BeautifyView(model: model)).width, Spot.width, accuracy: 0.5)
        model.show(Self.screenshot(), name: "Calendar", source: nil)
        XCTAssertEqual(SpotlightRendering.size(BeautifyView(model: model)).width, Spot.width, accuracy: 0.5)
    }

    func testDesignRenders() throws {
        guard ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] != nil
              || ProcessInfo.processInfo.environment["POCKET_README_OUT"] != nil else { return }
        let empty = BeautifyModel(defaults: defaults(), pasteboard: board())
        let midnight = BeautifyModel(defaults: defaults(), pasteboard: board())
        midnight.show(Self.screenshot(), name: "Calendar", source: nil)
        let sunset = BeautifyModel(defaults: defaults(), pasteboard: board())
        sunset.style = BeautifyStyle(backdrop: .random, size: .wide, corners: .extraLarge, seed: 20261202)
        sunset.show(Self.screenshot("Xcode", ["No such module 'Alamofire'", "Build failed"]), name: "Xcode", source: nil)
        try SpotlightRendering.renderTool("Beautify", states: [
            ("1 choose", false, AnyView(BeautifyView(model: empty))),
            ("2 midnight", true, AnyView(BeautifyView(model: midnight))),
            ("3 random, round 16:9", false, AnyView(BeautifyView(model: sunset))),
        ], canvas: CGSize(width: 960, height: 1000), readme: ["2 midnight": "beautify"])
        // Six random backdrops side by side, with every corner level, to judge them by eye.
        if let folder = try SpotlightRendering.folder("Beautify") {
            var samples: [(name: String, url: URL)] = []
            for (index, seed) in [UInt64(7), 21, 99, 512, 4096, 90210].enumerated() {
                let corners = BeautifyStyle.Corners.allCases[(index % 5)]
                let style = BeautifyStyle(backdrop: .random, padding: .large, corners: corners, seed: seed)
                let url = folder.appendingPathComponent("random \(seed).png")
                let image = try XCTUnwrap(Beautifier.render(Self.screenshot(), style: style))
                try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
                samples.append(("seed \(seed), corners \(corners.title)", url))
            }
            try SpotlightRendering.overview("Random backdrops", samples, columns: 3, to: folder.appendingPathComponent("Random.png"))
        }
        // What Beautify makes, at full size, for the README.
        if let out = ProcessInfo.processInfo.environment["POCKET_README_OUT"],
           let result = Beautifier.render(Self.screenshot(), style: BeautifyStyle(backdrop: .midnight, padding: .medium)),
           let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("beautify-result.png"))
        }
    }
}
