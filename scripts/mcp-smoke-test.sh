#!/usr/bin/env bash
# Sends a handful of MCP requests to speakerscribe-mcp and prints the responses.
# Usage: scripts/mcp-smoke-test.sh [path-to-speakerscribe-mcp]
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="${1:-}"
if [[ -z "$BIN" ]]; then
  swift build -c release --product speakerscribe-mcp >/dev/null
  BIN="$(swift build -c release --show-bin-path)/speakerscribe-mcp"
fi

printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke-test","version":"1.0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_folders","arguments":{}}}' \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_recordings","arguments":{"limit":5}}}' \
  | "$BIN" | while IFS= read -r line; do
      if command -v python3 >/dev/null; then echo "$line" | python3 -m json.tool; else echo "$line"; fi
      echo
    done
