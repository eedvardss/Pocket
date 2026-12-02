// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pocket",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Pocket", targets: ["Pocket"]),
        // Pocket's tools for AI assistants (Model Context Protocol over stdio).
        .executable(name: "pocket-mcp", targets: ["PocketMCP"]),
    ],
    targets: [
        // Pure logic with no UI: redaction, conversion, lyrics parsing, tool lookup.
        .target(name: "PocketCore"),
        // The native Sketch canvas: document model, freehand strokes, geometry, rendering.
        .target(name: "PocketSketch"),
        // The photo editor: document, Core Image pipeline, layers, canvas and panels.
        .target(name: "PocketPhoto", dependencies: ["PocketSketch", "PocketCore"]),
        // Serves the bundled converter page to WebKit and drives it.
        .target(name: "PocketWeb", dependencies: ["PocketCore"]),
        // The menu bar app itself.
        .executableTarget(name: "Pocket", dependencies: ["PocketCore", "PocketWeb", "PocketSketch", "PocketPhoto"]),
        // The MCP server: the protocol and the tools, kept apart from its tiny command so it can be tested.
        .target(name: "PocketMCPServer", dependencies: ["PocketCore"]),
        .executableTarget(name: "PocketMCP", dependencies: ["PocketMCPServer"]),
        .testTarget(name: "PocketCoreTests", dependencies: ["PocketCore"]),
        .testTarget(name: "PocketMCPTests", dependencies: ["PocketMCPServer", "PocketCore"]),
        .testTarget(name: "PocketSketchTests", dependencies: ["PocketSketch"], exclude: ["Fixtures"]),
        .testTarget(name: "PocketPhotoTests", dependencies: ["PocketPhoto"]),
        // Layout checks for the app's own windows.
        .testTarget(name: "PocketAppTests", dependencies: ["Pocket", "PocketCore"]),
        // Loads the real built pages; skipped when they haven't been built.
        .testTarget(name: "PocketWebTests", dependencies: ["PocketWeb"]),
    ],
    swiftLanguageModes: [.v5]
)
