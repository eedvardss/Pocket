import Darwin
import Foundation

/// Where screenshots go, which files are screenshots, renaming with undo, and the folder watcher.
public enum ScreenshotFolder {
    /// The folder macOS saves screenshots to: `defaults read com.apple.screencapture location`, else the Desktop.
    public static func current() -> URL {
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        if let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String,
           !location.isEmpty {
            let url = URL(fileURLWithPath: (location as NSString).expandingTildeInPath, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url.standardizedFileURL
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// The custom name prefix, if the user set one (`defaults write com.apple.screencapture name …`).
    public static func customPrefix() -> String? {
        CFPreferencesCopyAppValue("name" as CFString, "com.apple.screencapture" as CFString) as? String
    }

    /// Whether macOS saves screenshots as files at all (it can send them to the clipboard instead).
    public static func savesToFile() -> Bool {
        // macOS 27 keeps screenshots and recordings apart ("target-screenshot"); older versions use "target".
        let domain = "com.apple.screencapture" as CFString
        CFPreferencesAppSynchronize(domain)
        let target = (CFPreferencesCopyAppValue("target-screenshot" as CFString, domain) ?? CFPreferencesCopyAppValue("target" as CFString, domain)) as? String
        return target == nil || target == "file"
    }

    /// The Spotlight marker macOS adds to screenshots and screen recordings it saves.
    public static func hasScreenCaptureMarker(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }

    /// A screenshot or screen recording macOS saved, directly inside `folder`. Never anything in a subfolder,
    /// never hidden or partly written files (macOS writes to a hidden name first).
    public static func isScreenshot(_ url: URL, in folder: URL, customPrefix: String? = nil) -> Bool {
        let name = url.lastPathComponent
        guard !name.hasPrefix("."), url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return false }
        let ext = url.pathExtension.lowercased()
        guard ScreenshotReading.imageExtensions.contains(ext) || ScreenshotReading.videoExtensions.contains(ext) else { return false }
        return hasScreenCaptureMarker(url) || ScreenshotNaming.isSystemName(name, customPrefix: customPrefix)
    }

    /// Screenshots in the folder, newest first.
    public static func screenshots(in folder: URL, customPrefix: String? = nil) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                                  options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return files.filter { isScreenshot($0, in: folder, customPrefix: customPrefix) }
            .sorted { (creationDate($0) ?? .distantPast) > (creationDate($1) ?? .distantPast) }
    }

    public static func creationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    /// The file's identity (device and inode), which stays the same through renames.
    public static func identity(_ url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    // MARK: Settling

    public struct FileState: Equatable, Sendable {
        public var size: Int64
        public var modified: TimeInterval
    }

    public static func fileState(_ url: URL) -> FileState? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return FileState(size: Int64(info.st_size), modified: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Waits until a file stops changing: the same non-zero size and modification time for `stableChecks`
    /// checks in a row. Returns false if it vanished or kept changing past `timeout`.
    public static func waitUntilSettled(_ url: URL, interval: TimeInterval = 0.4, stableChecks: Int = 2, timeout: TimeInterval = 15,
                                        state: (URL) -> FileState? = fileState,
                                        sleep: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) async -> Bool {
        var last = state(url)
        var stable = 0
        var waited: TimeInterval = 0
        while waited < timeout {
            await sleep(interval)
            waited += interval
            guard let now = state(url) else { return false }
            if now == last, now.size > 0 {
                stable += 1
                if stable >= stableChecks { return true }
            } else {
                stable = 0
            }
            last = now
        }
        return false
    }
}

// MARK: - Renaming with undo

/// Every rename Pocket makes, so it can be undone. A JSON-lines file next to the index.
public final class RenameLog: @unchecked Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public var date: Date
        public var from: String
        public var to: String
    }

    public let url: URL
    private let lock = NSLock()

    public static var defaultURL: URL {
        ScreenshotIndex.defaultURL.deletingLastPathComponent().appendingPathComponent("renames.jsonl")
    }

    public init(url: URL = RenameLog.defaultURL) {
        self.url = url
    }

    public func records() -> [Record] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Record.self, from: Data($0)) }
    }

    func append(_ record: Record) throws {
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(record)
        line.append(UInt8(ascii: "\n"))
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    func replace(with records: [Record]) throws {
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = Data()
        for record in records {
            data.append(try encoder.encode(record))
            data.append(UInt8(ascii: "\n"))
        }
        try data.write(to: url, options: .atomic)
    }
}

public enum ScreenshotRenamer {
    /// Renames a screenshot to `name` inside its own folder, never overwriting anything, and logs it.
    /// Only files that still have the name macOS gave them are renamed: a name you chose is left alone.
    /// Returns the new location, or nil if nothing was changed.
    @discardableResult
    public static func rename(_ url: URL, to name: String, in folder: URL, dateSuffix: String? = nil,
                              customPrefix: String? = nil, log: RenameLog) throws -> URL? {
        guard url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              ScreenshotNaming.isSystemName(url.lastPathComponent, customPrefix: customPrefix)
                || UnnamedScreenshots.isUnnamed(url.lastPathComponent, customPrefix: customPrefix) else { return nil }
        guard let slug = ScreenshotNaming.slug(name, maximumWords: 12, maximumLength: 80) else { return nil }
        let base = dateSuffix.map { "\(slug)-\($0)" } ?? slug
        let fileName = ScreenshotNaming.uniqueFileName(base, extension: url.pathExtension) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        let destination = folder.appendingPathComponent(fileName)
        // moveItem fails rather than overwrite if something appeared there in the meantime.
        try FileManager.default.moveItem(at: url, to: destination)
        try log.append(RenameLog.Record(date: Date(), from: url.path, to: destination.path))
        return destination
    }

    public struct RestoreResult: Equatable, Sendable {
        public var restored: [(from: String, to: String)]
        public var skipped: Int

        public static func == (a: RestoreResult, b: RestoreResult) -> Bool {
            a.skipped == b.skipped && a.restored.map { $0.from + "→" + $0.to } == b.restored.map { $0.from + "→" + $0.to }
        }
    }

    /// Puts every logged rename back, newest first. A file that has since moved, or whose old name
    /// is taken again, is skipped and stays in the log.
    public static func restoreAll(log: RenameLog) -> RestoreResult {
        var remaining: [RenameLog.Record] = []
        var restored: [(String, String)] = []
        var skipped = 0
        for record in log.records().reversed() {
            let manager = FileManager.default
            if manager.fileExists(atPath: record.to), !manager.fileExists(atPath: record.from),
               (try? manager.moveItem(atPath: record.to, toPath: record.from)) != nil {
                restored.append((record.to, record.from))
            } else {
                skipped += 1
                remaining.insert(record, at: 0)
            }
        }
        try? log.replace(with: remaining)
        return RestoreResult(restored: restored, skipped: skipped)
    }
}

// MARK: - Watching

/// Calls back when the folder's contents change. Watches the folder itself, not subfolders.
public final class FolderWatcher: @unchecked Sendable {
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "pocket.screenshots.watcher")
    private var pending: DispatchWorkItem?
    public let folder: URL

    public init?(folder: URL, onChange: @escaping @Sendable () -> Void) {
        self.folder = folder
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self] in
            // Coalesce bursts (macOS writes a hidden file, then renames it).
            self?.pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            self?.pending = work
            self?.queue.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    public func stop() {
        source?.cancel()
        source = nil
    }

    deinit { stop() }
}
