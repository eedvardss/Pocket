import Foundation
import PocketCore

/// Runs the bundled download.py (yt-dlp / gallery-dl) with a typed request.
enum Downloader {
    /// Looked up once: probing Python versions costs a process launch each.
    private static let python = Tools.python()

    static func run(_ request: DownloadRequest) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try runSync(request)
        }.value
    }

    private static func runSync(_ request: DownloadRequest) throws -> URL {
        guard let python else {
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

        let output = try Subprocess.run(
            python,
            [resources.appendingPathComponent("download.py").path],
            input: try JSONEncoder().encode(request),
            environment: environment
        )
        let response = try? JSONDecoder().decode(DownloadResponse.self, from: Data(output.stdout.utf8))
        if let error = response?.error {
            throw PocketError(error)
        }
        guard output.status == 0, let path = response?.path else {
            let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PocketError(detail.isEmpty ? "The download didn’t finish." : String(detail.suffix(1500)))
        }
        return URL(fileURLWithPath: path)
    }
}
