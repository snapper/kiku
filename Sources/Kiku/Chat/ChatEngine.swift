import Foundation
import KikuCore

#if canImport(FoundationModels)
import FoundationModels
#endif

// Note: Apple's FoundationModels framework has its own `Transcript` type (a model session's
// history), so this file always spells ours out as `KikuCore.Transcript`.

enum ChatAvailability: Equatable {
    case available
    case unavailable(String)
}

enum LLMError: LocalizedError {
    case unavailable(String)
    case contextTooLarge
    case blocked
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let why): return why
        case .contextTooLarge: return "That request was too large for the on-device model."
        case .blocked: return "The on-device model declined to answer this (safety guardrail)."
        case .failed(let msg): return msg
        }
    }
}

/// Answers questions about one or more transcripts using Apple's on-device language model.
///
/// The on-device model has a ~4K-token context window, so we never send whole long transcripts:
/// - short material is sent verbatim;
/// - specific questions get the most relevant passages (hybrid keyword + embedding retrieval);
/// - broad questions ("summarize", "action items") use map-reduce over cached section notes.
final class ChatEngine {

    /// Rough character budgets (~3.5 chars/token for English). Keeps the prompt well under 4K
    /// tokens while leaving room for instructions, history and the answer.
    private let contextBudget = 6_000
    private let historyBudget = 1_200
    private let sectionChars = 5_000
    /// Bump when the way summaries are built changes, so old cached ones are rebuilt.
    static let summaryVersion = 2

    /// Transcripts with any newly computed caches (section notes / summaries) filled in.
    private(set) var transcripts: [KikuCore.Transcript]
    private let status: @MainActor (String) -> Void

    init(transcripts: [KikuCore.Transcript], status: @escaping @MainActor (String) -> Void) {
        self.transcripts = transcripts
        self.status = status
    }

    // MARK: - Availability

