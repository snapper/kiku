import Foundation

/// One point in an AI-written debrief.
public struct AIPoint: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String
    /// An exact quote from the transcript supporting the point (verified; nil if none or invented).
    public var quote: String?
    /// Where the evidence is, in seconds.
    public var at: Double?

    public init(title: String, detail: String, quote: String? = nil, at: Double? = nil) {
        self.title = title
        self.detail = detail
        self.quote = quote
        self.at = at
    }
}

/// A short, personal debrief written by Apple's on-device model from the session's metrics and
/// transcript excerpts.
public struct AIDebrief: Codable, Hashable, Sendable {
    public var summary: String
    public var strengths: [AIPoint]
    public var improvements: [AIPoint]
    public var tryNext: String
    public var generatedAt: Date

    public init(summary: String, strengths: [AIPoint], improvements: [AIPoint], tryNext: String, generatedAt: Date = Date()) {
        self.summary = summary
        self.strengths = strengths
        self.improvements = improvements
        self.tryNext = tryNext
        self.generatedAt = generatedAt
    }
}

public enum MoodLabel: String, Codable, CaseIterable, Sendable {
    case enthusiasm, agreement, neutral, confusion, concern, frustration
    /// Apple's safety filter declined to read this section, so it has no label.
    case skipped

    public var label: String { self == .skipped ? "Not labelled" : rawValue.capitalized }

    /// The labels the model may choose from.
    public static var choices: [MoodLabel] { allCases.filter { $0 != .skipped } }
}

/// The mood of one section of the conversation, labelled by the on-device model.
public struct MoodSection: Codable, Hashable, Sendable, Identifiable {
    public var start: Double
    public var end: Double
    public var mood: MoodLabel
    public var note: String
    public var id: Double { start }

    public init(start: Double, end: Double, mood: MoodLabel, note: String) {
        self.start = start
        self.end = end
        self.mood = mood
        self.note = note
    }
}

/// Builds the prompts for AI coaching. Pure and testable; the model call lives in the app.
public enum AICoachingPrompt {

    /// Changes whenever something the AI output depends on changes, so stale results are flagged.
    public static func analysisKey(_ t: Transcript, sessionType: SessionType, meKey: String?) -> String {
        let speakers = t.speakers.map { "\($0.id)=\($0.name)" }.joined(separator: ",")
        return "\(sessionType.rawValue)|\(meKey ?? "")|\(speakers)|\(t.utterances.count)"
    }

    public static let debriefInstructions = """
        You are a warm, direct communication coach. You write a short debrief of one recorded session \
        for the person being coached, addressed to them as "you" (or to the facilitator of a group if \
        no single person is named). Base every point only on the metrics, observations and transcript \
        excerpts provided; never invent events or quotes. Be specific: name the moment, cite its [m:ss] \
        timestamp, and for things to work on give an example of what they could say instead. Prefer the \
        few points that matter most over a long list. Keep the tone encouraging and practical.
        """

    public static let moodInstructions = """
        You read one section of a recorded conversation and judge its overall mood from what people \
        say and how they respond to each other. Choose the single best label from: enthusiasm, \
        agreement, neutral, confusion, concern, frustration. Use "neutral" for ordinary, \
        matter-of-fact discussion. Base your judgement only on the text given. Reply with one line \
        in exactly this form: label: one short sentence saying who and about what.
        """

    /// The debrief prompt: who's being coached, key metrics, rule-based observations, and short
    /// excerpts around the moments that matter, kept within `budget` characters.
    public static func debriefPrompt(_ t: Transcript, _ i: SessionInsights, budget: Int = 6_000) -> String {
        func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }

        var header = "Session: \(t.title) (\(i.sessionType.label), \(TimeFormat.duration(i.duration)))\n"
        if let key = i.focusKeys.first, let name = t.speaker(key)?.name {
            header += key == i.meKey
                ? "Coach: \(name), who is the person you are writing to.\n"
                : "Coach: \(name) (the presenter).\n"
        } else {
            header += "Coach: the group as a whole (no single person is marked as \"you\").\n"
        }
        header += "Goal for this kind of session: \(i.sessionType.summary)\n\n"

        var metrics = "Metrics:\n"
        for s in i.speakers where s.talkTime > 0 {
            var line = "- \(s.speaker.name)\(s.id == i.meKey ? " (you)" : ""): \(pct(s.share)) of talk time, \(s.turns) turns"
            if let wpm = s.wordsPerMinute { line += ", \(Int(wpm)) words/min" }
            if let longest = s.longestTurn { line += ", longest turn \(TimeFormat.duration(longest.duration)) at \(TimeFormat.clock(longest.start))" }
            line += ", \(s.questions) questions, \(s.fillers) filler words, cut in \(s.interruptionsMade)×"
            metrics += line + "\n"
        }
        if let balance = i.balance { metrics += "- Balance of talk time: \(Int((balance * 100).rounded()))/100\n" }

        var observations = ""
        if !i.tips.isEmpty {
            observations = "Observations from the numbers:\n"
            for tip in i.tips {
                observations += "- \(tip.title)\(tip.at.map { " [\(TimeFormat.clock($0))]" } ?? ""): \(tip.detail)\n"
            }
        }

        var prompt = header + metrics + "\n" + observations
        let task = "\nWrite the debrief."
        var remaining = budget - prompt.count - task.count - 40
        guard remaining > 300 else { return String((prompt + task).prefix(budget)) }

        // Evidence moments, most useful first; overlapping windows are skipped.
        var moments: [Double] = i.tips.compactMap(\.at)
        let focus = Set(i.focusKeys)
        moments += t.utterances.filter { focus.contains($0.speakerKey) && $0.text.contains("?") }.prefix(3).map(\.start)
        if let first = t.utterances.first { moments.append(first.start) }
        if let last = t.utterances.last { moments.append(max(0, last.end - 45)) }

