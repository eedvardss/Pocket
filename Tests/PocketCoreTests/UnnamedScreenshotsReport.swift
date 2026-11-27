import Foundation
import XCTest
@testable import PocketCore

/// Read-only: runs the real Spotlight query over the home folder and writes counts per folder (folder
/// names only, nothing about the files) to POCKET_UNNAMED_REPORT. Never opens, renames or moves anything.
@MainActor
final class UnnamedScreenshotsReport: XCTestCase {
    func testReportCountsPerFolder() async throws {
        guard let out = ProcessInfo.processInfo.environment["POCKET_UNNAMED_REPORT"] else { throw XCTSkip("set POCKET_UNNAMED_REPORT") }
        let finder = UnnamedScreenshotFinder()
        var done = false
        finder.changed = { _ in done = true }
        finder.start()
        for _ in 0..<600 where !done { try await Task.sleep(for: .milliseconds(100)) }
        finder.stop()
        let folders = UnnamedScreenshots.folders(finder.files)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var lines = ["total \(finder.files.count) in \(folders.count) folders"]
        for folder in folders {
            // Depth and the last two folder names are enough to recognise it.
            let parts = folder.url.path.replacingOccurrences(of: home, with: "~").split(separator: "/")
            let label = parts.suffix(2).joined(separator: "/")
            let markers = folder.files.filter { ScreenshotFolder.hasScreenCaptureMarker($0) }.count
            lines.append("\(folder.count)\t\(folder.checkedByDefault ? "checked" : "UNCHECKED")\tmarked:\(markers)\t…/\(label)")
        }
        try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}
