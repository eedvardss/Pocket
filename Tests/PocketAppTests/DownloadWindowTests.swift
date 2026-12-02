import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// The Download window's states, keys and layout, and its design renders (offscreen only).
@MainActor
final class DownloadWindowTests: XCTestCase {
    static let link = "https://www.youtube.com/watch?v=Bunny42GardenX"
    static let recents = ["Garden timelapse, spring [Gt1] [1080p].mp4", "Three photos from a post", "Keynote highlights in 10 minutes [Kh2] [2160p].mp4",
                          "Lecture recording [Lr3] [720p].mp4"]
        .map { URL(fileURLWithPath: "/tmp/pocket-download-test/" + $0, isDirectory: !$0.hasSuffix(".mp4")) }

    private func model(link: String = "", phase: DownloadModel.Phase = .editing, recents: [URL] = [], clipboard: Bool = false) -> DownloadModel {
        let model = DownloadModel()
        model.preview(link: link, phase: phase, recents: recents, clipboardHasLink: clipboard)
        return model
    }

    func testEmptyOffersPasteAndRecentsNumberedFromOne() {
        let model = model(recents: Self.recents, clipboard: true)
        XCTAssertEqual(model.rows.map(\.title), ["Paste Link", "Garden timelapse, spring", "Three photos from a post",
                                                  "Keynote highlights in 10 minutes", "Lecture recording"])
        XCTAssertEqual((0..<5).map { model.hint($0) }, ["↩", "⌘1", "⌘2", "⌘3", "⌘4"])
        XCTAssertTrue(model.handle(.down))
        XCTAssertEqual((0..<2).map { model.hint($0) }, ["⌘V", "↩"])
    }

    func testNothingToShowMeansNoPanel() {
        XCTAssertTrue(model().rows.isEmpty)
    }

    func testPastedLinkOffersTheThreeChoices() {
        let model = model(link: Self.link)
        XCTAssertEqual(model.rows.map(\.title), ["Download Video", "Download Thumbnail", "Save To"])
        XCTAssertEqual(model.rows.last?.detail, model.folder.lastPathComponent)
        XCTAssertEqual((0..<3).map { model.hint($0) }, ["↩", "⌘2", "⌘3"])
        XCTAssertEqual(self.model(link: "https://x.com/someone/status/1").rows[1].title, "Download Pictures")
    }

    func testUnsupportedLinkExplainsAndOffersNothing() {
        let rows = model(link: "https://example.com/video").rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].action)
        XCTAssertNil(model(link: "https://example.com/video").hint(0))
    }

    func testArrowsStayInsideTheRows() {
        let model = model(link: Self.link)
        XCTAssertTrue(model.handle(.up))
        XCTAssertEqual(model.selection, 0)
        for _ in 0..<5 { _ = model.handle(.down) }
        XCTAssertEqual(model.selection, 2)
    }

    func testDownloadingShowsNoPanelAndCancelKeyStops() {
        let model = model(link: Self.link, phase: .downloading(kind: .video, title: "Baby bunnies", fraction: 0.38))
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertTrue(model.handle(.command(".")))
        XCTAssertEqual(model.phase, .editing)
        XCTAssertEqual(model.link, Self.link, "cancelling keeps the link to try again")
        XCTAssertFalse(model.handle(.command(".")), "⌘. does nothing when nothing is downloading")
    }

    func testEscapeIsLeftToTheWindowSoDownloadsKeepGoing() {
        let model = model(link: Self.link, phase: .downloading(kind: .video, title: nil, fraction: nil))
        XCTAssertFalse(model.handle(.escape))
        XCTAssertTrue(model.isDownloading)
    }

    func testDoneOffersShowAndOpen() {
        let file = URL(fileURLWithPath: "/tmp/Baby bunnies [x] [1080p].mp4")
        let model = model(phase: .done(file))
        XCTAssertEqual(model.rows.map(\.title), ["Show in Finder", "Open"])
        XCTAssertFalse(model.handle(.command("v")), "pasting a new link goes to the field")
        XCTAssertEqual(model.phase, .editing, "and starts over")
    }

    func testFailureOffersTryAgainWithTheReason() {
        let rows = model(link: Self.link, phase: .failed("This video is private.")).rows
        XCTAssertEqual(rows.map(\.title), ["Try Again"])
        XCTAssertEqual(rows[0].detail, "This video is private.")
    }

    func testEditingTheLinkClearsAFailure() {
        let model = model(link: Self.link, phase: .failed("Nope"))
        model.link = "https://youtu.be/other"
        XCTAssertEqual(model.phase, .editing)
    }

    func testGlassIsSpotlightWidthInEveryState() {
        let file = URL(fileURLWithPath: "/tmp/A very long title that goes on and on and on and on and on and on [x] [1080p].mp4")
        let long = "https://www.youtube.com/watch?v=" + String(repeating: "a-very-long-link-", count: 8)
        for model in [model(recents: Self.recents, clipboard: true), model(link: long), model(link: long, phase: .downloading(kind: .video, title: file.lastPathComponent, fraction: 0.5)),
                      model(phase: .done(file)), model(link: long, phase: .failed(String(repeating: "A long error. ", count: 40)))] {
            XCTAssertEqual(SpotlightRendering.size(DownloadView(model: model)).width, Spot.width, accuracy: 0.5)
        }
    }

    func testDesignRenders() throws {
        let item = "Baby bunnies exploring the garden"
        let file = URL(fileURLWithPath: "/tmp/\(item) [Bunny42GardenX] [1080p].mp4")
        let states: [(String, Bool, DownloadModel)] = [
            ("1 empty", false, model(recents: Self.recents, clipboard: true)),
            ("2 pasted", true, model(link: Self.link)),
            ("3 downloading", false, model(link: Self.link, phase: .downloading(kind: .video, title: item, fraction: 0.38))),
            ("4 done", false, model(phase: .done(file))),
            ("5 not supported", false, model(link: "https://example.com/watch/123")),
        ]
        try SpotlightRendering.renderTool("Download", states: states.map { ($0.0, $0.1, AnyView(DownloadView(model: $0.2))) },
                                          readme: ["2 pasted": "download"])
    }
}
