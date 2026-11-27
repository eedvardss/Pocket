import AppKit
import Foundation

/// Keeps the index in step with the screenshot folder: reads and names new screenshots as they
/// arrive, and renames them when auto-rename is on. Runs entirely on this Mac.
public actor ScreenshotService {
    public struct Settings: Equatable, Sendable {
        /// Rename new screenshots to their suggested names. Off by default: names are suggested only.
        public var autoRename: Bool
        /// Add the capture date to renamed files: "…-2026-11-26.png".
        public var dateInName: Bool
        /// Use Apple's on-device model for names when it supports the text's language.
        public var useModel: Bool

        public init(autoRename: Bool = false, dateInName: Bool = false, useModel: Bool = true) {
            self.autoRename = autoRename
            self.dateInName = dateInName
            self.useModel = useModel
        }
    }

    /// Only screenshots this fresh are renamed automatically; older ones may already be in use somewhere.
    public static let renameWindow: TimeInterval = 10 * 60

    nonisolated public let index: ScreenshotIndex
    nonisolated public let log: RenameLog
    public private(set) var folder: URL
    public private(set) var settings: Settings
    public private(set) var paused = false
    /// Screenshots made before this moment are only indexed when asked to.
    private var since: Date
    private var watcher: FolderWatcher?
    private var inFlight = Set<String>()
    private let customPrefix: String?
    /// (file, recognised text, capture date, app in front, use the model) → name and caption.
    public typealias Namer = @Sendable (URL, [ScreenshotNaming.Line], Date, String?, Bool) async -> ScreenshotReading.Naming
    private let namer: Namer
    private let frontmostApp: @Sendable () async -> String?
    private let reader: @Sendable (URL) throws -> [ScreenshotNaming.Line]
    private let settle: @Sendable (URL) async -> Bool
    private var onChange: @Sendable () -> Void

    public init(index: ScreenshotIndex, log: RenameLog, folder: URL, settings: Settings = Settings(), since: Date = Date(),
                customPrefix: String? = ScreenshotFolder.customPrefix(),
                reader: @escaping @Sendable (URL) throws -> [ScreenshotNaming.Line] = { try ScreenshotReading.recognizeText(at: $0) },
                namer: @escaping Namer = { url, lines, captured, app, useModel in
                    let image = useModel ? (try? ScreenshotReading.cgImage(at: url)) ?? nil : nil
                    return await ScreenshotReading.name(for: lines, image: image, captured: captured, frontmostApp: app, useModel: useModel)
                },
                frontmostApp: @escaping @Sendable () async -> String? = { await ScreenshotService.currentFrontmostApp() },
                settle: @escaping @Sendable (URL) async -> Bool = { await ScreenshotFolder.waitUntilSettled($0) },
                onChange: @escaping @Sendable () -> Void = {}) {
        self.index = index
        self.log = log
        self.folder = folder
        self.settings = settings
        self.since = since
        self.customPrefix = customPrefix
        self.reader = reader
        self.namer = namer
        self.frontmostApp = frontmostApp
        self.settle = settle
        self.onChange = onChange
    }

    public func setOnChange(_ handler: @escaping @Sendable () -> Void) { onChange = handler }
    public func update(_ settings: Settings) { self.settings = settings }
    public func setPaused(_ paused: Bool) { self.paused = paused }

    // MARK: Watching

    public func start() {
        stopWatching()
        watcher = FolderWatcher(folder: folder) { [weak self] in
            Task { await self?.scan() }
        }
        Task { await scan() }
    }

    public func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    /// Follows the user changing where screenshots are saved.
    public func setFolder(_ newFolder: URL) {
        guard newFolder.standardizedFileURL.path != folder.standardizedFileURL.path else { return }
        folder = newFolder
        since = Date()
        if watcher != nil { start() }
    }

    /// Screenshots in the folder that aren't indexed yet and were made after watching began.
    public func scan() async {
        guard !paused else { return }
        let known = Dictionary(index.allEntries().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var present = Set<String>()
        for url in ScreenshotFolder.screenshots(in: folder, customPrefix: customPrefix) {
            guard let id = ScreenshotFolder.identity(url) else { continue }
            present.insert(id)
            if let entry = known[id] {
                // Renamed in Finder: same file, new name.
                if entry.path != url.path { try? index.move(id: id, to: url.path); onChange() }
                continue
            }
            let created = ScreenshotFolder.creationDate(url) ?? .distantPast
            guard created >= since.addingTimeInterval(-2) else { continue }
            _ = await process(url, allowRename: true)
        }
        // Forget screenshots that were deleted from this folder.
        for entry in known.values where !present.contains(entry.id)
            && URL(fileURLWithPath: entry.path).deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
            && !FileManager.default.fileExists(atPath: entry.path) {
            try? index.remove(id: entry.id)
            onChange()
        }
    }

    /// Existing screenshots that aren't indexed yet (for the first-run question).
    public func unindexedCount() -> Int {
        let known = Set(index.allEntries().map(\.id))
        return ScreenshotFolder.screenshots(in: folder, customPrefix: customPrefix).filter {
            ScreenshotFolder.identity($0).map { !known.contains($0) } ?? false
        }.count
    }

    /// Reads and names screenshots already in the folder. They're never renamed.
    public func indexExisting(progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async {
        let known = Set(index.allEntries().map(\.id))
        let files = ScreenshotFolder.screenshots(in: folder, customPrefix: customPrefix).filter {
            ScreenshotFolder.identity($0).map { !known.contains($0) } ?? false
        }
        for (number, url) in files.enumerated() {
            if Task.isCancelled || paused { return }
            _ = await process(url, allowRename: false)
            progress(number + 1, files.count)
        }
    }

    /// Clears the index and reads every screenshot in the folder again. Files are not renamed.
    public func rebuild(progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async {
        try? index.clear()
        onChange()
        await indexExisting(progress: progress)
    }

    // MARK: One screenshot

    /// Waits for the file to finish writing, reads it, names it, indexes it, and renames it if allowed.
    @discardableResult
    public func process(_ url: URL, allowRename: Bool) async -> ScreenshotIndex.Entry? {
        guard let id = ScreenshotFolder.identity(url), !inFlight.contains(id) else { return nil }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        // The app in front right after a screenshot is the one it was taken in; for older files nobody knows.
        // Screenshots already there when asked to read them (allowRename false) have no known app.
        let justTaken = allowRename && Date().timeIntervalSince(ScreenshotFolder.creationDate(url) ?? .distantPast) < 30
        let app = justTaken ? await frontmostApp() : nil
        guard await settle(url), FileManager.default.fileExists(atPath: url.path) else { return nil }

        let captured = ScreenshotNaming.captureDate(fromName: url.lastPathComponent) ?? ScreenshotFolder.creationDate(url) ?? Date()
        let lines = (try? reader(url)) ?? []
        let naming = await namer(url, lines, captured, app, settings.useModel)
        let name = naming.name, source = naming.source
        let size = ScreenshotReading.pixelSize(at: url) ?? .zero
        var entry = ScreenshotIndex.Entry(id: id, path: url.path, originalName: url.lastPathComponent, suggestedName: name,
                                          nameSource: source.rawValue, captured: captured, text: lines.map(\.text).joined(separator: "\n"),
                                          caption: naming.caption, width: Int(size.width), height: Int(size.height))
        // A file that moved or was renamed while it was being read keeps its new place.
        guard ScreenshotFolder.identity(url) == id else { return nil }

        let fresh = Date().timeIntervalSince(ScreenshotFolder.creationDate(url) ?? .distantPast) < Self.renameWindow
        if allowRename, settings.autoRename, fresh, !paused, source != .date,
           let renamed = try? ScreenshotRenamer.rename(url, to: name, in: folder,
                                                       dateSuffix: settings.dateInName ? ScreenshotNaming.dateSuffix(captured) : nil,
                                                       customPrefix: customPrefix, log: log) {
            entry.path = renamed.path
        }
        try? index.upsert(entry)
        onChange()
        return entry
    }

    // MARK: Actions from the window

    /// Renames one screenshot to its suggested name (only if it still has the name macOS gave it).
    public func renameToSuggestion(id: String) throws -> URL? {
        guard let entry = index.entry(id: id), let name = entry.suggestedName else { return nil }
        let url = entry.url
        guard let renamed = try ScreenshotRenamer.rename(url, to: name, in: url.deletingLastPathComponent(),
                                                         dateSuffix: settings.dateInName ? ScreenshotNaming.dateSuffix(entry.captured) : nil,
                                                         customPrefix: customPrefix, log: log) else { return nil }
        try index.move(id: id, to: renamed.path)
        onChange()
        return renamed
    }

    /// Undoes every rename Pocket made and updates the index to match.
    public func restoreOriginalNames() -> ScreenshotRenamer.RestoreResult {
        let result = ScreenshotRenamer.restoreAll(log: log)
        for (_, original) in result.restored {
            if let id = ScreenshotFolder.identity(URL(fileURLWithPath: original)) { try? index.move(id: id, to: original) }
        }
        onChange()
        return result
    }

    /// Forgets a screenshot (after it was moved to the Trash).
    public func forget(id: String) {
        try? index.remove(id: id)
        onChange()
    }

    /// The app in front, leaving out Pocket and macOS's own screenshot tools.
    @MainActor
    public static func currentFrontmostApp() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !["com.apple.screencaptureui", "com.apple.Screenshot", "com.apple.screenshot.launcher"].contains(app.bundleIdentifier ?? "")
        else { return nil }
        return app.localizedName
    }

    public func clearIndex() {
        try? index.clear()
        onChange()
    }
}
