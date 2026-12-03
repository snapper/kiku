import Foundation
import NaturalLanguage

/// A point in the recording with a length, e.g. a long monologue or silence.
public struct Moment: Sendable, Hashable {
    public var start: Double
    public var duration: Double

    public init(start: Double, duration: Double) {
        self.start = start
        self.duration = duration
    }
}

public struct SpeakerInsight: Identifiable, Sendable {
    public var speaker: Speaker
    public var talkTime: Double
    public var share: Double
    public var turns: Int
    public var words: Int
    /// nil when there's too little speech to measure pace reliably.
    public var wordsPerMinute: Double?
    public var averageTurn: Double
    public var longestTurn: Moment?
    public var questions: Int
    public var fillers: Int
    public var hedges: Int
    public var interruptionsMade: Int
    public var interruptionsReceived: Int
    public var firstInterruption: Double?
    /// Average tone of their wording, -1 (negative) … +1 (positive); nil if not measured.
    public var tone: Double?

    public var id: String { speaker.id }
    public var fillersPer100Words: Double { words > 0 ? Double(fillers) * 100 / Double(words) : 0 }
    public var hedgesPer100Words: Double { words > 0 ? Double(hedges) * 100 / Double(words) : 0 }
}

/// One continuous stretch of a speaker talking (for the "who spoke when" timeline).
public struct TimelineSegment: Identifiable, Sendable, Hashable {
    public var speakerKey: String
    public var start: Double
    public var end: Double
    public var id: String { "\(speakerKey)@\(start)" }
}

/// Average tone in one time slice of the recording.
public struct TonePoint: Identifiable, Sendable, Hashable {
    public var start: Double
    public var end: Double
    public var value: Double
    public var time: Double { (start + end) / 2 }
    public var id: Double { start }
}

public struct Topic: Identifiable, Sendable, Hashable {
    /// As shown (after any rename).
    public var phrase: String
    public var mentions: Int
    public var firstMention: Double
    public var speakerKeys: [String]
    /// As found in the transcript (what hiding and renaming act on, and what to search for).
    public var originalPhrase: String
    public var id: String { originalPhrase }

    public init(phrase: String, mentions: Int, firstMention: Double, speakerKeys: [String], originalPhrase: String? = nil) {
        self.phrase = phrase
        self.mentions = mentions
        self.firstMention = firstMention
        self.speakerKeys = speakerKeys
        self.originalPhrase = originalPhrase ?? phrase
    }
}

/// Topics you've hidden or renamed (per recording and/or everywhere).
public struct TopicFilter: Sendable, Hashable {
    /// Lower-cased words or phrases never shown as topics. A hidden single word also hides any
    /// phrase containing it ("acme" hides "acme project").
    public var hidden: Set<String>
    /// Lower-cased phrase -> how to show it.
    public var renames: [String: String]

    public init(hidden: Set<String> = [], renames: [String: String] = [:]) {
        self.hidden = Set(hidden.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        self.renames = Dictionary(
            renames.map { ($0.key.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), $0.value) },
            uniquingKeysWith: { a, _ in a })
    }

    public func hides(_ phrase: String) -> Bool {
        let p = phrase.lowercased()
        let words = Set(p.split(separator: " ").map(String.init))
        return hidden.contains { h in p == h || (h.contains(" ") ? p.contains(h) : words.contains(h)) }
    }

    public func display(_ phrase: String) -> String { renames[phrase.lowercased()] ?? phrase }

    /// Settings keys (the app's defaults domain; the MCP server reads the same ones).
    public static let hiddenKey = "hiddenTopics"
    public static let renamesKey = "topicRenames"

    /// The filter for one recording: hidden everywhere, plus hidden in this recording, plus renames.
    public static func forRecording(_ t: Transcript, hiddenText: String, renamesText: String) -> TopicFilter {
        TopicFilter(hidden: list(hiddenText).union((t.hiddenTopics ?? []).map { $0.lowercased() }),
                    renames: renames(renamesText))
    }

