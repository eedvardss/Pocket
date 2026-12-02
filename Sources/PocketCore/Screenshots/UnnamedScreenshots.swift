import Foundation
import IOKit.ps
import os

/// What Pocket did while looking (read with `log show --predicate 'subsystem == "lv.edvards.Pocket"'`).
let unnamedLog = Logger(subsystem: "lv.edvards.Pocket", category: "unnamed")

/// Screenshots anywhere in the home folder that still have the name they were saved with
/// ("Screenshot 2026-11-20 at 09.14.02.png", "Screenshot_20231105-1234.jpg", "Screenshot (3).png"),
/// grouped by folder, and naming them in place the way new screenshots are named.
public enum UnnamedScreenshots {
    // MARK: What counts

    public static let imageExtensions = ScreenshotReading.imageExtensions

    /// Android: "Screenshot_20231105-123456.png", "Screenshot_2023-11-05-12-34-56-123_com.app.jpg".
    private static let android = try! NSRegularExpression(pattern: #"^Screenshot_\d{4}"#)
    /// Windows: "Screenshot (3).png", and the Snipping Tool's "Screenshot 2024-01-02 123456.png".
    private static let windows = try! NSRegularExpression(pattern: #"^Screenshot (\(\d+\)$|\d{4}-\d{2}-\d{2} \d{6})"#)
    /// Linux (GNOME): "Screenshot from 2023-05-01 12-34-56.png".
    private static let linux = try! NSRegularExpression(pattern: #"^Screenshot from \d{4}-\d{2}-\d{2}"#)
    /// Games made with Unreal: "ScreenShot00012.png", "HighresScreenshot00003.png".
    private static let unreal = try! NSRegularExpression(pattern: #"^(Highres)?Screen[Ss]hot\d{3,}$"#)
    /// Pocket's stand-in for clipboard screenshots: "screenshot-14.02.33.png".
    private static let pocket = try! NSRegularExpression(pattern: #"^screenshot-\d{2}\.\d{2}\.\d{2}(-\d+)?$"#)

    /// Whether a picture's name is one a screenshot was given when it was saved: macOS's (in English,
    /// Latvian or with a custom prefix), Android's, Windows', Linux's, Unreal's, or Pocket's own stand-in
    /// for clipboard screenshots. `isScreenCapture` (macOS marks its screenshots) also covers macOS in other languages:
    /// a marked file whose name carries the capture time.
    public static func isUnnamed(_ name: String, isScreenCapture: Bool = false, customPrefix: String? = nil) -> Bool {
        guard !name.hasPrefix("."), imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return false }
        if ScreenshotNaming.isSystemName(name, customPrefix: customPrefix) { return true }
        let stem = (name as NSString).deletingPathExtension
        let range = NSRange(stem.startIndex..., in: stem)
        if [android, windows, linux, unreal, pocket].contains(where: { $0.firstMatch(in: stem, range: range) != nil }) { return true }
        return isScreenCapture && ScreenshotNaming.captureDate(fromName: name) != nil
    }

    /// Folders never looked in: the Library and Trash, anything hidden, apps and bundles, code and its
    /// build and dependency folders, and the user's work projects.
    static let skippedFolders: Set<String> = ["library", "node_modules", "deriveddata", "intermediate", "site-packages",
                                              "pods", "carthage", "__pycache__", "venv", "bower_components", "vendor",
                                              // Build output, caches and SDKs: millions of files, never screenshots.
                                              "build", "dist", "out", "gradle", "caches", "cache", "sdk", "third_party",
                                              "deps", "generated", "artifacts", "coverage", "deriveddatacache"]
    static let skippedFragments = ["primum", "costpocket"]

    public static func isExcluded(_ url: URL, home: URL) -> Bool {
        let path = canonical(url)
        let lowered = path.lowercased()
        if skippedFragments.contains(where: lowered.contains) { return true }
        let homePath = canonical(home)
        guard path.hasPrefix(homePath + "/") else { return true }
        let parts = path.dropFirst(homePath.count + 1).split(separator: "/").dropLast().map(String.init)
        if let first = parts.first, first == "Library" || first == ".Trash" { return true }
        return parts.contains { part in
            let lower = part.lowercased()
            return part.hasPrefix(".") || skippedFolders.contains(lower)
                || [".app", ".bundle", ".framework", ".photoslibrary", ".xcodeproj", ".xcassets"].contains { lower.hasSuffix($0) }
        }
    }

    /// The same spelling for the same place whether or not it exists yet (standardizing drops "/private"
    /// only from paths that exist).
    static func canonical(_ url: URL) -> String {
        var path = (url.path as NSString).standardizingPath
        for prefix in ["/private/var/", "/private/tmp/"] where path.hasPrefix(prefix) { path.removeFirst("/private".count) }
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }

    // MARK: Folders

    public struct Folder: Identifiable, Equatable, Sendable {
        public var id: String { url.path }
        public var url: URL
        public var files: [URL]
        /// Chosen for naming unless it looks like a big archive or a phone backup.
        public var checkedByDefault: Bool
        public var count: Int { files.count }
        public var name: String { url.lastPathComponent }
    }

    /// More than this many in one folder looks like an archive someone keeps as it is.
    public static let largeFolder = 50

    /// The screenshots grouped by folder, largest first.
    public static func folders(_ files: [URL]) -> [Folder] {
        Dictionary(grouping: files) { $0.deletingLastPathComponent().standardizedFileURL }
            .map { folder, files in
                let phone = folder.pathComponents.contains { $0.caseInsensitiveCompare("DCIM") == .orderedSame }
                return Folder(url: folder, files: files.sorted { $0.lastPathComponent < $1.lastPathComponent },
                              checkedByDefault: files.count <= largeFolder && !phone)
            }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// Scans a folder tree on disk, reading only names and folder entries: when Spotlight can't see a folder
    /// (macOS hides protected folders from an app's Spotlight search) and for tests. Stops at `deadline`.
    public static func scan(_ root: URL, home: URL, skipping: Set<String> = [], deadline: Date = .distantFuture,
                            limit: Int = .max) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > limit || (seen % 4096 == 0 && Date() > deadline) {
                unnamedLog.notice("walk stopped early after \(seen, privacy: .public) entries")
                break
            }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skipping.contains(canonical(url)) || isExcluded(url.appendingPathComponent("x"), home: home) { walker.skipDescendants() }
                continue
            }
            if isUnnamed(url.lastPathComponent, isScreenCapture: ScreenshotFolder.hasScreenCaptureMarker(url)), !isExcluded(url, home: home) {
                found.append(url)
            }
        }
        return found
    }

    // MARK: Protected folders

    /// Folders macOS asks the user about before an app may look inside.
    public static let protectedFolders = ["Desktop", "Documents", "Downloads"]

    public enum FolderAccess: String, Codable, Sendable {
        case unknown, granted, denied
    }

    /// Looks inside each protected folder, so macOS asks (once) whether Pocket may. Only called when the
    /// user chooses to look there.
    public static func requestAccess(home: URL) -> [String: FolderAccess] {
        var states: [String: FolderAccess] = [:]
        for name in protectedFolders {
            let folder = home.appendingPathComponent(name)
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                states[name] = .granted
            } catch {
                states[name] = .denied
            }
            unnamedLog.notice("access \(name, privacy: .public): \(states[name]!.rawValue, privacy: .public)")
        }
        return states
    }

    /// Everything unnamed on disk where Pocket may look: the protected folders it was allowed into (most
    /// likely places first), then the rest of the home folder; never the protected folders it wasn't allowed
    /// into, so macOS doesn't ask. Gives up after `budget` seconds.
    public static func scanAllowed(home: URL, access: [String: FolderAccess], budget: TimeInterval = 240) -> [URL] {
        let started = Date(), deadline = started.addingTimeInterval(budget)
        let allowed = ["Downloads", "Desktop"].filter { access[$0] == .granted } + ["Pictures"]
            + ["Documents"].filter { access[$0] == .granted }
        var found: [URL] = []
        for name in allowed {
            let before = found.count
            found += scan(home.appendingPathComponent(name), home: home, deadline: deadline)
            unnamedLog.notice("walk \(name, privacy: .public): \(found.count - before, privacy: .public)")
        }
        // The rest of the home folder, without what was just walked or wasn't allowed.
        let done = Set((protectedFolders + ["Pictures"]).map { canonical(home.appendingPathComponent($0)) })
        let rest = scan(home, home: home, skipping: done, deadline: deadline)
        found += rest
        unnamedLog.notice("walk rest of home: \(rest.count, privacy: .public); total \(found.count, privacy: .public) in \(Int(Date().timeIntervalSince(started)), privacy: .public)s")
        return found
    }

    // MARK: Naming

    /// What happened to one file.
    public struct FileResult: Identifiable, Equatable, Sendable {
        public var id: String { original.path }
        public var original: URL
        /// Where it is now, when it was renamed.
        public var renamed: URL?
        /// Why it was left as it was ("kept: already named", "couldn't read"…).
        public var note: String?

        public init(original: URL, renamed: URL? = nil, note: String? = nil) {
            self.original = original
            self.renamed = renamed
            self.note = note
        }
    }

    public struct Progress: Equatable, Sendable {
        public var done: Int
        public var total: Int
        public var renamed: Int
        /// Folders macOS didn't let Pocket into (Documents or Downloads without permission).
        public var needsAccess: Set<String>
        /// Every file of the run in order, with what happened to the ones done so far.
        public var files: [URL]
        public var results: [FileResult]
        /// The file being named now.
        public var current: URL?
        public var finished: Bool

        public init(done: Int = 0, total: Int = 0, renamed: Int = 0, needsAccess: Set<String> = [], files: [URL] = [],
                    results: [FileResult] = [], current: URL? = nil, finished: Bool = false) {
            self.done = done
            self.total = total
            self.renamed = renamed
            self.needsAccess = needsAccess
            self.files = files
            self.results = results
            self.current = current
            self.finished = finished
        }

        /// The renames of this run, to put back.
        public var renames: [(from: URL, to: URL)] {
            results.compactMap { result in result.renamed.map { (result.original, $0) } }
        }
    }

    /// Reads (text), names ((file, text, captured) → naming) and pauses (true to wait) are passed in so tests
    /// can run without the on-device model.
    public typealias Reader = @Sendable (URL) throws -> [ScreenshotNaming.Line]
    public typealias Namer = @Sendable (URL, [ScreenshotNaming.Line], Date) async -> ScreenshotReading.Naming

    /// Names each file in place, one at a time, logging every rename so Restore Original Names undoes it.
    /// Skips files that are only in iCloud or can't be read, and whole folders macOS won't let it into.
    public static func name(_ files: [URL], log: RenameLog,
                            reader: @escaping Reader = { try ScreenshotReading.recognizeText(at: $0) },
                            namer: @escaping Namer,
                            dateSuffix: @escaping @Sendable (Date) -> String? = { _ in nil },
                            shouldPause: @escaping @Sendable () -> Bool = { UnnamedScreenshots.shouldPause() },
                            progress: @escaping @Sendable (Progress) -> Void = { _ in }) async -> Progress {
        var state = Progress(total: files.count, files: files)
        progress(state)
        for url in files {
            if Task.isCancelled { break }
            while shouldPause(), !Task.isCancelled { try? await Task.sleep(for: .seconds(30)) }
            state.current = url
            progress(state)
            let result = await nameOne(url, state: &state, log: log, reader: reader, namer: namer, dateSuffix: dateSuffix)
            state.results.append(result)
            if result.renamed != nil { state.renamed += 1 }
            state.done += 1
            state.current = nil
            progress(state)
            // Let the Mac breathe between files.
            if result.renamed != nil { try? await Task.sleep(for: .milliseconds(150)) }
        }
        state.finished = true
        progress(state)
        return state
    }

    private static func nameOne(_ url: URL, state: inout Progress, log: RenameLog, reader: Reader, namer: Namer,
                                dateSuffix: (Date) -> String?) async -> FileResult {
        let folder = url.deletingLastPathComponent()
        if state.needsAccess.contains(folder.path) { return FileResult(original: url, note: "needs access") }
        switch access(url) {
        case .skip:
            return FileResult(original: url, note: url.pathExtension == "icloud" || isCloudOnly(url) ? "only in iCloud" : "couldn't read")
        case .denied:
            state.needsAccess.insert(folder.path)
            return FileResult(original: url, note: "needs access")
        case .ok:
            break
        }
        let captured = ScreenshotNaming.captureDate(fromName: url.lastPathComponent) ?? ScreenshotFolder.creationDate(url) ?? Date()
        let lines = (try? reader(url)) ?? []
        let naming = await namer(url, lines, captured)
        // A date alone isn't a better name than the one it has.
        guard naming.source != .date else { return FileResult(original: url, note: "kept: no better name") }
        do {
            if let renamed = try ScreenshotRenamer.rename(url, to: naming.name, in: folder, dateSuffix: dateSuffix(captured), log: log) {
                return FileResult(original: url, renamed: renamed)
            }
            return FileResult(original: url, note: "kept: already named")
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(error.code) {
            state.needsAccess.insert(folder.path)
            return FileResult(original: url, note: "needs access")
        } catch {
            return FileResult(original: url, note: FileManager.default.fileExists(atPath: url.path) ? "couldn't rename" : "gone")
        }
    }

    static func isCloudOnly(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey])
        return values?.isUbiquitousItem == true && values?.ubiquitousItemDownloadingStatus != .current
    }

