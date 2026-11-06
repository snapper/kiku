import Foundation

/// Minimal MCP (JSON-RPC 2.0 over stdio) implementation: lifecycle, ping and tools.
final class MCPServer {
    static let version = "0.2.0"
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let tools = Tools()

    func handle(line: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data)
        else {
            send(error: -32700, message: "Parse error", id: NSNull())
            return
        }
        if let batch = json as? [[String: Any]] {
            batch.forEach(handle(message:))  // older protocol revisions allowed batches
        } else if let message = json as? [String: Any] {
            handle(message: message)
        } else {
            send(error: -32600, message: "Invalid Request", id: NSNull())
        }
    }

    private func handle(message: [String: Any]) {
        let id = message["id"]  // absent for notifications
        guard let method = message["method"] as? String else {
            return  // a response to something we never send; ignore
        }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let version = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
                ?? Self.supportedProtocolVersions[0]
            let capabilities: [String: Any] = ["tools": ["listChanged": false]]
            let serverInfo: [String: Any] = ["name": "speakerscribe", "title": "SpeakerScribe", "version": Self.version]
            reply(id, [
                "protocolVersion": version,
                "capabilities": capabilities,
                "serverInfo": serverInfo,
                "instructions": """
                    Access to the user's locally transcribed recordings from the SpeakerScribe Mac app. \
                    Each transcript has speaker-attributed lines with [m:ss] timestamps. Recordings can be \
                    organised into folders. Start with list_folders / list_recordings or search_transcripts, \
                    then fetch text with get_transcript. Cite recording titles and timestamps in answers.
                    """,
            ])

        case "notifications/initialized", "notifications/cancelled", "notifications/roots/list_changed":
            return

        case "ping":
            reply(id, [:])

        case "tools/list":
            reply(id, ["tools": Tools.definitions])

        case "tools/call":
            guard let name = params["name"] as? String else {
                send(error: -32602, message: "Missing tool name", id: id)
                return
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try tools.call(name, arguments: arguments)
                let content: [[String: Any]] = [["type": "text", "text": text]]
                reply(id, ["content": content, "isError": false])
            } catch ToolError.unknownTool(let name) {
                send(error: -32602, message: "Unknown tool: \(name)", id: id)
            } catch {
                // Tool execution errors are reported in-band so the model can recover.
                let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                let content: [[String: Any]] = [["type": "text", "text": message]]
                reply(id, ["content": content, "isError": true])
            }

        default:
            if id != nil { send(error: -32601, message: "Method not found: \(method)", id: id) }
        }
    }

    // MARK: - Output

    private func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id else { return }
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(error code: Int, message: String, id: Any?) {
        let error: [String: Any] = ["code": code, "message": message]
        write(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": error])
    }

    private func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return
        }
        data.append(0x0A)  // newline-delimited; JSONSerialization never emits raw newlines
        FileHandle.standardOutput.write(data)
    }
}
