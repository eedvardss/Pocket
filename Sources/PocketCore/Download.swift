import Foundation

public enum DownloadKind: String, Codable, CaseIterable, Sendable {
    case video = "Video"
    /// Images from X/Instagram posts, or the thumbnail of a YouTube video.
    case pictures = "Pictures"
}

public enum VideoQuality: String, Codable, CaseIterable, Sendable {
    case best = "Best"
    case p2160 = "2160p"
    case p1440 = "1440p"
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"
}

/// The JSON sent to the bundled download.py on stdin.
public struct DownloadRequest: Codable, Equatable {
    public var url: String
    public var directory: String
    public var kind: DownloadKind
    public var quality: VideoQuality
    public var ffmpeg: String?
    public var node: String?

    public init(url: String, directory: String, kind: DownloadKind, quality: VideoQuality, ffmpeg: String?, node: String?) {
        self.url = url
        self.directory = directory
        self.kind = kind
        self.quality = quality
        self.ffmpeg = ffmpeg
        self.node = node
    }

    public static let supportedHosts = ["youtube.com", "youtu.be", "twitter.com", "x.com", "instagram.com"]

    /// Trims the pasted text and checks it's a link Pocket knows how to download.
    public static func validatedLink(_ text: String) throws -> String {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              supportedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { throw PocketError("Paste a YouTube, X, or Instagram link.") }
        return link
    }
}

/// The JSON download.py prints on stdout.
public struct DownloadResponse: Codable, Equatable {
    public var path: String?
    public var error: String?
}

/// A progress report download.py writes to stderr while it works: `POCKET {"title": …, "fraction": …}`.
public struct DownloadProgress: Codable, Equatable, Sendable {
    /// The video's title, once known.
    public var title: String?
    /// 0…1, or nil when the size isn't known (then show it as indeterminate, never a made-up number).
    public var fraction: Double?

    public init(title: String? = nil, fraction: Double? = nil) {
        self.title = title
        self.fraction = fraction
    }

    public static let marker = "POCKET "

    /// The report on one line of output, or nil for any other line.
    public static func parse(_ line: some StringProtocol) -> DownloadProgress? {
        guard line.hasPrefix(marker) else { return nil }
        let json = line.dropFirst(marker.count)
        guard var progress = try? JSONDecoder().decode(DownloadProgress.self, from: Data(json.utf8)) else { return nil }
        progress.fraction = progress.fraction.map { min(1, max(0, $0)) }
        if progress.title?.trimmingCharacters(in: .whitespaces).isEmpty == true { progress.title = nil }
        return progress
    }

    /// A readable title from a file yt-dlp saved: "Title [id] [1080p].mp4" → "Title".
    public static func title(fromFileName name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let trimmed = base.replacingOccurrences(of: #"(\s*\[[^\]]*\])+$"#, with: "", options: .regularExpression)
        return trimmed.isEmpty ? base : trimmed
    }
}
