import Foundation

/// An error whose message is shown to the user as-is.
public struct PocketError: LocalizedError, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public enum FileNaming {
    /// Returns `url` if nothing exists there, otherwise "name 2.ext", "name 3.ext", …
    public static func unique(_ url: URL) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !manager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    /// Strips any directory components so a name from untrusted input can't escape its folder.
    public static func safeName(_ name: String, fallback: String = "converted") -> String {
        // NSString, not URL: URL(fileURLWithPath:) would resolve ".." against the working directory.
        let last = (name as NSString).lastPathComponent
        let cleaned = last.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." || cleaned == "/" { return fallback }
        return cleaned
    }
}

/// Finds command-line tools without hardcoding one machine's layout.
public enum Tools {
    static let searchFolders = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        NSHomeDirectory() + "/.local/bin",
        "/usr/bin",
    ]

    public static func find(_ name: String, extraFolders: [String] = []) -> URL? {
        let pathFolders = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        for folder in extraFolders + searchFolders + pathFolders {
            let candidate = URL(fileURLWithPath: folder).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    public static var ffmpeg: URL? { find("ffmpeg") }
    public static var node: URL? { find("node") }

    /// The first python3 that is at least 3.10, which the bundled yt-dlp requires.
    public static func python() -> URL? {
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.isExecutableFile(atPath: $0.path) }
        for candidate in candidates {
            let result = try? Subprocess.run(
                candidate,
                ["-c", "import sys; print(sys.version_info >= (3, 10))"]
            )
            if result?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "True" {
                return candidate
            }
        }
        return nil
    }
}

public enum Subprocess {
    public struct Output {
        public let status: Int32
        public let stdout: String
        public let stderr: String
    }

    /// Runs a program to completion. Stdout and stderr are drained concurrently,
    /// so a chatty process can never block on a full pipe.
    @discardableResult
    public static func run(
        _ executable: URL,
        _ arguments: [String],
        input: Data? = nil,
        environment: [String: String]? = nil
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = input == nil ? FileHandle.nullDevice : stdinPipe

        try process.run()

        var stderrData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if let input {
            stdinPipe.fileHandleForWriting.write(input)
            try? stdinPipe.fileHandleForWriting.close()
        }
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }
}