        var excerpts = "Transcript excerpts:\n"
        var covered: [ClosedRange<Double>] = []
        for m in moments {
            let window = (m - 15)...(m + 45)
            if covered.contains(where: { $0.overlaps(window) }) { continue }
            let text = excerpt(t, window: window, maxChars: 700)
            guard !text.isEmpty, text.count + 8 <= remaining else { continue }
            excerpts += "…\n" + text + "\n"
            remaining -= text.count + 8
            covered.append(window)
        }
        if !covered.isEmpty { prompt += "\n" + excerpts }
        return prompt + task
    }

    /// Splits the transcript into at most `maxSections` sections of a size the model can read.
    /// Splits the recording into at most `maxSections` equal stretches of time (at least ~90 s
    /// each). A stretch with more talk than `maxChars` sends the model an even sample of its
    /// lines rather than becoming more sections, so a 3-hour recording is still ~12 model calls.
    public static func moodSections(_ t: Transcript, maxSections: Int = 12, maxChars: Int = 2_500)
        -> [(start: Double, end: Double, text: String)]
    {
        guard !t.utterances.isEmpty, maxSections > 0 else { return [] }
        let duration = max(t.duration, t.utterances.last?.end ?? 0, 1)
        let count = min(maxSections, max(1, Int((duration / 90).rounded(.up))))
        let size = duration / Double(count)

        var buckets = [[Utterance]](repeating: [], count: count)
        for u in t.utterances {
            buckets[min(count - 1, max(0, Int(u.start / size)))].append(u)
        }
        return buckets.compactMap { group in
            guard let first = group.first, let last = group.last else { return nil }
            let lines = group.map { "[\(TimeFormat.clock($0.start))] \(t.speakerName($0.speakerKey)): \($0.text)" }
            return (first.start, last.end, fit(lines, maxChars: maxChars))
        }
    }

    /// All lines if they fit; otherwise an evenly spaced sample of them, trimmed to `maxChars`.
    static func fit(_ lines: [String], maxChars: Int) -> String {
        let all = lines.joined(separator: "\n")
        if all.count <= maxChars { return all }
        let step = Int((Double(all.count) / Double(maxChars)).rounded(.up))
        var out = ""
        for (i, line) in lines.enumerated() where i % step == 0 {
            let piece = String(line.prefix(400))
            if out.count + piece.count + 1 > maxChars { break }
            out += (out.isEmpty ? "" : "\n") + piece
        }
        return out
    }

    public static func moodPrompt(section text: String, sessionType: SessionType) -> String {
        "This is part of a \(sessionType.label.lowercased()).\n\nSection:\n\(text)\n\nWhat is its overall mood? Answer as \"label: reason\"."
    }

    /// Reads a "label: reason" reply. Finds the label even with extra words, capitals or markup
    /// around it; falls back to neutral (keeping the reply as the reason) if none is named.
    public static func parseMood(_ reply: String) -> (MoodLabel, String) {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        // The label the reply names first.
        let found = MoodLabel.choices
            .compactMap { label in lower.range(of: label.rawValue).map { (label, $0.lowerBound) } }
            .min { $0.1 < $1.1 }
        var reason = text
        if let colon = text.firstIndex(of: ":"), text.distance(from: text.startIndex, to: colon) <= 20 {
            reason = String(text[text.index(after: colon)...])
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "*-–—:,.\""))
        reason = reason.trimmingCharacters(in: separators)
        // Replies like "neutral – discussion of…" repeat the label; drop it from the reason.
        if let label = found?.0, reason.lowercased().hasPrefix(label.rawValue) {
            reason = String(reason.dropFirst(label.rawValue.count)).trimmingCharacters(in: separators)
        }
        if let first = reason.first { reason = first.uppercased() + reason.dropFirst() }
        if !reason.isEmpty, !".!?".contains(reason.last!) { reason += "." }
        return (found?.0 ?? .neutral, String(reason.prefix(240)))
    }

    /// Lines of the transcript overlapping `window`, trimmed to `maxChars`.
    static func excerpt(_ t: Transcript, window: ClosedRange<Double>, maxChars: Int) -> String {
        var out = ""
        for u in t.utterances where u.end >= window.lowerBound && u.start <= window.upperBound {
            let line = "[\(TimeFormat.clock(u.start))] \(t.speakerName(u.speakerKey)): \(u.text)\n"
            if out.count + line.count > maxChars {
                let room = maxChars - out.count
                if room > 40 { out += String(line.prefix(room - 1)) + "…\n" }
                break
            }
            out += line
        }
        return out.trimmingCharacters(in: .newlines)
    }

    /// A quote the model gave, kept only if it really appears in the transcript (ignoring case,
    /// punctuation and spacing); otherwise nil.
    public static func verifiedQuote(_ quote: String, in t: Transcript) -> String? {
        let cleaned = quote.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’\n"))
        guard cleaned.count >= 8 else { return nil }
        func normalise(_ s: String) -> String {
            s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
                .split(separator: " ").joined(separator: " ")
        }
        let needle = normalise(cleaned)
        guard !needle.isEmpty else { return nil }
        return normalise(t.plainText(includeTimestamps: false)).contains(needle) ? cleaned : nil
    }
}

extension TimeFormat {
    /// "12:03", "[1:02:05]" -> seconds; nil if it isn't a clock time.
    public static func parseClock(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: CharacterSet(charactersIn: " []()")).split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ (0..<60).contains($0) }) else { return nil }
        return Double(numbers.reduce(0) { $0 * 60 + $1 })
    }
}
