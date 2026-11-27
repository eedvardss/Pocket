import AppKit
import XCTest
@testable import PocketCore

/// Re-names a folder of screenshots with the current pipeline and prints only file names and timings
/// (never their text). Runs only when POCKET_REGRESSION_DIR is set; POCKET_REGRESSION_APPS maps
/// "file name=App" pairs separated by "|" for the app each was taken in.
final class ScreenshotRegressionReport: XCTestCase {
    func testRegressionReport() async throws {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_REGRESSION_DIR"] else { throw XCTSkip("set POCKET_REGRESSION_DIR") }
        var apps: [String: String] = [:]
        for pair in (ProcessInfo.processInfo.environment["POCKET_REGRESSION_APPS"] ?? "").split(separator: "|") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { apps[parts[0]] = parts[1] }
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".png") && !$0.hasPrefix("Screenshot ") }.sorted()
        var samples: [(String, Data, String?)] = files.map { file in
            (file, (try? Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(file))) ?? Data(), apps[file])
        }
        // The synthetic set, as clipboard screenshots taken in the app named in their title bar.
        for (number, sample) in ScreenshotNamingReport.samples.enumerated() {
            samples.append(("synthetic \(number + 1)", SyntheticScreenshot.png(title: sample.0, lines: sample.1), sample.0))
        }
        for (kind, data) in WordlessScreenshot.all { samples.append(("synthetic \(kind)", data, "Preview")) }

        var rows = ["| screenshot | app at capture | new name | source | time (OCR + naming) |", "|---|---|---|---|---|"]
        var times: [Double] = []
        for (label, png, app) in samples {
            let start = Date()
            let naming = await ClipboardScreenshotNamer.name(png: png, context: .init(app: app), useModel: true)
            let took = Date().timeIntervalSince(start)
            times.append(took)
            rows.append(String(format: "| %@ | %@ | %@ | %@ | %.2f s |", label, app ?? "–", naming.name, naming.source.rawValue, took))
        }
        let sorted = times.dropFirst().sorted()
        rows.append(String(format: "\nMedian %.2f s, fastest %.2f s, slowest %.2f s (first run left out: model warm-up %.2f s)",
                           sorted[sorted.count / 2], sorted.first ?? 0, sorted.last ?? 0, times.first ?? 0))
        ScreenshotReading.thumbnailSide = 512
        let text = rows.joined(separator: "\n")
        print("REGRESSION\n" + text)
        if let out = ProcessInfo.processInfo.environment["POCKET_REGRESSION_OUT"] { try text.write(toFile: out, atomically: true, encoding: .utf8) }
    }
}