    /// Parse "original = shown" lines.
    public static func renames(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let from = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let to = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if !from.isEmpty, !to.isEmpty { out[from] = to }
        }
        return out
    }

    /// Write renames back as sorted "original = shown" lines.
    public static func renamesText(_ renames: [String: String]) -> String {
        renames.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(separator: "\n")
    }

    /// Write a hidden list back as sorted lines.
    public static func listText(_ items: Set<String>) -> String { items.sorted().joined(separator: "\n") }

    /// Parse the newline-separated list kept in settings.
    public static func list(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }
}

public struct CoachingTip: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable { case strength, improve, note }

    public var kind: Kind
    public var title: String
    public var detail: String
    /// Where in the recording the evidence is, if anywhere specific.
    public var at: Double?
    public var id: String { kind.rawValue + title }
}

public struct SessionInsights: Sendable {
    public var sessionType: SessionType
    public var meKey: String?
    /// Who the coaching is about (you, or the presenter in a presentation).
    public var focusKeys: [String]
    public var duration: Double
    public var speechTime: Double
    public var silenceShare: Double
    public var longestSilence: Moment?
    /// 0 = one voice did all the talking, 1 = perfectly even. nil with fewer than 2 speakers.
    public var balance: Double?
    public var questions: Int
    public var interruptions: Int
    public var turnsPerMinute: Double
    /// Sorted by talk time, most first.
    public var speakers: [SpeakerInsight]
    public var timeline: [TimelineSegment]
    public var tone: [TonePoint]
    public var overallTone: Double?
    public var topics: [Topic]
    public var tips: [CoachingTip]

    public func speaker(_ key: String) -> SpeakerInsight? { speakers.first { $0.id == key } }
}

/// Computes session analytics from a transcript. Everything is on-device: counts and timings
/// from the transcript, tone from Apple's NaturalLanguage sentiment model, topics from
/// NaturalLanguage part-of-speech tagging.
public enum InsightsEngine {

