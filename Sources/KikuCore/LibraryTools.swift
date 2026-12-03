import Foundation

public enum LibraryToolError: LocalizedError, Equatable {
    case notFound(String)
    case ambiguous(String, [String])
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let what): return "No match for \(what). Use list_recordings or list_folders to see what exists."
        case .ambiguous(let what, let options):
            return "“\(what)” matches several items; pass one of these ids instead:\n" + options.joined(separator: "\n")
        case .invalidArgument(let msg): return msg
        }
    }
}

/// Text-producing queries over the transcript library, used by the MCP server.
/// Pure functions of a `LibrarySnapshot` so they are easy to test.
public struct LibraryTools {
    public var library: LibrarySnapshot

    public init(library: LibrarySnapshot) {
        self.library = library
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    // MARK: - Resolution

    /// Accepts a folder id or (case-insensitive) name. "unfiled" means no folder.
    public func resolveFolder(_ ref: String) throws -> Folder? {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if r.lowercased() == "unfiled" || r.lowercased() == "none" { return nil }
        if let id = UUID(uuidString: r), let f = library.folder(id) { return f }
        let exact = library.folders.filter { $0.name.caseInsensitiveCompare(r) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        let partial = library.folders.filter { $0.name.localizedCaseInsensitiveContains(r) }
        if partial.count == 1 { return partial[0] }
        if partial.isEmpty { throw LibraryToolError.notFound("folder “\(r)”") }
        throw LibraryToolError.ambiguous(r, partial.map { "\($0.id.uuidString)  \($0.name)" })
    }

    /// Accepts a recording id or (case-insensitive) title.
    public func resolveRecording(_ ref: String) throws -> Transcript {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if let id = UUID(uuidString: r), let t = library.transcripts.first(where: { $0.id == id }) { return t }
        let exact = library.transcripts.filter { $0.title.caseInsensitiveCompare(r) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        let candidates = exact.isEmpty ? library.transcripts.filter { $0.title.localizedCaseInsensitiveContains(r) } : exact
        if candidates.count == 1 { return candidates[0] }
        if candidates.isEmpty { throw LibraryToolError.notFound("recording “\(r)”") }
        throw LibraryToolError.ambiguous(r, candidates.prefix(20).map { "\($0.id.uuidString)  \($0.title)" })
    }

    /// nil folder argument = whole library; "unfiled" = recordings without a folder.
    public func scope(folder: String?) throws -> [Transcript] {
        guard let folder, !folder.isEmpty else { return library.transcripts }
        let f = try resolveFolder(folder)
        return library.transcripts(inFolder: f?.id)
    }

    // MARK: - Tools

    public func listFolders() -> String {
        var lines = ["\(library.folders.count) folder(s):"]
        for f in library.folders {
            let items = library.transcripts(inFolder: f.id)
            let total = items.reduce(0) { $0 + $1.duration }
            lines.append("- \(f.name)  (id: \(f.id.uuidString), \(items.count) recording(s), \(TimeFormat.duration(total)))")
        }
        let unfiled = library.transcripts(inFolder: nil).count
        lines.append("- Unfiled  (\(unfiled) recording(s); pass folder: \"unfiled\")")
        return lines.joined(separator: "\n")
    }

    public func listRecordings(folder: String?, query: String?, limit: Int) throws -> String {
        var items = try scope(folder: folder)
        if let q = query?.trimmingCharacters(in: .whitespaces), !q.isEmpty {
            items = items.filter { t in
                t.title.localizedCaseInsensitiveContains(q)
                    || t.speakers.contains { $0.name.localizedCaseInsensitiveContains(q) }
            }
        }
        let shown = items.prefix(max(1, limit))
        var lines = ["\(items.count) recording(s)\(items.count > shown.count ? ", showing \(shown.count)" : ""), newest first:"]
        for t in shown { lines.append("- " + summaryLine(t)) }
        return lines.joined(separator: "\n")
    }

    public func recordingInfo(_ ref: String) throws -> String {
        let t = try resolveRecording(ref)
        var lines = [
            "# \(t.title)",
            "id: \(t.id.uuidString)",
            "date: \(Self.dateFormatter.string(from: t.createdAt))",
            "duration: \(TimeFormat.duration(t.duration))",
            "folder: \(library.folder(t.folderID)?.name ?? "Unfiled")",
            "source file: \(t.sourcePath)",
            "transcribed with: \(t.modelName)",
            "",
            "Speakers:",
        ]
        for s in t.speakerStats {
            lines.append("- \(s.speaker.name): \(TimeFormat.duration(s.talkTime)) (\(Int((s.share * 100).rounded()))%), \(s.wordCount) words")
        }
        if let summary = t.summary, !summary.isEmpty {
            lines += ["", "Cached summary (generated in the app):", summary]
        } else if let notes = t.sectionNotes, !notes.isEmpty {
            lines += ["", "Cached notes (generated in the app):"] + notes
        }
        return lines.joined(separator: "\n")
    }

    /// Transcript text, optionally limited to a time window, paginated by characters.
    public func transcriptText(_ ref: String, start: Double?, end: Double?, offset: Int, maxChars: Int) throws -> String {
        let t = try resolveRecording(ref)
        guard offset >= 0, maxChars > 0 else { throw LibraryToolError.invalidArgument("offset must be ≥ 0 and max_chars > 0") }
        let body = t.plainText(from: start, to: end)
        let header = "# \(t.title)\n\(TimeFormat.duration(t.duration)) · speakers: \(t.speakers.map(\.name).joined(separator: ", ")) · id: \(t.id.uuidString)\n\n"

        guard offset < max(body.count, 1) else {
            return header + "(offset \(offset) is past the end; transcript is \(body.count) characters)"
        }
        let startIndex = body.index(body.startIndex, offsetBy: offset)
        let endIndex = body.index(startIndex, offsetBy: maxChars, limitedBy: body.endIndex) ?? body.endIndex
        var text = String(body[startIndex..<endIndex])
        var consumed = text.count
        // Don't cut a line in half if we can avoid it (skip the newline itself next time).
        if endIndex < body.endIndex, let lastNewline = text.lastIndex(of: "\n"),
           text.distance(from: text.startIndex, to: lastNewline) > maxChars / 2 {
            text = String(text[..<lastNewline])
            consumed = text.count + 1
        }
        let nextOffset = offset + consumed
        var result = header + (body.isEmpty ? "(no speech in this range)" : text)
        if nextOffset < body.count {
            result += "\n\n[truncated: \(body.count - nextOffset) more characters. Call get_transcript again with offset=\(nextOffset).]"
        }
        return result
    }

    /// How you and the other participants are changing across a folder, as Markdown.
    public func trendsReport(folder ref: String, myName: String?, toneScorer: ((String) -> Double?)? = nil) throws -> String {
        let folder = try resolveFolder(ref)
        let items = library.transcripts(inFolder: folder?.id)
        guard !items.isEmpty else { throw LibraryToolError.notFound("recordings in that folder") }
        let trends = TrendsEngine.compute(
            items, folder: folder, myName: myName,
            mePersonID: LibrarySnapshot.loadPeople().first(where: \.isMe)?.id, toneScorer: toneScorer)
        return TrendsReport.markdown(folderName: folder?.name ?? "Unfiled", trends)
    }

    /// Analytics and coaching for one recording, as Markdown (see `InsightsReport`).
    public func insightsReport(
        _ ref: String, myName: String?, hiddenTopics: String = "", topicRenames: String = "",
        toneScorer: ((String) -> Double?)? = nil
    ) throws -> String {
        let t = try resolveRecording(ref)
        let folder = library.folder(t.folderID)
        let insights = InsightsEngine.analyze(
            t, sessionType: t.effectiveSessionType(folder: folder),
            meKey: t.resolvedMeKey(myName: myName, mePersonID: LibrarySnapshot.loadPeople().first(where: \.isMe)?.id),
            corpus: library.transcripts, toneScorer: toneScorer,
            topicFilter: TopicFilter.forRecording(t, hiddenText: hiddenTopics, renamesText: topicRenames))
        return InsightsReport.markdown(t, insights)
    }

    public func search(_ query: String, folder: String?, limit: Int) throws -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw LibraryToolError.invalidArgument("query must not be empty") }
        let items = try scope(folder: folder)
        let passages = items.flatMap { Retriever.passages(for: $0, targetChars: 700) }
        let ranked = Retriever.rank(passages, query: q).prefix(max(1, limit))
        guard !ranked.isEmpty else { return "No transcripts to search." }

        var out = ["Top \(ranked.count) passage(s) for “\(q)” across \(items.count) recording(s):"]
        for p in ranked {
            out.append("\n## \(p.transcriptTitle) — \(TimeFormat.clock(p.start))–\(TimeFormat.clock(p.end))  (recording id: \(p.transcriptID.uuidString))\n\(p.text)")
        }
        return out.joined(separator: "\n")
    }

    private func summaryLine(_ t: Transcript) -> String {
        let folder = library.folder(t.folderID)?.name ?? "Unfiled"
        return "\(t.title)  | id: \(t.id.uuidString) | \(Self.dateFormatter.string(from: t.createdAt)) | \(TimeFormat.duration(t.duration)) | folder: \(folder) | speakers: \(t.speakers.map(\.name).joined(separator: ", "))"
    }
}
