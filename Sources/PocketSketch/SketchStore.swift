import CryptoKit
import Foundation
import ImageIO

/// Loads and saves the Sketch document without ever losing work.
///
/// Layout inside `folder`:
///   document.json        the current drawing (written atomically)
///   assets/<sha>.png     image bytes, stored once each
///   backups/*.json       rolling snapshots (one per 10 minutes, newest 30 kept)
///
/// A corrupt document.json is moved aside, never overwritten, and the newest
/// readable backup is loaded instead.
public final class SketchStore: @unchecked Sendable {
    public let folder: URL
    public var documentURL: URL { folder.appendingPathComponent("document.json") }
    public var assetsFolder: URL { folder.appendingPathComponent("assets") }
    public var backupsFolder: URL { folder.appendingPathComponent("backups") }

    /// Minimum time between backup snapshots.
    public var backupInterval: TimeInterval = 600
    public var backupsToKeep = 30

    private let manager = FileManager.default
    private var lastBackup: Date?

    public init(folder: URL) {
        self.folder = folder
    }

    /// ~/Library/Application Support/Pocket/Sketch (POCKET_SKETCH_FOLDER overrides it for testing).
    public static var defaultFolder: URL {
        if let override = ProcessInfo.processInfo.environment["POCKET_SKETCH_FOLDER"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Pocket/Sketch")
    }

    // MARK: Loading

    public struct LoadResult {
        public var document: SketchDocument
        /// Set when something had to be recovered, to tell the user.
        public var notice: String?
    }

    /// Loads the saved document, or migrates/creates one.
    /// - Parameter legacy: Called when there's no document yet, to import an older format.
    public func load(legacy: () -> SketchDocument? = { nil }) -> LoadResult {
        if manager.fileExists(atPath: documentURL.path) {
            if let document = try? read(documentURL) {
                return LoadResult(document: document)
            }
            // Keep the unreadable file for inspection, and fall back to the newest good backup.
            let aside = folder.appendingPathComponent("document-unreadable-\(Self.timestamp()).json")
            try? manager.moveItem(at: documentURL, to: aside)
            for backup in backups() {
                if let document = try? read(backup) {
                    try? save(document)
                    return LoadResult(document: document, notice: "Your drawing couldn’t be read, so the latest backup was restored. The unreadable file was kept as \(aside.lastPathComponent).")
                }
            }
            return LoadResult(document: SketchDocument(), notice: "Your drawing couldn’t be read. It was kept as \(aside.lastPathComponent).")
        }
        if let migrated = legacy() {
            try? save(migrated)
            return LoadResult(document: migrated)
        }
        return LoadResult(document: SketchDocument())
    }

    private func read(_ url: URL) throws -> SketchDocument {
        let document = try JSONDecoder().decode(SketchDocument.self, from: Data(contentsOf: url))
        guard !document.pages.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return document
    }

    /// Backup files, newest first.
    public func backups() -> [URL] {
        let files = (try? manager.contentsOfDirectory(at: backupsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: Saving

    public func save(_ document: SketchDocument) throws {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        snapshotIfDue()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(document).write(to: documentURL, options: .atomic)
    }

    /// Copies the current file into backups/ at most once per `backupInterval`.
    private func snapshotIfDue(now: Date = Date()) {
        guard manager.fileExists(atPath: documentURL.path) else { return }
        if lastBackup == nil {
            lastBackup = backups().first.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        }
        if let lastBackup, now.timeIntervalSince(lastBackup) < backupInterval { return }
        do {
            try manager.createDirectory(at: backupsFolder, withIntermediateDirectories: true)
            let target = backupsFolder.appendingPathComponent("document-\(Self.timestamp(now)).json")
            if !manager.fileExists(atPath: target.path) {
                try manager.copyItem(at: documentURL, to: target)
            }
            lastBackup = now
            for old in backups().dropFirst(backupsToKeep) {
                try? manager.removeItem(at: old)
            }
        } catch {
            // A failed backup must never block saving the drawing itself.
        }
    }

    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    // MARK: Assets

    /// Stores image bytes once (by content hash) and returns the asset record.
    public func addAsset(_ data: Data) throws -> SketchAsset {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw CocoaError(.fileReadCorruptFile) }

        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let type = CGImageSourceGetType(source) as String? ?? ""
        let ext = type.contains("jpeg") ? "jpg" : type.contains("gif") ? "gif" : type.contains("heic") ? "heic" : "png"
        let fileName = "\(hash.prefix(32)).\(ext)"
        try manager.createDirectory(at: assetsFolder, withIntermediateDirectories: true)
        let url = assetsFolder.appendingPathComponent(fileName)
        if !manager.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
        }
        return SketchAsset(id: "asset:\(hash.prefix(32))", fileName: fileName, pixelWidth: width, pixelHeight: height)
    }

    public func url(for asset: SketchAsset) -> URL {
        assetsFolder.appendingPathComponent(asset.fileName)
    }
}