    /// Puts one run's renames back, newest first, and takes them off the undo log. A file that has moved
    /// since, or whose old name is taken again, is left where it is. Returns how many were put back.
    @discardableResult
    public static func undo(_ renames: [(from: URL, to: URL)], log: RenameLog) -> Int {
        let manager = FileManager.default
        var undone = Set<String>()
        for (from, to) in renames.reversed() where manager.fileExists(atPath: to.path) && !manager.fileExists(atPath: from.path) {
            if (try? manager.moveItem(at: to, to: from)) != nil { undone.insert(to.path) }
        }
        try? log.replace(with: log.records().filter { !undone.contains($0.to) })
        return undone.count
    }

    enum Access { case ok, skip, denied }

    /// Whether a file can be named here: present on this Mac (not just in iCloud) and readable.
    static func access(_ url: URL) -> Access {
        if url.pathExtension == "icloud" { return .skip }
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey])
        if values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus != .current { return .skip }
        let folder = url.deletingLastPathComponent().path
        if !FileManager.default.isReadableFile(atPath: folder) || !FileManager.default.isWritableFile(atPath: folder) { return .denied }
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            return errno == EPERM || errno == EACCES ? .denied : .skip
        }
        try? handle.close()
        return .ok
    }

    /// Wait while on battery below 20%, or while the Mac is hot.
    public static func shouldPause() -> Bool {
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical { return true }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            let onBattery = description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            let capacity = description[kIOPSCurrentCapacityKey] as? Int ?? 100
            let maximum = max(1, description[kIOPSMaxCapacityKey] as? Int ?? 100)
            if onBattery, capacity * 100 / maximum < 20 { return true }
        }
        return false
    }
}

