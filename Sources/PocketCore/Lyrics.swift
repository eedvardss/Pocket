// LRC timing and binary-search logic adapted from EurFelux/Lyrisland (GPL-3.0).
// See Licenses/Lyrisland-GPL-3.0.txt and LYRICS-REVIEW.md.
import Foundation

public struct LyricLine: Equatable, Sendable {
    public let time: Double
    public let text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

public enum LRC {
    private static let timestamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]"#)
    private static let offsetTag = try! NSRegularExpression(pattern: #"(?i)\[offset:([+-]?\d+)\]"#)

    /// Parses synced lyrics. Lines with several timestamps are repeated; the
    /// optional [offset:ms] tag shifts every line. Output is sorted by time.
    public static func parse(_ raw: String) -> [LyricLine] {
        var offset = 0.0
        if let match = offsetTag.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let range = Range(match.range(at: 1), in: raw) {
            offset = (Double(raw[range]) ?? 0) / 1000
        }

        var lines = [LyricLine]()
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            let matches = timestamp.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last, let end = Range(last.range, in: line)?.upperBound else { continue }
            let text = String(line[end...]).trimmingCharacters(in: .whitespaces)

            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2))) ?? 0
                guard seconds < 60 else { continue }
                var fraction = 0.0
                if match.range(at: 3).location != NSNotFound {
                    let digits = ns.substring(with: match.range(at: 3))
                    fraction = (Double(digits) ?? 0) / pow(10, Double(digits.count))
                }
                lines.append(LyricLine(time: max(0, minutes * 60 + seconds + fraction + offset), text: text))
            }
        }
        // Stable sort: lines sharing a timestamp keep their original order.
        return lines.enumerated()
            .sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }
            .map(\.element)
    }

    /// Index of the line playing at `position` seconds, or nil before the first line.
    public static func index(_ lines: [LyricLine], at position: Double) -> Int? {
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= position { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }
}

public struct SpotifyTrack: Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public let position: Double
    public let playing: Bool

    public init(id: String, title: String, artist: String, album: String, duration: Double, position: Double, playing: Bool) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.playing = playing
    }
}

/// One result from the LRCLIB API.
public struct LyricsResult: Decodable, Equatable, Sendable {
    public let trackName: String?
    public let artistName: String?
    public let duration: Double?
    public let instrumental: Bool?
    public let syncedLyrics: String?

    public init(trackName: String?, artistName: String?, duration: Double?, instrumental: Bool?, syncedLyrics: String?) {
        self.trackName = trackName
        self.artistName = artistName
        self.duration = duration
        self.instrumental = instrumental
        self.syncedLyrics = syncedLyrics
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Same title and artist (ignoring case, accents and punctuation) and length within 3 seconds.
    public func matches(_ track: SpotifyTrack) -> Bool {
        guard let trackName, let artistName, let duration else { return false }
        return Self.normalized(trackName) == Self.normalized(track.title)
            && Self.normalized(artistName) == Self.normalized(track.artist)
            && abs(duration - track.duration) <= 3
    }
}

/// Fetches synced lyrics from LRCLIB. Redirects are refused, so this only ever
/// talks to lrclib.net, and nothing is cached or stored on disk.
public final class LyricsClient: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() {}

    public lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    /// Tries an exact lookup first, then a search, and returns the closest matching result.
    public func fetch(_ track: SpotifyTrack) async throws -> LyricsResult? {
        for endpoint in ["get", "search"] {
            var components = URLComponents(string: "https://lrclib.net/api/" + endpoint)!
            components.queryItems = [
                URLQueryItem(name: "track_name", value: track.title),
                URLQueryItem(name: "artist_name", value: track.artist),
            ]
            if endpoint == "get" {
                components.queryItems! += [
                    URLQueryItem(name: "album_name", value: track.album),
                    URLQueryItem(name: "duration", value: String(Int(track.duration))),
                ]
            }
            var request = URLRequest(url: components.url!)
            request.setValue("Pocket/0.2 (local lyrics utility)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 404 { continue }
            guard http.statusCode == 200, data.count < 2_000_000 else { throw URLError(.badServerResponse) }

            let decoder = JSONDecoder()
            let candidates = endpoint == "get"
                ? [try decoder.decode(LyricsResult.self, from: data)]
                : try decoder.decode([LyricsResult].self, from: data)
            let best = candidates
                .filter { $0.matches(track) && ($0.instrumental == true || $0.syncedLyrics != nil) }
                .min { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
            if let best { return best }
        }
        return nil
    }
}
