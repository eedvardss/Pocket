import Cocoa
import PocketCore
import SwiftUI

final class LyricsState: ObservableObject {
    enum Mode: Int, CaseIterable {
        case compact, expanded, full

        var size: NSSize {
            switch self {
            case .compact: NSSize(width: 380, height: 54)
            case .expanded: NSSize(width: 474, height: 164)
            case .full: NSSize(width: 564, height: 364)
            }
        }

        var next: Mode { Mode(rawValue: (rawValue + 1) % Mode.allCases.count)! }
    }

    @Published var mode = Mode.compact
    @Published var artwork: NSImage?
    @Published var lines: [LyricLine] = []
    @Published var currentIndex: Int?
    @Published var title = "Spotify Lyrics"
    @Published var artist = ""
    @Published var current = "Play a song in Spotify"
    @Published var next = ""
    @Published var playing = false
    @Published var hasTrack = false
    /// Manual timing correction in seconds, set from the context menu.
    @Published var offset = 0.0
}

/// The floating lyrics overlay. Polls Spotify once a second over AppleScript and
/// fetches synced lyrics from LRCLIB. Closing the overlay stops all polling.
@MainActor
final class LyricsController: NSObject {
    let state = LyricsState()

    private var panel: NSPanel?
    private var pollTimer: Timer?
    private var lineTimer: Timer?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var active = false
    private var polling = false
    /// Bumped on every start/stop so late replies from an old session are ignored.
    private var generation = 0
    private var track: SpotifyTrack?
    private var lines: [LyricLine] = []
    /// When `track.position` was read, for interpolating between polls.
    private var anchor = ProcessInfo.processInfo.systemUptime
    private var cache: [String: LyricsResult] = [:]
    private var fetchedID: String?
    private let client = LyricsClient()
    private let spotifyQueue = DispatchQueue(label: "Pocket.spotify")

    nonisolated private static let spotifyID = "com.spotify.client"

    var isActive: Bool { active }

    func toggle() {
        active ? stop() : start()
    }

