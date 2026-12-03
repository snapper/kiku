import Foundation
import KikuCore

enum ToolError: Error {
    case unknownTool(String)
}

/// Tool definitions (JSON Schema) and dispatch. Every call reloads the library from disk.
struct Tools {
    private static func prop(_ type: String, _ description: String, minimum: Int? = nil) -> [String: Any] {
        var p: [String: Any] = ["type": type, "description": description]
        if let minimum { p["minimum"] = minimum }
        return p
    }

    private static func tool(
        _ name: String, _ title: String, _ description: String,
        properties: [String: [String: Any]] = [:], required: [String] = []
    ) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        let annotations: [String: Any] = ["readOnlyHint": true, "openWorldHint": false]
        return ["name": name, "title": title, "description": description, "inputSchema": schema, "annotations": annotations]
    }

    static let definitions: [[String: Any]] = [
        tool(
            "list_folders", "List folders",
            "List the user's recording folders with recording counts and total duration."),
        tool(
            "list_recordings", "List recordings",
            "List transcribed recordings (newest first) with id, date, duration, folder and speaker names. Optionally filter by folder or by a title/speaker substring.",
            properties: [
                "folder": prop("string", "Folder name or id. Use \"unfiled\" for recordings not in a folder. Omit for all."),
                "query": prop("string", "Case-insensitive substring of a title or speaker name."),
                "limit": prop("integer", "Maximum results (default 50).", minimum: 1),
            ]),
        tool(
            "search_transcripts", "Search transcripts",
            "Find the passages most relevant to a question or topic across recordings (keyword + semantic search). Returns speaker-attributed excerpts with timestamps and recording ids.",
            properties: [
                "query": prop("string", "What to look for, in natural language or keywords."),
                "folder": prop("string", "Restrict to a folder (name or id, or \"unfiled\")."),
                "limit": prop("integer", "Number of passages (default 8).", minimum: 1),
            ],
            required: ["query"]),
        tool(
            "get_transcript", "Get transcript",
            "Get the speaker-attributed transcript of a recording as \"[m:ss] Speaker: text\" lines. Long transcripts are paginated: follow the offset given at the end. Optionally restrict to a time window.",
            properties: [
                "recording": prop("string", "Recording id (preferred) or title."),
                "start_seconds": prop("number", "Only include speech after this time."),
                "end_seconds": prop("number", "Only include speech before this time."),
                "offset": prop("integer", "Character offset for pagination (default 0).", minimum: 0),
                "max_chars": prop("integer", "Maximum characters to return (default 40000).", minimum: 1000),
            ],
            required: ["recording"]),
        tool(
            "get_insights", "Get session insights",
            "Analytics and coaching for one recording: talk time and balance, pace, questions, interruptions, filler words, tone over time, hot topics, and rule-based coaching for the session type (e.g. workshop, client call). Counts come from the transcript; tone is estimated on-device.",
            properties: ["recording": prop("string", "Recording id (preferred) or title.")],
            required: ["recording"]),
        tool(
            "get_trends", "Get folder trends",
            "How the user (and each participant) changed across a folder's recordings, in recording-date order: talk share, pace, questions, longest monologue, filler words, interruptions and tone against the session type's targets, plus participation per person and highlights such as someone going quiet.",
            properties: ["folder": prop("string", "Folder name or id (or \"unfiled\").")],
            required: ["folder"]),
        tool(
            "get_recording_info", "Get recording info",
            "Metadata for one recording: date, duration, folder, source file, per-speaker talk time, and any summary/notes already generated in the app.",
            properties: ["recording": prop("string", "Recording id (preferred) or title.")],
            required: ["recording"]),
    ]

    func call(_ name: String, arguments a: [String: Any]) throws -> String {
        let tools = LibraryTools(library: .load())
        switch name {
        case "list_folders":
            return tools.listFolders()
        case "list_recordings":
            return try tools.listRecordings(folder: string(a["folder"]), query: string(a["query"]), limit: int(a["limit"]) ?? 50)
        case "search_transcripts":
            return try tools.search(string(a["query"]) ?? "", folder: string(a["folder"]), limit: int(a["limit"]) ?? 8)
        case "get_transcript":
            return try tools.transcriptText(
                try required(a, "recording"),
                start: double(a["start_seconds"]),
                end: double(a["end_seconds"]),
                offset: int(a["offset"]) ?? 0,
                maxChars: int(a["max_chars"]) ?? 40_000
            )
        case "get_insights":
            // The app's "Your name" setting, so "you" is recognised the same way as in the app.
            let defaults = UserDefaults(suiteName: "com.tincrane.kiku")
            return try tools.insightsReport(
                try required(a, "recording"), myName: defaults?.string(forKey: "myName"),
                // Hot topics you've hidden or renamed in the app.
                hiddenTopics: defaults?.string(forKey: TopicFilter.hiddenKey) ?? "",
                topicRenames: defaults?.string(forKey: TopicFilter.renamesKey) ?? "")
        case "get_trends":
            let myName = UserDefaults(suiteName: "com.tincrane.kiku")?.string(forKey: "myName")
            return try tools.trendsReport(folder: try required(a, "folder"), myName: myName)
        case "get_recording_info":
            return try tools.recordingInfo(try required(a, "recording"))
        default:
            throw ToolError.unknownTool(name)
        }
    }

    // MARK: - Argument helpers (JSONSerialization yields NSNumber / String)

    private func string(_ v: Any?) -> String? {
        guard let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }

    private func int(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private func double(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private func required(_ a: [String: Any], _ key: String) throws -> String {
        guard let s = string(a[key]) else { throw LibraryToolError.invalidArgument("Missing required argument: \(key)") }
        return s
    }
}
