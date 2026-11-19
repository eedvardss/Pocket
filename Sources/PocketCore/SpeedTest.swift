import Darwin
import Foundation

/// Runs macOS's built-in `networkQuality` (Apple's own servers, no account or third
/// party) and reports live progress and the final measurements.
///
/// The tool only prints live progress to a terminal, so it runs in a pseudo-terminal;
/// the final numbers come from its JSON output file.
public final class SpeedTest: @unchecked Sendable {
    public enum Mode: String, CaseIterable, Codable, Sendable {
        /// Download and upload at the same time (Apple's default; also measures responsiveness under load).
        case parallel
        /// One direction at a time: each figure is the link's full capacity.
        case sequential
        case downloadOnly
        case uploadOnly

        var arguments: [String] {
            switch self {
            case .parallel: []
            case .sequential: ["-s"]
            case .downloadOnly: ["-u"]
            case .uploadOnly: ["-d"]
            }
        }
    }

    /// Live figures while the test runs. Values are nil until measured.
    public struct Progress: Equatable, Sendable {
        public var downloadMbps: Double?
        public var uploadMbps: Double?
        public var responsivenessRPM: Int?

        public init(downloadMbps: Double? = nil, uploadMbps: Double? = nil, responsivenessRPM: Int? = nil) {
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.responsivenessRPM = responsivenessRPM
        }
    }

    public struct Result: Codable, Equatable, Sendable {
        public var date: Date
        public var mode: Mode
        public var downloadMbps: Double?
        public var uploadMbps: Double?
        /// Round trips per minute under load: higher is better.
        public var responsivenessRPM: Double?
        /// Apple's rating of the responsiveness: "Low", "Medium" or "High".
        public var rating: String?
        /// Latency with the line idle, in milliseconds.
        public var idleLatencyMs: Double?
        public var interfaceType: String?
        public var interfaceName: String?
        public var server: String?
        public var bytesTransferred: Int64

        public init(date: Date, mode: Mode, downloadMbps: Double?, uploadMbps: Double?, responsivenessRPM: Double?, rating: String?,
                    idleLatencyMs: Double?, interfaceType: String?, interfaceName: String?, server: String?, bytesTransferred: Int64) {
            self.date = date
            self.mode = mode
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.responsivenessRPM = responsivenessRPM
            self.rating = rating
            self.idleLatencyMs = idleLatencyMs
            self.interfaceType = interfaceType
            self.interfaceName = interfaceName
            self.server = server
            self.bytesTransferred = bytesTransferred
        }
    }

    public static let defaultExecutable = URL(fileURLWithPath: "/usr/bin/networkQuality")

    private let executable: URL
    private var process: Process?
    private let lock = NSLock()

    public init(executable: URL = SpeedTest.defaultExecutable) {
        self.executable = executable
    }

