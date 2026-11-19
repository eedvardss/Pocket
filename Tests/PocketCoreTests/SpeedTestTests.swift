import Foundation
import XCTest
@testable import PocketCore

final class SpeedTestTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-speed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let json = """
    {"base_rtt": 31.4, "dl_throughput": 239023248, "ul_throughput": 59881908, "responsiveness": 478.98,
     "dl_bytes_transferred": 257588291, "ul_bytes_transferred": 55115775, "interface_name": "en0",
     "test_endpoint": "edge.example.aaplimg.com", "other": {"interface-type": {"wifi": 190}}}
    """

    private static let summary = "==== SUMMARY ====\r\nUplink capacity: 59.882 Mbps\r\nDownlink capacity: 239.023 Mbps\r\nResponsiveness: Medium (125.3 milliseconds | 478 RPM)\r\nIdle Latency: 31.4 milliseconds | 1911 RPM\r\n"

    func testParsesProgressLines() {
        // Lines as networkQuality prints them (the terminal escape codes are part of the line).
        let early = SpeedTest.parseProgress("\u{1b}[2KDownlink: 30.501 Mbps, 0 RPM - Uplink: 0.000 Mbps, 0 RPM")
        XCTAssertEqual(early, SpeedTest.Progress(downloadMbps: 30.501, uploadMbps: 0, responsivenessRPM: nil), "0 RPM means not measured yet")
        let later = SpeedTest.parseProgress("Downlink: 189.247 Mbps, 542 RPM - Uplink: 50.105 Mbps, 542 RPM", into: early!)
        XCTAssertEqual(later, SpeedTest.Progress(downloadMbps: 189.247, uploadMbps: 50.105, responsivenessRPM: 542))
        // Sequential tests print one direction at a time; the other keeps its last value.
        let uplinkOnly = SpeedTest.parseProgress("Uplink: 61.0 Mbps, 600 RPM", into: later!)
        XCTAssertEqual(uplinkOnly?.downloadMbps, 189.247)
        XCTAssertEqual(uplinkOnly?.uploadMbps, 61.0)
        XCTAssertNil(SpeedTest.parseProgress("==== SUMMARY ===="))
    }

    func testBuildsTheResult() throws {
        let result = try SpeedTest.result(from: Data(Self.json.utf8), mode: .parallel, summary: Self.summary)
        XCTAssertEqual(result.downloadMbps ?? 0, 239.023, accuracy: 0.001)
        XCTAssertEqual(result.uploadMbps ?? 0, 59.882, accuracy: 0.001)
        XCTAssertEqual(result.responsivenessRPM ?? 0, 478.98, accuracy: 0.01)
        XCTAssertEqual(result.rating, "Medium")
        XCTAssertEqual(result.idleLatencyMs ?? 0, 31.4, accuracy: 0.01)
        XCTAssertEqual(result.interfaceType, "wifi")
        XCTAssertEqual(result.bytesTransferred, 257588291 + 55115775)
        XCTAssertFalse(result.verdict.isEmpty)

        let downloadOnly = try SpeedTest.result(from: Data(Self.json.utf8), mode: .downloadOnly, summary: "")
        XCTAssertNil(downloadOnly.uploadMbps, "a skipped direction isn't reported")
        XCTAssertNil(downloadOnly.rating)
    }

    /// A stand-in for networkQuality: prints progress like the real tool, then writes the JSON.
    private func fakeTool(sleepSeconds: Double = 0.15, writesResult: Bool = true) throws -> URL {
        let script = folder.appendingPathComponent("networkQuality")
        let progress = [
            "Downlink: 0.000 Mbps, 0 RPM - Uplink: 0.000 Mbps, 0 RPM",
            "Downlink: 120.500 Mbps, 0 RPM - Uplink: 40.250 Mbps, 0 RPM",
            "Downlink: 150.000 Mbps, 600 RPM - Uplink: 45.000 Mbps, 600 RPM",
        ].map { "printf '\\r\\033[2K\($0)'\nsleep \(sleepSeconds)" }.joined(separator: "\n")
        let write = writesResult ? "cat > \"$out\" <<'JSON'\n\(Self.json)\nJSON" : ""
        try """
        #!/bin/sh
        out="${1#-c}"
        echo "$@" > "$(dirname "$0")/arguments"
        \(progress)
        \(write)
        printf '\\r\\033[2K==== SUMMARY ====\\r\\nResponsiveness: High (40.0 milliseconds | 1500 RPM)\\r\\n'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    func testRunStreamsLiveProgressFromAPseudoTerminal() async throws {
        let test = SpeedTest(executable: try fakeTool())
        let seen = Locked<[SpeedTest.Progress]>([])
        let result = try await test.run(mode: .sequential, maxSeconds: 12) { progress in seen.mutate { $0.append(progress) } }

        let updates = seen.value
        XCTAssertGreaterThanOrEqual(updates.count, 2, "progress arrives while the test runs")
        XCTAssertEqual(updates.last?.downloadMbps, 150)
        XCTAssertEqual(updates.last?.responsivenessRPM, 600)
        XCTAssertEqual(result.rating, "High", "Apple's rating is read from the summary")
        XCTAssertEqual(result.downloadMbps ?? 0, 239.023, accuracy: 0.001, "final figures come from the JSON")

        let arguments = try String(contentsOf: folder.appendingPathComponent("arguments"), encoding: .utf8)
        XCTAssertTrue(arguments.contains(" -s"), "sequential mode passes -s")
        XCTAssertTrue(arguments.contains("-M 12"))
    }

    func testCancelStopsTheTest() async throws {
        let test = SpeedTest(executable: try fakeTool(sleepSeconds: 5))
        Task {
            try await Task.sleep(nanoseconds: 300_000_000)
            test.cancel()
        }
        let started = Date()
        do {
            _ = try await test.run(mode: .parallel) { _ in }
            XCTFail("expected cancellation")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        }
    }

    func testMissingResultIsAReadableError() async throws {
        let test = SpeedTest(executable: try fakeTool(sleepSeconds: 0, writesResult: false))
        do {
            _ = try await test.run(mode: .parallel) { _ in }
            XCTFail("expected an error")
        } catch let error as PocketError {
            XCTAssertFalse(error.message.isEmpty)
        }
    }
}

/// A tiny thread-safe box for collecting callbacks in tests.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}
