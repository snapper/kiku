import Foundation
import SpeakerScribeCore

// SpeakerScribe MCP server
//
// A read-only Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0).
// It reads the same JSON library the app writes, fresh on every call, so it always sees
// the latest transcripts and folders. Nothing is sent over the network.
//
// Claude Desktop config (~/Library/Application Support/Claude/claude_desktop_config.json):
//   { "mcpServers": { "speakerscribe": {
//       "command": "/Applications/SpeakerScribe.app/Contents/MacOS/speakerscribe-mcp" } } }
//
// Claude Code:
//   claude mcp add speakerscribe -- /Applications/SpeakerScribe.app/Contents/MacOS/speakerscribe-mcp

if CommandLine.arguments.contains("--version") {
    print("speakerscribe-mcp \(MCPServer.version)")
    exit(0)
}

if CommandLine.arguments.contains("--help") {
    print("""
        speakerscribe-mcp: read-only MCP server (stdio) for the SpeakerScribe transcript library.
        Library: \(LibraryPaths.root.path)  (override with SPEAKERSCRIBE_LIBRARY)
        Point your MCP client at this executable; it speaks JSON-RPC on stdin/stdout.
        """)
    exit(0)
}

let server = MCPServer()
FileHandle.standardError.write(Data("speakerscribe-mcp \(MCPServer.version) ready (library: \(LibraryPaths.root.path))\n".utf8))

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { continue }
    server.handle(line: trimmed)
}