// MARK: - Finding them with Spotlight

/// Keeps the list of unnamed screenshots in the home folder up to date with a live Spotlight query.
/// Reads only Spotlight's metadata, never the files.
@MainActor
public final class UnnamedScreenshotFinder {
    public private(set) var files: [URL] = []
    public var changed: ([URL]) -> Void = { _ in }
    private var query: NSMetadataQuery?
    private let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public var isRunning: Bool { query != nil }

    /// Starts again (after macOS let Pocket into more folders).
    public func restart() {
        stop()
        start()
    }

    public func start() {
        guard query == nil else { return }
        unnamedLog.notice("query start, scope home")
        let query = NSMetadataQuery()
        query.searchScopes = [home]
        let names = ["Screenshot*", "Screen Shot*", "Ekrānuzņēmums*", "screenshot-*"]
            .map { NSPredicate(format: "%K LIKE[c] %@", NSMetadataItemFSNameKey, $0) }
        let capture = NSPredicate(format: "kMDItemIsScreenCapture == 1")
        query.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [capture] + names)
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.collect() }
            }
        }
        self.query = query
        query.start()
    }

    public func stop() {
        query?.stop()
        query = nil
    }

    private func collect() {
        guard let query else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        var found: [URL] = []
        var areas: [String: Int] = [:], reasons: [String: Int] = [:]
        for index in 0..<query.resultCount {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            let url = URL(fileURLWithPath: path)
            let capture = (item.value(forAttribute: "kMDItemIsScreenCapture") as? NSNumber)?.boolValue ?? false
            let named = !UnnamedScreenshots.isUnnamed(url.lastPathComponent, isScreenCapture: capture)
            let excluded = UnnamedScreenshots.isExcluded(url, home: home)
            if !named, !excluded { found.append(url) }
            let top = url.path.hasPrefix(home.path + "/")
                ? String(url.path.dropFirst(home.path.count + 1).split(separator: "/").first ?? "") : "outside"
            let area = UnnamedScreenshots.protectedFolders.contains(top) || top == "Pictures" || top == "Library" ? top : "other"
            areas[area, default: 0] += 1
            reasons[excluded ? "excluded" : named ? "has a name" : "unnamed", default: 0] += 1
        }
        unnamedLog.notice("query by area: \(areas.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "), privacy: .public)")
        unnamedLog.notice("query by reason: \(reasons.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "), privacy: .public)")
        unnamedLog.notice("query results \(query.resultCount, privacy: .public), unnamed \(found.count, privacy: .public)")
        for folder in UnnamedScreenshots.folders(found) {
            let label = folder.url.pathComponents.suffix(2).joined(separator: "/")
            unnamedLog.notice("folder …/\(label, privacy: .public): \(folder.count, privacy: .public)")
        }
        files = found
        changed(found)
    }
}
