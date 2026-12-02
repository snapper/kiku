import Foundation
import KikuCore

// kiku MCP server
//
// A read-only Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0).
// It reads the same JSON library the app writes, fresh on every call, so it always sees
// the latest transcripts and folders. Nothing is sent over the network.
//
// Claude Desktop config (~/Library/Application Support/Claude/claude_desktop_config.json):
//   { "mcpServers": { "kiku": {
//       "command": "/Applications/kiku.app/Contents/MacOS/kiku-mcp" } } }
//
// Claude Code:
//   claude mcp add kiku -- /Applications/kiku.app/Contents/MacOS/kiku-mcp

if CommandLine.arguments.contains("--version") {
    print("kiku-mcp \(MCPServer.version)")
    exit(0)
}

if CommandLine.arguments.contains("--help") {
    print("""
        kiku-mcp: read-only MCP server (stdio) for the kiku transcript library.
        Library: \(LibraryPaths.root.path)  (override with KIKU_LIBRARY)
        Point your MCP client at this executable; it speaks JSON-RPC on stdin/stdout.
        """)
    exit(0)
}

let server = MCPServer()
FileHandle.standardError.write(Data("kiku-mcp \(MCPServer.version) ready (library: \(LibraryPaths.root.path))\n".utf8))

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { continue }
    server.handle(line: trimmed)
}
