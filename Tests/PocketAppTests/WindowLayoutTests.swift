import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// Each fixed-size window's content must fit the window it's shown in.
@MainActor
final class WindowLayoutTests: XCTestCase {
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 100_000))
    }

    func testDownloadFits() {
        let panel = DownloadPanel()
        let width = panel.window!.contentLayoutRect.width
        let model = DownloadModel()
        model.link = "https://www.youtube.com/watch?v=a-very-long-link-that-keeps-going-and-going"
        XCTAssertLessThanOrEqual(size(DownloadView(model: model), width: width).width, width)
        model.status = "Couldn’t save because something went wrong with a very long explanation"
        XCTAssertLessThanOrEqual(size(DownloadView(model: model), width: width).width, width)
    }

    func testConvertFits() {
        let panel = ConvertPanel()
        let width = panel.window!.contentLayoutRect.width
        let model = panel.model
        model.file = URL(fileURLWithPath: "/tmp/a-file-with-an-extremely-long-name-that-should-truncate.mov")
        XCTAssertLessThanOrEqual(size(ConvertView(model: model), width: width).width, width)
    }

    func testSketchWindowKeepsItsMinimumSize() async throws {
        let panel = SketchPanel()
        try await Task.sleep(nanoseconds: 200_000_000)
        panel.window!.contentView!.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(panel.window!.contentMinSize.width, 640)
        XCTAssertGreaterThanOrEqual(panel.window!.contentMinSize.height, 420)
    }

    func testSpeedTestFitsInEveryState() {
        // The window follows its content's height; it must stay short enough for a small screen.
        let width = SpeedTestView.width
        let maximumHeight: CGFloat = 640
        func fits(_ model: SpeedTestModel, _ name: String) {
            let size = NSHostingController(rootView: SpeedTestContent(model: model)).sizeThatFits(in: CGSize(width: width, height: 100_000))
            XCTAssertLessThanOrEqual(size.width, width, "\(name) is too wide")
            XCTAssertLessThanOrEqual(size.height, maximumHeight, "\(name) is too tall: \(size.height)pt")
        }
        let result = SpeedTest.Result(date: Date(), mode: .parallel, downloadMbps: 1234.5, uploadMbps: 987.6, responsivenessRPM: 1500,
                                      rating: "High", idleLatencyMs: 12, interfaceType: "wired", interfaceName: "en7",
                                      server: "a-very-long-edge-server-name.example.aaplimg.com", bytesTransferred: 2_000_000_000)
        fits(SpeedTestModel(toolAvailable: true, history: []), "empty")
        fits(SpeedTestModel(toolAvailable: true, history: Array(repeating: result, count: 10)), "full history")
        let missing = SpeedTestModel(toolAvailable: false, history: Array(repeating: result, count: 10))
        missing.start()
        fits(missing, "error with history")

        // The real window sizes itself to the content instead of leaving empty space.
        let panel = SpeedTestPanel()
        // The window adopts the content's size asynchronously.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        panel.window!.contentView!.layoutSubtreeIfNeeded()
        let natural = NSHostingController(rootView: SpeedTestContent(model: panel.model)).sizeThatFits(in: CGSize(width: width, height: 100_000))
        XCTAssertEqual(panel.window!.contentLayoutRect.height, natural.height, accuracy: 30)
    }

    func testKeyboardLockFits() {
        let state = KeyboardLockState()
        state.remaining = 120
        XCTAssertLessThanOrEqual(size(KeyboardLockView(state: state, unlock: {}), width: 330).width, 330)
    }

    func testBlackoutToolbarFitsItsMinimumWidth() async throws {
        // A three-page PDF shows the full toolbar (page arrows and counter).
        let pdf = PDFDocument()
        for _ in 0..<3 { pdf.insert(PDFPage(), at: pdf.pageCount) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-layout-\(UUID().uuidString).pdf")
        XCTAssertTrue(pdf.write(to: url))
        defer { try? FileManager.default.removeItem(at: url) }

        let panel = BlackoutPanel()
        panel.model.load({ try RedactionDocument(url: url) }, source: url)
        for _ in 0..<50 where panel.model.image == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(panel.model.image)
        // Let SwiftUI swap in the loaded layout and update the window.
        try await Task.sleep(nanoseconds: 200_000_000)
        panel.window!.contentView!.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.window!.contentMinSize.width, BlackoutPanel.loadedMinimumSize.width, accuracy: 1)
        let minimum = BlackoutPanel.loadedMinimumSize.width
        // The toolbar's own natural width (no truncation) must fit the minimum window width.
        let toolbar = size(BlackoutView(model: panel.model), width: 10_000)
        XCTAssertLessThanOrEqual(size(BlackoutView(model: panel.model).fixedSize(horizontal: true, vertical: false), width: minimum).width, minimum, "toolbar needs \(toolbar.width)pt")
    }
}