    /// - Parameters:
    ///   - corpus: other recordings, used to tell this session's distinctive topics apart from
    ///     words that come up everywhere.
    ///   - toneScorer: returns -1…1 for a piece of text. Defaults to NaturalLanguage sentiment;
    ///     pass `{ _ in nil }` to skip tone.
    public static func analyze(
        _ t: Transcript,
        sessionType: SessionType,
        meKey: String?,
        corpus: [Transcript] = [],
        toneScorer: ((String) -> Double?)? = nil,
        includeTopics: Bool = true,
        topicFilter: TopicFilter = TopicFilter()
    ) -> SessionInsights {
        let scorer = toneScorer ?? NaturalLanguageTone.makeScorer()
        let utterances = t.utterances.sorted { $0.start < $1.start }
        let duration = max(t.duration, utterances.last?.end ?? 0)

        // Per-speaker accumulators.
        var talk: [String: Double] = [:], turns: [String: Int] = [:], words: [String: Int] = [:]
        var questions: [String: Int] = [:], fillers: [String: Int] = [:], hedges: [String: Int] = [:]
        var longest: [String: Moment] = [:]
        var toneSum: [String: Double] = [:], toneWeight: [String: Double] = [:]
        var made: [String: Int] = [:], received: [String: Int] = [:], firstInterruption: [String: Double] = [:]
        var scored: [(start: Double, value: Double, weight: Double)] = []

        for (i, u) in utterances.enumerated() {
            let key = u.speakerKey
            let length = max(0, u.end - u.start)
            let tokens = TextCounts.tokens(u.text)
            let wordCount = u.words.isEmpty ? tokens.count : u.words.count

            talk[key, default: 0] += length
            words[key, default: 0] += wordCount
            questions[key, default: 0] += u.text.filter { $0 == "?" }.count
            fillers[key, default: 0] += TextCounts.count(TextCounts.fillers, in: tokens)
            hedges[key, default: 0] += TextCounts.count(TextCounts.hedges, in: tokens)
            if length > (longest[key]?.duration ?? -1) { longest[key] = Moment(start: u.start, duration: length) }

            // A turn starts whenever the speaker changes.
            if i == 0 || utterances[i - 1].speakerKey != key { turns[key, default: 0] += 1 }

            // Interruption: someone else starts within 0.3 s of a speaker who hadn't finished a sentence.
            if i > 0 {
                let prev = utterances[i - 1]
                if prev.speakerKey != key, u.start - prev.end < 0.3,
                   !SpeakerAligner.endsSentence(prev.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    made[key, default: 0] += 1
                    received[prev.speakerKey, default: 0] += 1
                    if firstInterruption[key] == nil { firstInterruption[key] = u.start }
                }
            }

            if wordCount >= 3, let value = scorer(u.text), value.isFinite {
                let w = Double(wordCount)
                toneSum[key, default: 0] += value * w
                toneWeight[key, default: 0] += w
                scored.append((u.start, value, w))
            }
        }

        let speechTime = talk.values.reduce(0, +)
        let totalTalk = max(speechTime, 0.001)
        let speakerInsights: [SpeakerInsight] = t.speakers.map { s in
            let key = s.id
            let time = talk[key] ?? 0, w = words[key] ?? 0, n = turns[key] ?? 0
            return SpeakerInsight(
                speaker: s,
                talkTime: time,
                share: time / totalTalk,
                turns: n,
                words: w,
                wordsPerMinute: (w >= 30 && time >= 20) ? Double(w) / (time / 60) : nil,
                averageTurn: n > 0 ? time / Double(n) : 0,
                longestTurn: longest[key],
                questions: questions[key] ?? 0,
                fillers: fillers[key] ?? 0,
                hedges: hedges[key] ?? 0,
                interruptionsMade: made[key] ?? 0,
                interruptionsReceived: received[key] ?? 0,
                firstInterruption: firstInterruption[key],
                tone: (toneWeight[key] ?? 0) > 0 ? (toneSum[key] ?? 0) / toneWeight[key]! : nil
            )
        }.sorted { $0.talkTime > $1.talkTime }

        // Silence and gaps.
        var longestSilence: Moment?
        var cursor = 0.0
        for u in utterances {
            let gap = u.start - cursor
            if gap >= 3, gap > (longestSilence?.duration ?? 0) { longestSilence = Moment(start: cursor, duration: gap) }
            cursor = max(cursor, u.end)
        }

        // Balance: normalised entropy of talk shares.
        let shares = speakerInsights.map(\.share).filter { $0 > 0 }
        let balance: Double? = shares.count >= 2
            ? -shares.reduce(0) { $0 + $1 * log($1) } / log(Double(shares.count))
            : nil

        let speakerChanges = zip(utterances, utterances.dropFirst()).filter { $0.speakerKey != $1.speakerKey }.count
        let turnCount = utterances.isEmpty ? 0 : speakerChanges + 1

        let tone = tonePoints(scored, duration: duration)
        let totalWeight = scored.reduce(0) { $0 + $1.weight }
        let overallTone = totalWeight > 0 ? scored.reduce(0) { $0 + $1.value * $1.weight } / totalWeight : nil

        var insights = SessionInsights(
            sessionType: sessionType,
            meKey: meKey,
            focusKeys: [],
            duration: duration,
            speechTime: speechTime,
            silenceShare: duration > 0 ? max(0, duration - speechTime) / duration : 0,
            longestSilence: longestSilence,
            balance: balance,
            questions: questions.values.reduce(0, +),
            interruptions: made.values.reduce(0, +),
            turnsPerMinute: duration > 0 ? Double(turnCount) / (duration / 60) : 0,
            speakers: speakerInsights,
            timeline: timeline(utterances),
            tone: tone,
            overallTone: overallTone,
            topics: includeTopics ? TopicExtractor.topics(for: t, corpus: corpus, filter: topicFilter) : [],
            tips: []
        )
        insights.focusKeys = focusKeys(insights)
        insights.tips = Coach.tips(for: insights)
        return insights
    }

    static func focusKeys(_ i: SessionInsights) -> [String] {
        if let me = i.meKey, i.speaker(me) != nil { return [me] }
        if i.sessionType == .presentation, let top = i.speakers.first, top.talkTime > 0 { return [top.id] }
        return []
    }

    static func timeline(_ utterances: [Utterance]) -> [TimelineSegment] {
        var out: [TimelineSegment] = []
        for u in utterances {
            if var last = out.last, last.speakerKey == u.speakerKey, u.start - last.end < 1.0 {
                last.end = max(last.end, u.end)
                out[out.count - 1] = last
            } else {
                out.append(TimelineSegment(speakerKey: u.speakerKey, start: u.start, end: u.end))
            }
        }
        return out
    }

