import AppKit
import PDFKit
@testable import PocketCore
@testable import PocketMCPServer
import XCTest

final class MCPServerTests: XCTestCase {
    private var folder: URL!
    private let server = MCPServer()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func call(_ name: String, _ arguments: [String: Any]) async throws -> (result: [String: Any], text: String) {
        let answer = await server.handle(["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": name, "arguments": arguments]])
        let result = try XCTUnwrap(answer?["result"] as? [String: Any], "\(String(describing: answer))")
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (result, content.first?["text"] as? String ?? "")
    }

    private func structured(_ result: [String: Any]) throws -> [String: Any] {
        XCTAssertEqual(result["isError"] as? Bool, false, "\(result)")
        return try XCTUnwrap(result["structuredContent"] as? [String: Any])
    }

    /// A picture with some words on it.
    private func picture(_ name: String, text: String = "Quarterly report", width: Int = 800, height: Int = 500) throws -> URL {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        (text as NSString).draw(at: NSPoint(x: 60, y: height / 2), withAttributes: [.font: NSFont.systemFont(ofSize: 48, weight: .bold)])
        NSGraphicsContext.restoreGraphicsState()
        let url = folder.appendingPathComponent(name)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    /// A PDF with `pages` pages, each saying its number.
    private func pdf(_ name: String, pages: Int) throws -> URL {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for page in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("\(name) page \(page)" as NSString).draw(at: NSPoint(x: 30, y: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
            context.endPDFPage()
        }
        context.closePDF()
        let url = folder.appendingPathComponent(name + ".pdf")
        try (data as Data).write(to: url)
        return url
    }

    // MARK: Protocol

    func testHandshakeAndToolList() async throws {
        let hello = await server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                         "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test"]]])
        let result = try XCTUnwrap(hello?["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18", "a version the client asks for is used")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "pocket")
        let unknownVersion = await server.handle(["jsonrpc": "2.0", "id": 2, "method": "initialize", "params": ["protocolVersion": "1999-01-01"]])
        XCTAssertEqual((unknownVersion?["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.protocolVersions[0])

        let notified = await server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertNil(notified, "notifications get no answer")
        let pong = await server.handle(["jsonrpc": "2.0", "id": 3, "method": "ping"])
        XCTAssertNotNil(pong?["result"])

        let list = await server.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/list"])
        let tools = try XCTUnwrap((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(names).count, names.count, "names are unique")
        for expected in ["beautify", "remove_background", "compress", "zip", "convert", "pdf_merge", "pdf_split", "pdf_make_searchable",
                         "pdf_text", "recognize_text", "search_screenshots", "clean_links", "convert_color", "convert_time", "mac_check"] {
            XCTAssertTrue(names.contains(expected), expected)
        }
        for tool in tools {
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            let required = try XCTUnwrap(schema["required"] as? [String])
            XCTAssertTrue(Set(required).isSubset(of: properties.keys), "\(tool["name"]!): required arguments are described")
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
            XCTAssertTrue(JSONSerialization.isValidJSONObject(tool), "\(tool["name"]!) can be sent as JSON")
        }

        let missing = await server.handle(["jsonrpc": "2.0", "id": 5, "method": "resources/list"])
        XCTAssertEqual((missing?["error"] as? [String: Any])?["code"] as? Int, -32601)
        let unknownTool = await server.handle(["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "format_disk"]])
        XCTAssertEqual((unknownTool?["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    func testMistakesComeBackAsReadableToolErrors() async throws {
        let (result, text) = try await call("beautify", [:])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertTrue(text.contains("path"), text)
        let (badChoice, choiceText) = try await call("beautify", ["path": try picture("a.png").path, "backdrop": "rainbow"])
        XCTAssertEqual(badChoice["isError"] as? Bool, true)
        XCTAssertTrue(choiceText.contains("midnight"), "lists the choices: \(choiceText)")
        let (noFile, noFileText) = try await call("pdf_text", ["path": "/nowhere/at/all.pdf"])
        XCTAssertEqual(noFile["isError"] as? Bool, true)
        XCTAssertTrue(noFileText.contains("/nowhere/at/all.pdf"))
    }

    // MARK: Tools

    func testBeautifyWritesANewPictureAndNeverOverwrites() async throws {
        let source = try picture("shot.png")
        let before = try Data(contentsOf: source)
        let (result, _) = try await call("beautify", ["path": source.path, "backdrop": "random", "seed": 42, "corners": "large", "size": "wide"])
        let data = try structured(result)
        let output = URL(fileURLWithPath: try XCTUnwrap(data["output"] as? String))
        XCTAssertEqual(output.lastPathComponent, "shot-beautified.png")
        XCTAssertEqual(data["seed"] as? Int, 42)
        let made = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: output)))
        XCTAssertEqual(Double(made.pixelsWide) / Double(made.pixelsHigh), 16.0 / 9.0, accuracy: 0.01)
        XCTAssertEqual(try Data(contentsOf: source), before, "the original is untouched")
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.last?["type"] as? String, "image", "a preview to look at")

        let (again, _) = try await call("beautify", ["path": source.path, "preview": false])
        XCTAssertEqual(URL(fileURLWithPath: try structured(again)["output"] as! String).lastPathComponent, "shot-beautified 2.png",
                       "a second run never replaces the first")
        XCTAssertEqual((again["content"] as? [[String: Any]])?.count, 1)
        let (clash, clashText) = try await call("beautify", ["path": source.path, "output": output.path])
        XCTAssertEqual(clash["isError"] as? Bool, true)
        XCTAssertTrue(clashText.contains("never overwrites"))
    }

    func testPDFMergeSplitAndText() async throws {
        let a = try pdf("Alpha", pages: 2), b = try pdf("Beta", pages: 3)
        let (merged, _) = try await call("pdf_merge", ["paths": [a.path, b.path, try picture("cover.png").path]])
        let data = try structured(merged)
        XCTAssertEqual(data["pages"] as? Int, 6, "two, three and a picture as a page")
        let output = try XCTUnwrap(data["output"] as? String)
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: output))?.pageCount, 6)

        let (text, plain) = try await call("pdf_text", ["path": output])
        XCTAssertEqual(try structured(text)["pages"] as? Int, 6)
        XCTAssertTrue(plain.contains("Alpha page 1") && plain.contains("Beta page 3"), plain)

        let (split, _) = try await call("pdf_split", ["path": output, "ranges": "1-2, 3-"])
        let parts = try XCTUnwrap(try structured(split)["outputs"] as? [String])
        XCTAssertEqual(parts.compactMap { PDFDocument(url: URL(fileURLWithPath: $0))?.pageCount }, [2, 4])
        let (every, _) = try await call("pdf_split", ["path": b.path, "every": 1])
        XCTAssertEqual((try structured(every)["outputs"] as? [String])?.count, 3)
    }

    func testReadsTextInAPicture() async throws {
        let (result, text) = try await call("recognize_text", ["path": try picture("words.png", text: "Invoice 2041").path])
        XCTAssertEqual(result["isError"] as? Bool, false)
        XCTAssertTrue(text.contains("Invoice 2041"), text)
    }

    func testConvertsAPicture() async throws {
        let (result, _) = try await call("convert", ["path": try picture("photo.png").path, "to": "jpg"])
        let output = try XCTUnwrap(try structured(result)["output"] as? String)
        XCTAssertTrue(output.hasSuffix("photo.jpg"))
        XCTAssertNotNil(NSImage(contentsOfFile: output))
    }

    func testTextColourAndTimeTools() async throws {
        let (links, cleaned) = try await call("clean_links", ["text": "Look: https://example.com/a?id=5&utm_source=news&fbclid=xyz ok"])
        XCTAssertEqual(cleaned, "Look: https://example.com/a?id=5 ok")
        XCTAssertEqual(try structured(links)["changed"] as? Bool, true)

        let (color, _) = try await call("convert_color", ["color": "#FF3366"])
        let codes = try structured(color)
        XCTAssertEqual(codes["rgb"] as? String, "rgb(255, 51, 102)")
        XCTAssertNotNil(codes["oklch"])

        let (time, _) = try await call("convert_time", ["text": "3pm tokyo", "cities": ["London", "Tokyo"]])
        let rows = try XCTUnwrap(try structured(time)["cities"] as? [[String: Any]])
        XCTAssertTrue((rows.first { $0["city"] as? String == "Tokyo" }?["time"] as? String)?.hasPrefix("15:00") ?? false, "\(rows)")
        XCTAssertEqual(rows.count, 2)
        let (unknown, unknownText) = try await call("convert_time", ["cities": ["Atlantis Prime"]])
        XCTAssertEqual(unknown["isError"] as? Bool, true)
        XCTAssertTrue(unknownText.contains("Atlantis Prime"))
    }

    func testCompressAndZip() async throws {
        let big = try picture("big.png", width: 1600, height: 1000)
        let (compressed, _) = try await call("compress", ["paths": [big.path], "level": "smallest"])
        let rows = try XCTUnwrap(try structured(compressed)["results"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertNotNil(rows[0]["before"])
        let (zipped, _) = try await call("zip", ["paths": [big.path]])
        XCTAssertTrue((try structured(zipped)["output"] as? String)?.hasSuffix(".zip") ?? false)
    }
}