    public static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: defaultExecutable.path)
    }

    /// Stops a running test; `run` then throws `CancellationError`.
    public func cancel() {
        lock.withLock { process }?.terminate()
    }

    private func setRunning(_ running: Process?) {
        lock.withLock { process = running }
    }

    /// Runs one test. `progress` is called on a background queue as figures update.
    public func run(mode: Mode, maxSeconds: Int? = nil, progress: @escaping @Sendable (Progress) -> Void) async throws -> Result {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-speedtest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let jsonURL = folder.appendingPathComponent("result.json")

        var arguments = ["-c" + jsonURL.path] + mode.arguments
        if let maxSeconds { arguments += ["-M", String(maxSeconds)] }

        // A pseudo-terminal, so networkQuality prints its live progress.
        var primary: Int32 = 0, secondary: Int32 = 0
        guard openpty(&primary, &secondary, nil, nil, nil) == 0 else {
            throw PocketError("Couldn’t start the speed test.")
        }
        let output = FileHandle(fileDescriptor: primary, closeOnDealloc: true)
        let terminal = FileHandle(fileDescriptor: secondary, closeOnDealloc: true)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = terminal
        process.standardError = terminal

        let transcript = Transcript(progress: progress)
        output.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                transcript.append(data)
            }
        }

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            self.setRunning(process)
            // The child has its own copy; closing ours lets reads end when it exits.
            try? terminal.close()
        }
        setRunning(nil)
        // Let the last output arrive.
        try? await Task.sleep(nanoseconds: 100_000_000)
        output.readabilityHandler = nil

        if process.terminationReason == .uncaughtSignal {
            throw CancellationError()
        }
        guard let data = try? Data(contentsOf: jsonURL) else {
            let detail = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PocketError(status == 0 || detail.isEmpty
                ? "The speed test didn’t return a result. Check that you’re online."
                : String(detail.suffix(400)))
        }
        return try Self.result(from: data, mode: mode, summary: transcript.text)
    }

    // MARK: Parsing

    private static let downlink = try! NSRegularExpression(pattern: #"Downlink:\s*([0-9.]+)\s*Mbps(?:,\s*([0-9]+)\s*RPM)?"#)
    private static let uplink = try! NSRegularExpression(pattern: #"Uplink:\s*([0-9.]+)\s*Mbps(?:,\s*([0-9]+)\s*RPM)?"#)
    private static let rating = try! NSRegularExpression(pattern: #"Responsiveness:\s*([A-Za-z]+)"#)

    /// Reads one progress line such as "Downlink: 123.4 Mbps, 568 RPM - Uplink: 50.1 Mbps, 568 RPM".
    public static func parseProgress(_ line: String, into current: Progress = Progress()) -> Progress? {
        var progress = current
        var matched = false
        let range = NSRange(line.startIndex..., in: line)
        if let m = downlink.firstMatch(in: line, range: range) {
            matched = true
            progress.downloadMbps = Double(line[Range(m.range(at: 1), in: line)!])
            if let r = Range(m.range(at: 2), in: line), let rpm = Int(line[r]), rpm > 0 { progress.responsivenessRPM = rpm }
        }
        if let m = uplink.firstMatch(in: line, range: range) {
            matched = true
            progress.uploadMbps = Double(line[Range(m.range(at: 1), in: line)!])
            if let r = Range(m.range(at: 2), in: line), let rpm = Int(line[r]), rpm > 0 { progress.responsivenessRPM = rpm }
        }
        return matched ? progress : nil
    }

    /// Builds the result from networkQuality's JSON, plus Apple's rating from its summary text.
    public static func result(from json: Data, mode: Mode, summary: String, date: Date = Date()) throws -> Result {
        guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw PocketError("The speed test returned something unreadable.")
        }
        func number(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        let other = object["other"] as? [String: Any]
        let interfaceType = (other?["interface-type"] as? [String: Any])?.keys.first
        var rating: String?
        let range = NSRange(summary.startIndex..., in: summary)
        if let m = Self.rating.firstMatch(in: summary, range: range), let r = Range(m.range(at: 1), in: summary) {
            rating = String(summary[r])
        }
        return Result(
            date: date,
            mode: mode,
            downloadMbps: mode == .uploadOnly ? nil : number("dl_throughput").map { $0 / 1_000_000 },
            uploadMbps: mode == .downloadOnly ? nil : number("ul_throughput").map { $0 / 1_000_000 },
            responsivenessRPM: number("responsiveness"),
            rating: rating,
            idleLatencyMs: number("base_rtt"),
            interfaceType: interfaceType,
            interfaceName: object["interface_name"] as? String,
            server: object["test_endpoint"] as? String,
            bytesTransferred: Int64((number("dl_bytes_transferred") ?? 0) + (number("ul_bytes_transferred") ?? 0))
        )
    }

    /// Collects terminal output, splitting on carriage returns (progress redraws its line).
    private final class Transcript: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = ""
        private var all = ""
        private var current = Progress()
        private let progress: @Sendable (Progress) -> Void

        init(progress: @escaping @Sendable (Progress) -> Void) {
            self.progress = progress
        }

        var text: String {
            lock.lock(); defer { lock.unlock() }
            return all
        }

        func append(_ data: Data) {
            lock.lock()
            let chunk = String(decoding: data, as: UTF8.self)
            all += chunk
            buffer += chunk
            var updates: [Progress] = []
            while let index = buffer.firstIndex(where: { $0 == "\r" || $0 == "\n" }) {
                let line = String(buffer[..<index])
                buffer.removeSubrange(...index)
                if let parsed = SpeedTest.parseProgress(line, into: current), parsed != current {
                    current = parsed
                    updates.append(parsed)
                }
            }
            lock.unlock()
            updates.forEach(progress)
        }
    }
}

public extension SpeedTest.Result {
    /// A plain-language summary of what the connection is good for.
    var verdict: String {
        var parts: [String] = []
        if let down = downloadMbps {
            parts.append(down >= 100 ? "Fast enough for several 4K streams and big downloads"
                : down >= 25 ? "Fine for 4K streaming"
                : down >= 8 ? "Fine for HD streaming"
                : "Slow for streaming video")
        }
        if let up = uploadMbps {
            parts.append(up >= 10 ? "great for video calls and uploads" : up >= 3 ? "fine for video calls" : "uploads and video calls may struggle")
        }
        if rating?.lowercased() == "low" {
            parts.append("but the connection lags under load, so calls and games may stutter")
        }
        guard !parts.isEmpty else { return "" }
        return parts.joined(separator: "; ") + "."
    }
}