    /// Word-weighted tone per time slice (about one per minute, 6–30 slices).
    static func tonePoints(_ scored: [(start: Double, value: Double, weight: Double)], duration: Double) -> [TonePoint] {
        guard duration > 0, !scored.isEmpty else { return [] }
        let n = min(30, max(6, Int(duration / 60)))
        let size = duration / Double(n)
        var sum = [Double](repeating: 0, count: n), weight = [Double](repeating: 0, count: n)
        for s in scored {
            let i = min(n - 1, max(0, Int(s.start / size)))
            sum[i] += s.value * s.weight
            weight[i] += s.weight
        }
        return (0..<n).compactMap { i in
            weight[i] > 0 ? TonePoint(start: Double(i) * size, end: Double(i + 1) * size, value: sum[i] / weight[i]) : nil
        }
    }
}

// MARK: - Coaching rules

enum Coach {
    static func tips(for i: SessionInsights) -> [CoachingTip] {
        var tips: [CoachingTip] = []
        let b = i.sessionType.benchmarks
        let type = i.sessionType
        let minutes = i.duration / 60

        for key in i.focusKeys {
            guard let s = i.speaker(key) else { continue }
            let isMe = key == i.meKey
            let who = isMe ? "You" : s.speaker.name
            let whose = isMe ? "Your" : "\(s.speaker.name)'s"

            if isMe, let maxShare = b.myMaxShare {
                if s.share > maxShare {
                    tips.append(CoachingTip(
                        kind: .improve, title: "You spoke \(pct(s.share)) of the time",
                        detail: "In a \(type.noun), aim for under \(pct(maxShare)) so the others do more of the talking and thinking.", at: nil))
                } else {
                    tips.append(CoachingTip(
                        kind: .strength, title: "You left room for others (\(pct(s.share)) talk time)",
                        detail: "Comfortably under the \(pct(maxShare)) guide for a \(type.noun).", at: nil))
                }
            }

            if let wpm = s.wordsPerMinute {
                if wpm > b.pace.upperBound {
                    tips.append(CoachingTip(
                        kind: .improve, title: "\(whose) pace was fast (\(Int(wpm)) words a minute)",
                        detail: "About \(Int(b.pace.lowerBound))–\(Int(b.pace.upperBound)) is easier to follow. Slow down and pause at the key points.", at: nil))
                } else if wpm < b.pace.lowerBound && type != .coaching {
                    tips.append(CoachingTip(
                        kind: .improve, title: "\(whose) pace was unhurried (\(Int(wpm)) words a minute)",
                        detail: "A little more pace can lift the energy; \(Int(b.pace.lowerBound))–\(Int(b.pace.upperBound)) is typical.", at: nil))
                } else {
                    tips.append(CoachingTip(
                        kind: .strength, title: "\(whose) pace was comfortable (\(Int(wpm)) words a minute)",
                        detail: "Inside the \(Int(b.pace.lowerBound))–\(Int(b.pace.upperBound)) range.", at: nil))
                }
            }

            if let maxMono = b.maxMonologue, let longest = s.longestTurn, longest.duration > maxMono {
                tips.append(CoachingTip(
                    kind: .improve, title: "\(whose) longest stretch without a break: \(TimeFormat.duration(longest.duration))",
                    detail: "Check in with the others at least every \(TimeFormat.duration(maxMono)) in a \(type.noun): a question, or a quick summary.",
                    at: longest.start))
            }

            if let target = b.minQuestionsPer10Min, minutes >= 3 {
                let rate = Double(s.questions) / (minutes / 10)
                if rate < target {
                    tips.append(CoachingTip(
                        kind: .improve, title: "\(who) asked \(s.questions) question\(s.questions == 1 ? "" : "s") (\(oneDecimal(rate)) per 10 min)",
                        detail: "Aim for at least \(Int(target)) per 10 minutes. Open questions (“what…”, “how…”) invite more than yes/no ones.", at: nil))
                } else {
                    tips.append(CoachingTip(
                        kind: .strength, title: "\(who) asked plenty of questions (\(s.questions))",
                        detail: "\(oneDecimal(rate)) per 10 minutes, above the \(Int(target)) guide.", at: nil))
                }
            }

            if s.words >= 150 {
                if s.fillersPer100Words > 3 {
                    tips.append(CoachingTip(
                        kind: .improve, title: "Filler words: \(s.fillers) (\(oneDecimal(s.fillersPer100Words)) per 100 words)",
                        detail: "A silent pause reads as more confident than “um” or “you know”. The transcript can miss some fillers, so the real number may be higher.", at: nil))
                } else if s.fillersPer100Words <= 1 {
                    tips.append(CoachingTip(
                        kind: .strength, title: "Very few filler words",
                        detail: "\(s.fillers) in \(s.words) words. (The transcript can miss some, so treat this as a lower bound.)", at: nil))
                }
                if s.hedgesPer100Words > 4 {
                    tips.append(CoachingTip(
                        kind: .improve, title: "Lots of hedging (\(s.hedges) times)",
                        detail: "Phrases like “I think”, “maybe”, “sort of” and “just” soften every point. Keep them for when you're genuinely unsure.", at: nil))
                }
            }

            if s.interruptionsMade >= 3 {
                tips.append(CoachingTip(
                    kind: .improve, title: "\(who) cut in \(s.interruptionsMade) times",
                    detail: "Started speaking within a moment of someone mid-sentence. Let them land the point first.", at: s.firstInterruption))
            }
        }

        // Group-level observations.
        let active = i.speakers.filter { $0.talkTime > 0 }
        if let minBalance = b.minBalance, let balance = i.balance, active.count >= 3, balance < minBalance,
           let top = active.first {
            tips.append(CoachingTip(
                kind: .note, title: "Talk time was uneven",
                detail: "\(top.speaker.name) spoke \(pct(top.share)) of the time. Rounds, or inviting quieter people by name, even it out.", at: nil))
        }
        if [.workshop, .teamMeeting, .general].contains(type), active.count >= 3 {
            for s in i.speakers where s.id != i.meKey && s.share < 0.05 {
                tips.append(CoachingTip(
                    kind: .note, title: "\(s.speaker.name) barely spoke (\(pct(s.share)))",
                    detail: "Worth inviting them in directly next time.", at: nil))
            }
        }
        if i.tone.count >= 6 {
            let third = i.tone.count / 3
            let first = mean(i.tone.prefix(third).map(\.value)), last = mean(i.tone.suffix(third).map(\.value))
            if first - last > 0.25, let startOfEnd = i.tone.suffix(third).first?.start {
                tips.append(CoachingTip(
                    kind: .note, title: "Tone dipped towards the end",
                    detail: "The wording got noticeably less positive in the last third. Worth a look at what came up.", at: startOfEnd))
            } else if last - first > 0.25 {
                tips.append(CoachingTip(
                    kind: .strength, title: "Tone lifted as the session went on",
                    detail: "The wording became noticeably more positive by the end.", at: nil))
            }
        }

        if i.meKey == nil, type.wantsMe {
            tips.append(CoachingTip(
                kind: .note, title: "Mark which speaker is you",
                detail: "Click your speaker above and choose “This is me” to get personal coaching for this \(type.noun).", at: nil))
        }
        return tips
    }

