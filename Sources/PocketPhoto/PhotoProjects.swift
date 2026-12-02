import AppKit
import ImageIO
import UniformTypeIdentifiers

/// One saved edit: the untouched original, the document and the pictures added as layers.
public struct PhotoProjectInfo: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var modified: Date
    public var thumbnail: URL
}

/// Projects live in `~/Library/Application Support/Pocket/Photo Editor/<id>/`:
/// `project.json`, `original` (the photo's bytes, never changed), `assets/` and `thumbnail.jpg`.
/// Only the newest `keep` are kept, so originals don't pile up.
public final class PhotoProjects: @unchecked Sendable {
    public let root: URL
    public let keep: Int

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pocket/Photo Editor", isDirectory: true)
    }

    public init(root: URL = PhotoProjects.defaultRoot, keep: Int = 20) {
        self.root = root
        self.keep = keep
    }

    struct Stored: Codable {
        var name: String
        var modified: Date
        var document: PhotoDocument
    }

    public struct Loaded {
        public var id: UUID
        public var source: PhotoSource
        public var document: PhotoDocument
        public var assets: [String: Data]
    }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Newest first.
    public func list() -> [PhotoProjectInfo] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return folders.compactMap { folder in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("project.json")),
                  let stored = try? decoder.decode(Stored.self, from: data) else { return nil }
            return PhotoProjectInfo(id: id, name: stored.name, modified: stored.modified,
                                    thumbnail: folder.appendingPathComponent("thumbnail.jpg"))
        }
        .sorted { $0.modified > $1.modified }
    }

    public func load(_ id: UUID) throws -> Loaded {
        let folder = folder(id)
        let stored = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: folder.appendingPathComponent("project.json")))
        let original = try Data(contentsOf: folder.appendingPathComponent("original"))
        let source = try PhotoSource(data: original, name: stored.name)
        var assets: [String: Data] = [:]
        let assetFolder = folder.appendingPathComponent("assets", isDirectory: true)
        for url in (try? FileManager.default.contentsOfDirectory(at: assetFolder, includingPropertiesForKeys: nil)) ?? [] {
            assets[url.lastPathComponent] = try? Data(contentsOf: url)
        }
        return Loaded(id: id, source: source, document: stored.document, assets: assets)
    }

    /// Writes the project. The original and assets are only written when missing; the document and the
    /// thumbnail every time.
    public func save(id: UUID, name: String, source: PhotoSource, document: PhotoDocument, assets: [String: Data],
                     thumbnail: CGImage?) throws {
        let folder = folder(id)
        let manager = FileManager.default
        try manager.createDirectory(at: folder.appendingPathComponent("assets", isDirectory: true), withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("original")
        let isNew = !manager.fileExists(atPath: original.path)
        if isNew {
            try source.data.write(to: original, options: .atomic)
        }
        let used = Set(document.layers.compactMap(\.asset))
        for (asset, data) in assets where used.contains(asset) {
            let url = folder.appendingPathComponent("assets/\(asset)")
            if !manager.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(Stored(name: name, modified: Date(), document: document))
        try json.write(to: folder.appendingPathComponent("project.json"), options: .atomic)
        if let thumbnail, let data = try? PhotoComposer.encode(thumbnail, as: .jpeg, quality: 0.8) {
            try? data.write(to: folder.appendingPathComponent("thumbnail.jpg"), options: .atomic)
        }
        // Old projects are only cleared out when a new one starts, not on every autosave.
        if isNew { prune(except: id) }
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Keeps the newest `keep` projects.
    func prune(except current: UUID) {
        for project in list().dropFirst(keep) where project.id != current {
            delete(project.id)
        }
    }
}
