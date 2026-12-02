import Foundation
import PocketMCPServer

// `pocket-mcp`: Pocket's tools for AI assistants, as a Model Context Protocol server on stdin and stdout.
// Add it to Claude Code with: claude mcp add pocket -- /Applications/Pocket.app/Contents/MacOS/pocket-mcp
if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
    print("""
    pocket-mcp \(MCPServer.version): Pocket's tools for AI assistants (Model Context Protocol, stdio).
    Tools: \(MCPServer().toolNames.joined(separator: ", "))
    Add it to Claude Code: claude mcp add pocket -- "\(CommandLine.arguments[0])"
    """)
    exit(0)
}
await MCPServer().run()