    static func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
    static func oneDecimal(_ x: Double) -> String { String(format: "%.1f", x) }
    static func mean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
}

// MARK: - Text counting

enum TextCounts {
    static let fillers: [[String]] = [["um"], ["umm"], ["uh"], ["uhh"], ["erm"], ["er"], ["ah"], ["hmm"], ["mm"], ["you", "know"], ["i", "mean"]]
    static let hedges: [[String]] = [
        ["i", "think"], ["maybe"], ["perhaps"], ["probably"], ["i", "guess"], ["sort", "of"], ["kind", "of"],
        ["i", "feel", "like"], ["not", "sure"], ["a", "bit"], ["just"],
    ]

    /// Lower-cased words (letters, digits, apostrophes).
    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map(String.init)
    }

    static func count(_ phrases: [[String]], in tokens: [String]) -> Int {
        guard !tokens.isEmpty else { return 0 }
        var total = 0
        for phrase in phrases where phrase.count <= tokens.count {
            for i in 0...(tokens.count - phrase.count) where tokens[i] == phrase[0] {
                if Array(tokens[i..<(i + phrase.count)]) == phrase { total += 1 }
            }
        }
        return total
    }
}

// MARK: - Tone

public enum NaturalLanguageTone {
    /// A scorer that reuses one tagger (create one per analysis; not thread-safe).
    public static func makeScorer() -> (String) -> Double? {
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        return { text in
            tagger.string = text
            let (tag, _) = tagger.tag(at: text.startIndex, unit: .paragraph, scheme: .sentimentScore)
            return tag.flatMap { Double($0.rawValue) }
        }
    }
}

