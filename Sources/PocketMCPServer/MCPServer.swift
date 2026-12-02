import Foundation

/// A Model Context Protocol server over stdio: one JSON-RPC message per line in, one per line out.
/// It offers Pocket's tools (see `PocketTools`) to AI assistants such as Claude Code. Everything runs on the
/// Mac, and tools only ever write new files: originals are never changed and nothing is overwritten.
public final class MCPServer {
    public static let name = "pocket"
    public static let version = "1.0.0"
    /// The newest protocol version this server speaks; a client asking for another known one gets that.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    let tools: [Tool]

    public init(tools: [Tool] = PocketTools.all) {
        self.tools = tools
    }

    public var toolNames: [String] { tools.map(\.name) }

    /// Answers one message; nil for notifications, which get no answer.
    public func handle(_ message: [String: Any]) async -> [String: Any]? {
        let id = message["id"]
        guard let method = message["method"] as? String else {
            return id.map { error($0, code: -32600, "Not a request") }
        }
        // Notifications (no id) such as notifications/initialized need nothing back.
        guard let id else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            let version = asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            return result(id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Self.name, "title": "Pocket", "version": Self.version],
                "instructions": """
                Pocket's everyday Mac tools: PDFs, compression, Beautify for screenshots, background removal, \
                text recognition, screenshot search, colours, time zones, link cleaning and Mac Check. \
                Pass absolute file paths. Results are new files next to the originals; nothing is overwritten.
                """,
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": tools.map(\.listing)])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                return error(id, code: -32602, "Unknown tool: \(params["name"] ?? "none")")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let output = try await tool.run(Arguments(arguments))
                var content: [[String: Any]] = [["type": "text", "text": output.text]]
                content += output.images.map { ["type": "image", "data": $0.base64EncodedString(), "mimeType": "image/png"] }
                var answer: [String: Any] = ["content": content, "isError": false]
                if let structured = output.structured { answer["structuredContent"] = structured }
                return result(id, answer)
            } catch {
                // Tool failures go back as results the assistant can read, not protocol errors.
                return result(id, ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return error(id, code: -32601, "Method not found: \(method)")
        }
    }

    /// Reads messages from stdin until it closes, answering each on stdout.
    public func run() async {
        let input = FileHandle.standardInput
        var buffer = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D }) else { continue }
                await respond(to: Data(line))
            }
        }
    }

    func respond(to line: Data) async {
        guard let object = try? JSONSerialization.jsonObject(with: line) else {
            return write(error(NSNull(), code: -32700, "Couldn't read that JSON"))
        }
        if let batch = object as? [[String: Any]] {
            var answers: [[String: Any]] = []
            for message in batch { if let answer = await handle(message) { answers.append(answer) } }
            if !answers.isEmpty { write(answers) }
        } else if let message = object as? [String: Any], let answer = await handle(message) {
            write(answer)
        }
    }

    private func write(_ object: Any) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    private func result(_ id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func error(_ id: Any, code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
}

/// One tool: its name, what it does, the arguments it takes (as JSON Schema) and the work.
public struct Tool {
    public var name: String
    public var title: String
    public var description: String
    public var properties: [String: Any]
    public var required: [String]
    /// Whether it only reads (true) or also writes new files.
    public var readOnly: Bool
    public var run: (Arguments) async throws -> ToolOutput

    var listing: [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false],
            "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": false, "idempotentHint": readOnly,
                            "openWorldHint": false],
        ]
    }
}

/// What a tool gives back: text for the assistant, the same as data, and any pictures to look at.
public struct ToolOutput {
    public var text: String
    public var structured: [String: Any]?
    public var images: [Data] = []

    public init(text: String, structured: [String: Any]? = nil, images: [Data] = []) {
        self.text = text
        self.structured = structured
        self.images = images
    }

    /// Data shown as pretty JSON text, and kept as structured content too.
    public static func data(_ structured: [String: Any], images: [Data] = []) -> ToolOutput {
        let json = (try? JSONSerialization.data(withJSONObject: structured, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "\(structured)"
        return ToolOutput(text: json, structured: structured, images: images)
    }
}

/// A tool's arguments, with readable errors when one is missing or the wrong kind.
public struct Arguments {
    let values: [String: Any]
    public init(_ values: [String: Any]) { self.values = values }

    public func string(_ key: String) -> String? { values[key] as? String }
    public func bool(_ key: String) -> Bool? { values[key] as? Bool }
    public func int(_ key: String) -> Int? { (values[key] as? NSNumber)?.intValue }

    public func requiredString(_ key: String) throws -> String {
        guard let value = string(key), !value.isEmpty else { throw ToolError("Missing “\(key)”.") }
        return value
    }

    /// A path argument: `~` expanded, relative paths taken from the current folder; it must exist.
    public func file(_ key: String) throws -> URL {
        let url = Self.url(try requiredString(key))
        guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError("No file at \(url.path).") }
        return url
    }

    public func files(_ key: String) throws -> [URL] {
        guard let list = values[key] as? [String], !list.isEmpty else { throw ToolError("“\(key)” needs one or more paths.") }
        return try list.map { path in
            let url = Self.url(path)
            guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError("No file at \(url.path).") }
            return url
        }
    }

    /// Where to write a result: `output` if given (which must not exist yet), else `fallback`, made unique.
    public func destination(_ fallback: URL) throws -> URL {
        if let output = string("output"), !output.isEmpty {
            let url = Self.url(output)
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw ToolError("\(url.path) already exists; Pocket never overwrites files.")
            }
            return url
        }
        return fallback
    }

    static func url(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(expanded).standardizedFileURL
    }

    public func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) throws -> T? where T.RawValue == String {
        guard let raw = string(key) else { return nil }
        guard let value = T(rawValue: raw) else {
            throw ToolError("“\(key)” must be one of: \(T.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return value
    }
}

public struct ToolError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