    static var availability: ChatAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return FoundationModelsBackend.availability
        }
        #endif
        return .unavailable(
            "Chat uses Apple's on-device model, which needs macOS 26 (Tahoe) or later on Apple silicon with Apple Intelligence turned on."
        )
    }

    // MARK: - Answering

    /// `onPartial` receives the answer so far while it's being written (the whole text each time).
    func answer(
        question: String, history: [ChatMessage], onPartial: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        let started = Date()
        AppLog.info("chat", "question (\(question.count) chars) over \(transcripts.count) recording(s)")
        defer { AppLog.info("chat", "answer total: \(AppLog.seconds(since: started))") }
        do {
            return try await answer(question: question, history: history, budget: contextBudget, onPartial: onPartial)
        } catch LLMError.contextTooLarge {
            // Token counts vary by language; retry once with a much smaller context.
            await onPartial?("")
            return try await answer(
                question: question, history: history, budget: contextBudget * 55 / 100, onPartial: onPartial)
        }
    }

    // MARK: - Background preparation

    /// Room left for notes in a broad answer, whatever the chat history (see `answer`).
    private var preparedSummaryLimit: Int { contextBudget - historyBudget - 200 }

    /// Whether a recording is long enough to need notes, and they aren't ready yet.
    static func needsPreparation(_ t: KikuCore.Transcript) -> Bool {
        let engine = ChatEngine(transcripts: [t]) { _ in }
        guard t.plainText().count > engine.contextBudget else { return false }
        guard let notes = t.sectionNotes, !notes.isEmpty else { return true }
        let joined = notes.joined(separator: "\n").count
        return joined > engine.preparedSummaryLimit
            && (t.summary == nil || t.summaryVersion != summaryVersion || (t.summary?.count ?? 0) > engine.preparedSummaryLimit)
    }

    /// Write section notes (and a condensed summary if needed) ahead of time, so the first broad
    /// question about this recording is quick. `beforeEachCall` runs before every model call
    /// (to wait while a chat is answering, or to stop by throwing).
    func prepare(beforeEachCall: @escaping @MainActor () async throws -> Void) async throws {
        self.beforeEachCall = beforeEachCall
        defer { self.beforeEachCall = nil }
        guard let t = transcripts.first, t.plainText().count > contextBudget else { return }
        _ = try await condensedNotes(at: 0, limit: preparedSummaryLimit)
    }

    private var beforeEachCall: (@MainActor () async throws -> Void)?

    private func answer(
        question: String, history: [ChatMessage], budget: Int, onPartial: (@MainActor (String) -> Void)?
    ) async throws -> String {
        // The chat so far shares the model's small window with the transcript material, so it
        // comes out of the same budget (otherwise follow-up questions overflow and get less material).
        let historyText = renderHistory(history)
        let (label, material) = try await buildContext(question: question, budget: budget - historyText.count)

        var prompt = "\(label):\n\n\(material)\n\n"
        if !historyText.isEmpty { prompt += "Earlier in this chat:\n\(historyText)\n\n" }
        prompt += "Question: \(question)"

        await status("Thinking…")
        if let onPartial {
            return try await generateStreaming(instructions: Self.answerInstructions, prompt: prompt, onPartial: onPartial)
        }
        return try await generate(instructions: Self.answerInstructions, prompt: prompt)
    }

    // MARK: - Context building

    private func buildContext(question: String, budget: Int) async throws -> (String, String) {
        let full = transcripts.map { header($0) + "\n" + $0.plainText() }
        let totalChars = full.reduce(0) { $0 + $1.count }

        // 1. Everything fits: send it all.
        if totalChars <= budget {
            return ("Full transcript" + (transcripts.count > 1 ? "s" : ""), full.joined(separator: "\n\n---\n\n"))
        }

        let allPassages = transcripts.flatMap { Retriever.passages(for: $0) }
        let ranked = Retriever.rank(allPassages, query: question)

        // 2. Broad question over long material: map-reduce via cached notes.
        if Self.isBroad(question) {
            // If there are many recordings, keep only the most relevant ones.
            let maxRecordings = max(1, budget / 400)
            var orderedIDs: [UUID] = []
            for p in ranked where !orderedIDs.contains(p.transcriptID) { orderedIDs.append(p.transcriptID) }
            for t in transcripts where !orderedIDs.contains(t.id) { orderedIDs.append(t.id) }
            let chosen = Array(orderedIDs.prefix(maxRecordings))
            let perRecording = budget / chosen.count

            var parts: [String] = []
            for (n, id) in chosen.enumerated() {
                guard let idx = transcripts.firstIndex(where: { $0.id == id }) else { continue }
                if chosen.count > 1 { await status("Reading recording \(n + 1) of \(chosen.count)…") }
                let notes = try await condensedNotes(at: idx, limit: perRecording - 200)
                parts.append(header(transcripts[idx]) + "\n" + notes)
            }
            return ("Notes from the recording" + (chosen.count > 1 ? "s" : ""), parts.joined(separator: "\n\n---\n\n"))
        }

        // 3. Specific question: most relevant passages, in chronological order.
        let selected = Retriever.select(ranked, budget: budget - 400)
        var parts: [String] = []
        var lastID: UUID?
        for p in selected {
            if p.transcriptID != lastID, let t = transcripts.first(where: { $0.id == p.transcriptID }) {
                parts.append("\n" + header(t))
                lastID = p.transcriptID
            }
            parts.append("…\n" + p.text)
        }
        return ("Relevant transcript excerpts", parts.joined(separator: "\n"))
    }

    /// Section notes (map step), condensed to fit `limit` chars (reduce step). Both cached.
    private func condensedNotes(at idx: Int, limit: Int) async throws -> String {
        let notes = try await sectionNotes(at: idx)
        let joined = notes.joined(separator: "\n")
        if joined.count <= limit { return joined }

        if let summary = transcripts[idx].summary, summary.count <= limit,
           transcripts[idx].summaryVersion == Self.summaryVersion {
            return summary
        }

        await status("Condensing notes for “\(transcripts[idx].title)”…")
        var texts = notes
        var rounds = 0
        while texts.joined(separator: "\n").count > limit, rounds < 4 {
            rounds += 1
            let batches = batch(texts, maxChars: contextBudget)
            let target = max(300, limit / max(1, batches.count))
            var next: [String] = []
            for b in batches {
                next.append(
                    try await generate(
                        instructions: Self.condenseInstructions,
                        prompt: "Condense these notes to at most \(target) characters:\n\n\(b.joined(separator: "\n"))"
                    ))
            }
            texts = next
        }
        // If the model didn't shorten enough, trim every part a little rather than cutting off the
        // end of the meeting.
        let summary = Self.fairTrim(texts, limit: limit)
        transcripts[idx].summary = summary
        transcripts[idx].summaryVersion = Self.summaryVersion
        return summary
    }

    private func sectionNotes(at idx: Int) async throws -> [String] {
        if let cached = transcripts[idx].sectionNotes, !cached.isEmpty { return cached }

        let t = transcripts[idx]
        let sections = batch(Retriever.passages(for: t).map(\.text), maxChars: sectionChars)
        var notes: [String] = []
        for (i, section) in sections.enumerated() {
            await status("Reading “\(t.title)” — part \(i + 1) of \(sections.count)…")
            do {
                let note = try await generate(
                    instructions: Self.notesInstructions,
                    prompt: "\(header(t))\nSection \(i + 1) of \(sections.count):\n\n\(section.joined(separator: "\n"))"
                )
                notes.append("Part \(i + 1): " + note)
            } catch LLMError.blocked {
                AppLog.warn("chat", "notes for part \(i + 1)/\(sections.count) refused by the safety filter; skipped")
                notes.append("Part \(i + 1): (not available: Apple's safety filter declined to read this part)")
            }
        }
        transcripts[idx].sectionNotes = notes
        return notes
    }

    // MARK: - Helpers

    private func header(_ t: KikuCore.Transcript) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let speakers = t.speakerStats
            .map { "\($0.speaker.name) (\(Int(($0.share * 100).rounded()))% talk time)" }
            .joined(separator: ", ")
        return "Recording: \(t.title) — \(df.string(from: t.createdAt)), \(TimeFormat.duration(t.duration)). Speakers: \(speakers)."
    }

    private func renderHistory(_ history: [ChatMessage]) -> String {
        var lines: [String] = []
        var used = 0
        for m in history.reversed() {
            let who = m.role == .user ? "User" : "Assistant"
            let line = "\(who): \(m.text.prefix(500))"
            if used + line.count > historyBudget { break }
            lines.insert(line, at: 0)
            used += line.count
        }
        return lines.joined(separator: "\n")
    }

    private func batch(_ items: [String], maxChars: Int) -> [[String]] {
        var batches: [[String]] = []
        var current: [String] = []
        var size = 0
        for item in items {
            if size + item.count > maxChars, !current.isEmpty {
                batches.append(current)
                current = []
                size = 0
            }
            current.append(item)
            size += item.count + 1
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    /// Join `texts` within `limit` characters, giving each the same share so the whole recording
    /// stays covered (a plain prefix would drop everything after the first few parts).
    static func fairTrim(_ texts: [String], limit: Int) -> String {
        let joined = texts.joined(separator: "\n")
        guard joined.count > limit, !texts.isEmpty else { return joined }
        let share = max(40, (limit - texts.count) / texts.count)
        return texts.map { t in
            guard t.count > share else { return t }
            let cut = t.prefix(share)
            // End at a line or sentence break when there is one reasonably close.
            if let i = cut.lastIndex(where: { $0 == "\n" || $0 == "." }), cut.distance(from: cut.startIndex, to: i) > share / 2 {
                return String(cut[...i])
            }
            return String(cut) + "…"
        }.joined(separator: "\n")
    }

    static func isBroad(_ question: String) -> Bool {
        let q = question.lowercased()
        let cues = [
            "summar", "overview", "recap", "tl;dr", "tldr", "key point", "main point", "takeaway",
            "action item", "next step", "to-do", "todo", "decision", "decided", "highlights",
            "what was discussed", "what did we discuss", "what was it about", "topics", "outline",
            "minutes", "follow up", "follow-up", "agenda", "gist",
        ]
        return cues.contains { q.contains($0) }
    }

    private func generateStreaming(
        instructions: String, prompt: String, onPartial: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await AppLog.timed("chat", "streamed model call (\(prompt.count) chars)") {
                try await FoundationModelsBackend.stream(instructions: instructions, prompt: prompt, onPartial: onPartial)
            }
        }
        #endif
        throw LLMError.unavailable("On-device chat requires macOS 26 or later.")
    }

    private func generate(instructions: String, prompt: String) async throws -> String {
        try await beforeEachCall?()
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await AppLog.timed("chat", "model call (\(prompt.count) chars)") {
                try await FoundationModelsBackend.generate(instructions: instructions, prompt: prompt)
            }
        }
        #endif
        throw LLMError.unavailable("On-device chat requires macOS 26 or later.")
    }

    // MARK: - Prompts

    static let answerInstructions = """
        You are the assistant inside kiku, a private transcription app. You answer questions \
        about recorded conversations using only the transcript material included in each request. \
        Lines are formatted as "[m:ss] Speaker: text". Refer to people by their speaker names. \
        When you state something specific, cite the timestamp, for example (at 12:03). \
        If the material does not contain the answer, say you couldn't find it in the recording; never guess. \
        Be concise. Use short bullet points for lists.
        """

    static let notesInstructions = """
        You write faithful notes about one section of a recorded conversation. Using only the text given, \
        list as short bullet points: topics discussed, decisions made, action items (with who owns them), \
        open questions, and any notable numbers, dates or names. Attribute points to speakers by name and \
        include the [m:ss] timestamp where each point appears. Do not invent anything.
        """

    static let condenseInstructions = """
        You condense meeting notes. Keep decisions, action items with owners, key facts, speaker \
        attributions and timestamps. Drop repetition and small talk. Output bullet points only.
        """
}