// MARK: - Topics

enum TopicExtractor {
    static let boring: Set<String> = [
        "thing", "things", "way", "ways", "lot", "lots", "time", "times", "bit", "kind", "sort", "stuff", "people",
        "something", "anything", "everything", "nothing", "guys", "point", "question", "questions", "idea", "ideas",
        "yeah", "yes", "okay", "ok", "today", "week", "day", "days", "year", "years", "minute", "minutes", "part",
        "end", "start", "one", "ones", "number", "case", "fact", "sense", "moment", "place", "side", "word", "words",
        "everyone", "someone", "anyone", "person", "man", "woman", "thanks", "thank", "hello", "hi", "morning",
    ]

    static func topics(for t: Transcript, corpus: [Transcript], limit: Int = 8, filter: TopicFilter = TopicFilter()) -> [Topic] {
        let names = Set(t.speakers.flatMap { $0.name.lowercased().split(separator: " ").map(String.init) })
        var mentions: [String: Int] = [:], first: [String: Double] = [:], who: [String: Set<String>] = [:]

        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        for u in t.utterances {
            tagger.string = u.text
            var run: [(word: String, tag: NLTag)] = []
            var phrases: [String] = []

            func flushRun() {
                // Trim to start with an adjective/noun and end with a noun; keep the last 3 words.
                while let last = run.last, last.tag != .noun { run.removeLast() }
                if run.count > 3 { run = Array(run.suffix(3)) }
                while let firstItem = run.first, firstItem.tag != .noun && firstItem.tag != .adjective { run.removeFirst() }
                let words = run.map(\.word).filter { !boring.contains($0) && !names.contains($0) && $0.count >= 3 }
                if words.count == run.count, !words.isEmpty {
                    if words.count >= 2 { phrases.append(words.joined(separator: " ")) }
                    for (w, item) in zip(words, run) where item.tag == .noun { phrases.append(w) }
                }
                run.removeAll()
            }

            tagger.enumerateTags(
                in: u.text.startIndex..<u.text.endIndex, unit: .word, scheme: .lexicalClass,
                options: [.omitWhitespace, .omitPunctuation]
            ) { tag, range in
                let word = u.text[range].lowercased()
                if let tag, tag == .noun || tag == .adjective {
                    run.append((word, tag))
                } else {
                    flushRun()
                }
                return true
            }
            flushRun()

            for p in phrases {
                mentions[p, default: 0] += 1
                if first[p] == nil { first[p] = u.start }
                who[p, default: []].insert(u.speakerKey)
            }
        }

        // Rarer across the library = more distinctive for this session.
        let others = corpus.filter { $0.id != t.id }.map { $0.plainText(includeTimestamps: false).lowercased() }
        func idf(_ phrase: String) -> Double {
            let df = others.filter { $0.contains(phrase) }.count
            return log(Double(others.count + 1) / Double(df + 1)) + 1
        }

        var candidates = mentions.filter { $0.value >= 2 && !filter.hides($0.key) }
        // Drop single words that mostly appear inside a frequent longer phrase.
        for (phrase, count) in candidates where phrase.contains(" ") {
            for part in phrase.split(separator: " ").map(String.init) {
                if let single = candidates[part], single <= count + 1 { candidates[part] = nil }
            }
        }

        return candidates
            .map { (phrase: $0.key, score: Double($0.value) * idf($0.key) * ($0.key.contains(" ") ? 1.3 : 1)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.phrase < $1.phrase }
            .prefix(limit)
            .map { Topic(phrase: filter.display($0.phrase), mentions: mentions[$0.phrase] ?? 0, firstMention: first[$0.phrase] ?? 0,
                         speakerKeys: Array(who[$0.phrase] ?? []).sorted(), originalPhrase: $0.phrase) }
    }
}
