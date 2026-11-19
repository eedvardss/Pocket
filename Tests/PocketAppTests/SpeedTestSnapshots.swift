import AppKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// Renders the Speed Test window in its main states. Set POCKET_RENDER_OUT to save PNGs.
@MainActor
final class SpeedTestSnapshots: XCTestCase {
    private func render(_ model: SpeedTestModel, _ name: String, dark: Bool) throws {
        let view = SpeedTestView(model: model)
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(dark ? Color(white: 0.12) : Color(white: 0.96))
        let size = NSHostingView(rootView: view).fittingSize
        XCTAssertGreaterThan(size.height, 200)
        guard let folder = ProcessInfo.processInfo.environment["POCKET_RENDER_OUT"] else { return }
        // SwiftUI's own renderer draws gradients and blur faithfully (materials excepted).
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("speed-\(name)-\(dark ? "dark" : "light").png"))
    }

    func testStates() throws {
        let result = SpeedTest.Result(date: Date(), mode: .parallel, downloadMbps: 239.02, uploadMbps: 59.88, responsivenessRPM: 479,
                                      rating: "Medium", idleLatencyMs: 31.4, interfaceType: "wifi", interfaceName: "en0",
                                      server: "edge.aaplimg.com", bytesTransferred: 312_700_000)
        for dark in [false, true] {
            try render(SpeedTestModel(toolAvailable: true, history: []), "empty", dark: dark)
            try render(SpeedTestModel(toolAvailable: true, history: [result, result]), "result", dark: dark)
            let running = SpeedTestModel(toolAvailable: true, history: [])
            running.preview(progress: SpeedTest.Progress(downloadMbps: 96.4, uploadMbps: 31.2, responsivenessRPM: 540))
            try render(running, "running", dark: dark)
        }
    }
}
