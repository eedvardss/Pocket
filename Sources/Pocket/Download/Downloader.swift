import Foundation
import PocketCore

/// Runs the bundled download.py (yt-dlp / gallery-dl) with a typed request, reporting progress as it goes.
/// Cancelling stops the tool, which removes its unfinished pieces.
final class DownloadJob: @unchecked Sendable {
    /// Looked up once: probing Python versions costs a process launch each.
    private static let python = Tools.python()
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }

    func run(_ request: DownloadRequest, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try self.runSync(request, progress: progress)
        }.value
    }

    private func runSync(_ request: DownloadRequest, progress: @escaping @Sendable (DownloadProgress) -> Void) throws -> URL {
        guard let python = Self.python else {
            throw PocketError("Downloading needs Python 3.10 or newer. Install it with: brew install python")
        }
        guard let resources = Bundle.main.resourceURL else {
            throw PocketError("Pocket’s resources are missing.")
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONPATH"] = resources.appendingPathComponent("python").path
        environment["PYTHONNOUSERSITE"] = "1"
        // Writing .pyc files into the signed app bundle would invalidate its signature.
        environment["PYTHONDONTWRITEBYTECODE"] = "1"

        let process = Process()
        process.executableURL = python
        process.arguments = [resources.appendingPathComponent("download.py").path]
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let lines = LineSplitter { line in
            if let report = DownloadProgress.parse(line) { progress(report) }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { lines.append(data) }
        }

        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
            self.process = process
        }
        stdin.fileHandleForWriting.write(try JSONEncoder().encode(request))
        try? stdin.fileHandleForWriting.close()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        stderr.fileHandleForReading.readabilityHandler = nil
        lines.append(stderr.fileHandleForReading.readDataToEndOfFile())
        lines.finish()

        if lock.withLock({ cancelled }) { throw CancellationError() }
        let response = try? JSONDecoder().decode(DownloadResponse.self, from: Data(output.utf8))
        if let error = response?.error {
            throw PocketError(error)
        }
        guard process.terminationStatus == 0, let path = response?.path else {
            let detail = lines.other.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PocketError(detail.isEmpty ? "The download didn’t finish." : String(detail.suffix(1500)))
        }
        return URL(fileURLWithPath: path)
    }
}

/// Splits a stream into lines, handing each to `line` and keeping the rest of the text for error messages.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private(set) var other = ""
    private let line: (String) -> Void

    init(_ line: @escaping (String) -> Void) { self.line = line }

    func append(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                emit(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
    }

    func finish() {
        lock.withLock {
            if !buffer.isEmpty { emit(buffer) }
            buffer.removeAll()
        }
    }

    private func emit(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix(DownloadProgress.marker) { line(text) } else { other += text + "\n" }
    }
}
