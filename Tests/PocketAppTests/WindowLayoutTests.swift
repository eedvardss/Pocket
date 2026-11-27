import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// The canvas windows (Sketch, Blackout) keep room for their toolbars. Spotlight windows size themselves.
@MainActor
final class WindowLayoutTests: XCTestCase {
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 100_000))
    }

    func testSketchWindowKeepsItsMinimumSize() async throws {
        let panel = SketchPanel()
        try await Task.sleep(nanoseconds: 200_000_000)
        panel.window!.contentView!.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(panel.window!.contentMinSize.width, 640)
        XCTAssertGreaterThanOrEqual(panel.window!.contentMinSize.height, 420)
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
        XCTAssertFalse(panel.window!.isVisible, "loading a document never shows a window nobody asked for")
        SpotlightRendering.assertNothingOnScreen()
    }
}