// MARK: - Apple Foundation Models backend

#if canImport(FoundationModels)
@available(macOS 26.0, *)
enum FoundationModelsBackend {

    static var availability: ChatAvailability {
        let model = SystemLanguageModel.default
        if case .available = model.availability { return .available }
        if case .unavailable(let reason) = model.availability {
            switch reason {
            case .deviceNotEligible:
                return .unavailable("This Mac doesn't support Apple Intelligence, which powers on-device chat.")
            case .appleIntelligenceNotEnabled:
                return .unavailable("Turn on Apple Intelligence in System Settings to chat with your recordings.")
            case .modelNotReady:
                return .unavailable("Apple Intelligence is still downloading its model. Try again in a few minutes.")
            @unknown default:
                return .unavailable("The on-device language model is unavailable right now.")
            }
        }
        return .unavailable("The on-device language model is unavailable right now.")
    }

    static func generate(instructions: String, prompt: String) async throws -> String {
        // Permissive guardrails: chat transforms the user's own transcripts (notes, answers),
        // which the default filter often refuses as "likely to be unsafe".
        let session = OnDeviceModel.session(instructions: instructions, permissive: true)
        do {
            // Greedy decoding: the same question over the same material gives the same answer, and
            // the small model sticks closer to the text than with random sampling.
            let response = try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy))
            return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw OnDeviceModel.map(error)
        }
    }

    /// Same as `generate`, but reports the text so far as the model writes it.
    static func stream(
        instructions: String, prompt: String, onPartial: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let session = OnDeviceModel.session(instructions: instructions, permissive: true)
        do {
            var latest = ""
            var lastSent = Date.distantPast
            let stream = session.streamResponse(to: prompt, options: GenerationOptions(samplingMode: .greedy))
            for try await snapshot in stream {
                latest = snapshot.content
                // A few updates a second is plenty, and keeps the chat view from re-rendering per token.
                if Date().timeIntervalSince(lastSent) > 0.12 {
                    lastSent = Date()
                    let text = latest
                    await onPartial(text)
                }
            }
            let text = latest.trimmingCharacters(in: .whitespacesAndNewlines)
            await onPartial(text)
            return text
        } catch {
            throw OnDeviceModel.map(error)
        }
    }
}
#endif
