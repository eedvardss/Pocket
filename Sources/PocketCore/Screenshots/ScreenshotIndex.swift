import Foundation
import SQLite3

/// The local search index: one row per screenshot with its recognised text, in SQLite with
/// full-text search. It lives in Application Support, never leaves the Mac, and can always be
/// rebuilt from the files.
public final class ScreenshotIndex: @unchecked Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        /// The file's identity on disk (device and inode), which survives renames.
        public var id: String
        public var path: String
        /// The name macOS gave it, kept even after Pocket renames it.
        public var originalName: String
        public var suggestedName: String?
        public var nameSource: String?
        public var captured: Date
        public var text: String
        /// What the screenshot shows, in words, from the on-device model. Empty without it.
        public var caption: String
        public var width: Int
        public var height: Int

        public init(id: String, path: String, originalName: String, suggestedName: String?, nameSource: String?,
                    captured: Date, text: String, caption: String = "", width: Int, height: Int) {
            self.id = id
            self.path = path
            self.originalName = originalName
            self.suggestedName = suggestedName
            self.nameSource = nameSource
            self.captured = captured
            self.text = text
            self.caption = caption
            self.width = width
            self.height = height
        }

        public var url: URL { URL(fileURLWithPath: path) }
        public var fileName: String { (path as NSString).lastPathComponent }
    }

    private var db: OpaquePointer?
    private let lock = NSLock()
    public let url: URL

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pocket/Screenshots/index.sqlite")
    }

    public init(url: URL = ScreenshotIndex.defaultURL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw PocketError("Couldn’t open the screenshot index.")
        }
        // Only this user can read it: it holds the text of every screenshot.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try execute("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS shots (
                id TEXT PRIMARY KEY, path TEXT NOT NULL, original_name TEXT NOT NULL, suggested_name TEXT,
                name_source TEXT, captured REAL NOT NULL, text TEXT NOT NULL DEFAULT '', width INTEGER, height INTEGER,
                caption TEXT NOT NULL DEFAULT '');
            CREATE INDEX IF NOT EXISTS shots_captured ON shots(captured);
            """)
        try migrate()
    }

    /// Indexes made before captions existed get the column, and their search table is rebuilt to include it.
    private func migrate() throws {
        let columns = try withStatement("PRAGMA table_info(shots)") { statement -> [String] in
            var names: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW { names.append(String(cString: sqlite3_column_text(statement, 1))) }
            return names
        }
        if !columns.contains("caption") { try execute("ALTER TABLE shots ADD COLUMN caption TEXT NOT NULL DEFAULT '';") }
        let search = try withStatement("SELECT sql FROM sqlite_master WHERE name = 'shots_fts'") { statement in
            sqlite3_step(statement) == SQLITE_ROW ? String(cString: sqlite3_column_text(statement, 0)) : ""
        }
        if !search.contains("caption") {
            try execute("""
                DROP TABLE IF EXISTS shots_fts;
                CREATE VIRTUAL TABLE shots_fts USING fts5(id UNINDEXED, name, text, caption, tokenize = 'unicode61 remove_diacritics 2');
                """)
            for entry in allEntries() { try refreshSearch(id: entry.id) }
        }
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw PocketError("Screenshot index: \(message)")
        }
    }

    private func withStatement<T>(_ sql: String, _ bind: [Any?] = [], _ body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw PocketError("Screenshot index: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in bind.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, position, text, -1, transient)
            case let number as Double: sqlite3_bind_double(statement, position, number)
            case let number as Int: sqlite3_bind_int64(statement, position, Int64(number))
            default: sqlite3_bind_null(statement, position)
            }
        }
        return try body(statement)
    }

    private func run(_ sql: String, _ bind: [Any?] = []) throws {
        try withStatement(sql, bind) { statement in
            let status = sqlite3_step(statement)
            guard status == SQLITE_DONE || status == SQLITE_ROW else {
                throw PocketError("Screenshot index: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    // MARK: Writing

    public func upsert(_ entry: Entry) throws {
        try run("""
            INSERT INTO shots (id, path, original_name, suggested_name, name_source, captured, text, width, height, caption)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET path = excluded.path, suggested_name = excluded.suggested_name,
                name_source = excluded.name_source, text = excluded.text, width = excluded.width, height = excluded.height,
                caption = excluded.caption
            """, [entry.id, entry.path, entry.originalName, entry.suggestedName, entry.nameSource,
                  entry.captured.timeIntervalSince1970, entry.text, entry.width, entry.height, entry.caption])
        try refreshSearch(id: entry.id)
    }

    /// After a rename: the file is the same, only its path changed.
    public func move(id: String, to path: String) throws {
        try run("UPDATE shots SET path = ? WHERE id = ?", [path, id])
        try refreshSearch(id: id)
    }

    public func remove(id: String) throws {
        try run("DELETE FROM shots WHERE id = ?", [id])
        try run("DELETE FROM shots_fts WHERE id = ?", [id])
    }

    /// Empties the index (the screenshots themselves are untouched).
    public func clear() throws {
        try execute("DELETE FROM shots; DELETE FROM shots_fts;")
    }

    private func refreshSearch(id: String) throws {
        try run("DELETE FROM shots_fts WHERE id = ?", [id])
        // The name is searchable as words: "xcode-no-such-module" → "xcode no such module".
        try run("""
            INSERT INTO shots_fts (id, name, text, caption)
            SELECT id, replace(replace(path, rtrim(path, replace(path, '/', '')), ''), '-', ' ') || ' ' || replace(coalesce(suggested_name, ''), '-', ' '),
                   text, caption FROM shots WHERE id = ?
            """, [id])
    }

    // MARK: Reading

    public var count: Int {
        (try? withStatement("SELECT count(*) FROM shots") { sqlite3_step($0) == SQLITE_ROW ? Int(sqlite3_column_int64($0, 0)) : 0 }) ?? 0
    }

    public func entry(id: String) -> Entry? {
        (try? query("SELECT * FROM shots WHERE id = ?", [id]))?.first
    }

    public func allEntries() -> [Entry] {
        (try? query("SELECT * FROM shots ORDER BY captured DESC", [])) ?? []
    }

    /// Newest first. Every word must match the name or the text, as a prefix and ignoring accents
    /// ("kluda" finds "kļūda"). An empty search lists everything.
    public func search(_ text: String, limit: Int = 5000) -> [Entry] {
        let words = text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        guard !words.isEmpty else {
            return (try? query("SELECT * FROM shots ORDER BY captured DESC LIMIT ?", [limit])) ?? []
        }
        let match = words.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }.joined(separator: " ")
        return (try? query("""
            SELECT shots.* FROM shots_fts JOIN shots ON shots.id = shots_fts.id
            WHERE shots_fts MATCH ? ORDER BY shots.captured DESC LIMIT ?
            """, [match, limit])) ?? []
    }

    private func query(_ sql: String, _ bind: [Any?]) throws -> [Entry] {
        try withStatement(sql, bind) { statement in
            var entries: [Entry] = []
            func text(_ column: Int32) -> String? {
                sqlite3_column_text(statement, column).map { String(cString: $0) }
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                entries.append(Entry(id: text(0) ?? "", path: text(1) ?? "", originalName: text(2) ?? "", suggestedName: text(3),
                                     nameSource: text(4), captured: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
                                     text: text(6) ?? "", caption: text(9) ?? "", width: Int(sqlite3_column_int64(statement, 7)),
                                     height: Int(sqlite3_column_int64(statement, 8))))
            }
            return entries
        }
    }
}