    func start() {
        guard !active else {
            panel?.orderFrontRegardless()
            return
        }
        active = true
        generation += 1

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 150), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.contentView = host(LyricsIslandView(
            state: state,
            control: { [weak self] in self?.control($0) },
            resize: { [weak self] in self?.resize() },
            close: { [weak self] in self?.stop() }
        ), enforceMinimumSize: false)
        self.panel = panel
        state.mode = .compact
        resize()
        panel.orderFrontRegardless()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        lineTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLine() }
        }
        poll()
    }

    /// Pins the overlay to the top centre of the screen at the current mode's size.
    func resize() {
        guard let panel else { return }
        let size = state.mode.size
        let screen = panel.screen ?? NSScreen.main
        let top = screen?.visibleFrame.maxY ?? panel.frame.maxY
        let center = screen?.visibleFrame.midX ?? panel.frame.midX
        panel.setFrame(NSRect(x: center - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true, animate: true)
    }

    func stop() {
        active = false
        generation += 1
        pollTimer?.invalidate()
        lineTimer?.invalidate()
        pollTimer = nil
        lineTimer = nil
        lyricsTask?.cancel()
        artworkTask?.cancel()
        lyricsTask = nil
        artworkTask = nil
        fetchedID = nil
        track = nil
        lines = []
        panel?.orderOut(nil)
        panel = nil
    }

    enum Command: String {
        case playPause = "playpause"
        case previous = "previous track"
        case next = "next track"
    }

    func control(_ command: Command) {
        spotifyQueue.async {
            let source = """
            if application id "\(Self.spotifyID)" is running then
                tell application id "\(Self.spotifyID)" to \(command.rawValue)
            end if
            """
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
        }
    }

    // MARK: Polling Spotify

    private func poll() {
        guard active, !polling else { return }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.spotifyID).isEmpty else {
            clear("Open Spotify to show lyrics")
            return
        }
        polling = true
        let token = generation
        spotifyQueue.async { [weak self] in
            // A typed list, so punctuation or locale in metadata can't corrupt parsing.
            let source = """
            with timeout of 3 seconds
                tell application id "\(Self.spotifyID)"
                    set t to current track
                    return {id of t, name of t, artist of t, album of t, duration of t, player position, (player state as string), artwork url of t}
                end tell
            end timeout
            """
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            var value: SpotifyTrack?
            if error == nil, let list = result, list.numberOfItems == 8 {
                value = SpotifyTrack(
                    id: list.atIndex(1)?.stringValue ?? "",
                    title: list.atIndex(2)?.stringValue ?? "",
                    artist: list.atIndex(3)?.stringValue ?? "",
                    album: list.atIndex(4)?.stringValue ?? "",
                    duration: Double(list.atIndex(5)?.int32Value ?? 0) / 1000,
                    position: list.atIndex(6)?.doubleValue ?? 0,
                    playing: list.atIndex(7)?.stringValue == "playing"
                )
            }
            let artworkURL = result?.atIndex(8)?.stringValue
            // -1743: the user hasn't allowed Pocket to control Spotify.
            let denied = (error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue == -1743

            DispatchQueue.main.async {
                guard let self else { return }
                self.polling = false
                guard self.active, self.generation == token else { return }
                guard let value, !value.id.isEmpty else {
                    self.clear(denied ? "Allow Pocket → Spotify in Automation settings" : "Play a song in Spotify")
                    if denied {
                        self.pollTimer?.invalidate()
                        self.pollTimer = nil
                    }
                    return
                }
                if self.track?.id != value.id {
                    self.loadArtwork(artworkURL, trackID: value.id)
                }
                self.accept(value)
            }
        }
    }

    private func loadArtwork(_ address: String?, trackID: String) {
        artworkTask?.cancel()
        state.artwork = nil
        // Only Spotify's own image CDN is contacted.
        guard let address, let url = URL(string: address), url.scheme == "https", url.host == "i.scdn.co" else { return }
        let token = generation
        artworkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await client.session.data(from: url)
                guard !Task.isCancelled,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      data.count < 5_000_000,
                      let image = NSImage(data: data)
                else { return }
                await MainActor.run {
                    if self.active, self.generation == token, self.track?.id == trackID {
                        self.state.artwork = image
                    }
                }
            } catch {}
        }
    }

    private func clear(_ message: String) {
        artworkTask?.cancel()
        lyricsTask?.cancel()
        lyricsTask = nil
        track = nil
        fetchedID = nil
        lines = []
        state.artwork = nil
        state.lines = []
        state.currentIndex = nil
        state.hasTrack = false
        state.playing = false
        state.title = "Spotify Lyrics"
        state.artist = ""
        state.current = message
        state.next = ""
    }

    private func accept(_ value: SpotifyTrack) {
        let changed = track?.id != value.id
        track = value
        anchor = ProcessInfo.processInfo.systemUptime
        if state.title != value.title { state.title = value.title }
        if state.artist != value.artist { state.artist = value.artist }
        if state.playing != value.playing { state.playing = value.playing }
        state.hasTrack = true

        if changed {
            lines = []
            state.lines = []
            state.currentIndex = nil
            state.current = "Finding lyrics…"
            state.next = ""
            state.offset = 0
            lyricsTask?.cancel()
        }
        if fetchedID != value.id {
            fetchedID = value.id
            if let cached = cache[value.id] {
                apply(cached)
                return
            }
            fetchLyrics(for: value)
        }
        updateLine()
    }

    private func fetchLyrics(for value: SpotifyTrack) {
        let token = generation
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let lyrics = try await client.fetch(value)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.active, self.generation == token, self.track?.id == value.id else { return }
                    if let lyrics {
                        if self.cache.count >= 32 { self.cache.removeAll() }
                        self.cache[value.id] = lyrics
                        self.apply(lyrics)
                    } else {
                        self.state.current = "No synced lyrics found"
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if self.active, self.generation == token, self.track?.id == value.id {
                        self.state.current = "Lyrics unavailable — reopen to retry"
                    }
                }
            }
        }
    }

    private func apply(_ lyrics: LyricsResult) {
        lines = LRC.parse(lyrics.syncedLyrics ?? "")
        state.lines = lines
        if lyrics.instrumental == true {
            state.current = "Instrumental"
        } else {
            state.current = lines.isEmpty ? "No synced lyrics found" : "♪"
        }
        state.next = ""
        updateLine()
    }

    /// Picks the line for the interpolated playback position.
    private func updateLine() {
        guard active, let track, !lines.isEmpty else { return }
        let elapsed = track.playing ? ProcessInfo.processInfo.systemUptime - anchor : 0
        let index = LRC.index(lines, at: track.position + elapsed - state.offset)
        if state.currentIndex != index { state.currentIndex = index }

        let current = index.map { lines[$0].text.isEmpty ? "♪" : lines[$0].text } ?? "♪"
        let nextIndex = (index ?? -1) + 1
        let next = lines.indices.contains(nextIndex) ? lines[nextIndex].text : ""
        if state.current != current { state.current = current }
        if state.next != next { state.next = next }
    }
}
