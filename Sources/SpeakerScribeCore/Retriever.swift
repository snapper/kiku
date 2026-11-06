import Foundation
import NaturalLanguage

/// A contiguous slice of a transcript, sized to be a useful unit of context for an LLM.
public struct Passage: Sendable {
    public var transcriptID: UUID
    public var transcriptTitle: String
    public var start: Double
    public var end: Double
    /// Rendered "[1:23] Alice: …" lines.
    public var text: String

    public init(transcriptID: UUID, transcriptTitle: String, start: Double, end: Double, text: String) {
        self.transcriptID = transcriptID
        self.transcriptTitle = transcriptTitle
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Hybrid lexical + semantic retrieval, entirely on-device (NaturalLanguage sentence embeddings).
public enum Retriever {

    public static func passages(for transcript: Transcript, targetChars: Int = 1_200) -> [Passage] {
        var result: [Passage] = []
        var lines: [String] = []
        var size = 0
        var start: Double?
        var end: Double = 0

        func flush() {
            guard let s = start, !lines.isEmpty else { return }
            result.append(
                Passage(
                    transcriptID: transcript.id, transcriptTitle: transcript.title,
                    start: s, end: end, text: lines.joined(separator: "\n")))
            lines.removeAll()
            size = 0
            start = nil
        }

        for u in transcript.utterances {
            // Very long utterances get split so a single passage never blows the budget.
            for piece in split(u.text, maxChars: targetChars) {
                let line = "[\(TimeFormat.clock(u.start))] \(transcript.speakerName(u.speakerKey)): \(piece)"
                if size + line.count > targetChars, !lines.isEmpty { flush() }
                if start == nil { start = u.start }
                lines.append(line)
                size += line.count + 1
                end = u.end
            }
        }
        flush()
        return result
    }

    /// Returns passages ordered by relevance to `query`.
    ///
    /// Lexical scoring runs over everything; the (more expensive) embedding comparison only
    /// runs on the best `semanticPool` lexical candidates plus a sample of the rest, which keeps
    /// library-wide search fast with hundreds of recordings.
    public static func rank(_ passages: [Passage], query: String, semanticPool: Int = 300) -> [Passage] {
        guard !passages.isEmpty else { return [] }
        let qTerms = Set(terms(query))

        // Lexical: IDF-weighted term overlap.
        let docTerms = passages.map { Set(terms($0.text)) }
        var df: [String: Int] = [:]
        for set in docTerms { for t in set where qTerms.contains(t) { df[t, default: 0] += 1 } }
        let n = Double(passages.count)
        let lexical: [Double] = docTerms.map { set in
            qTerms.reduce(0) { acc, t in
                set.contains(t) ? acc + log(1 + n / Double(df[t] ?? 1)) : acc
            }
        }
        let maxLex = max(lexical.max() ?? 0, 0.0001)

        // Candidate pool for semantic scoring.
        var pool: Set<Int>
        if passages.count <= semanticPool {
            pool = Set(passages.indices)
        } else {
            let byLex = passages.indices.sorted { lexical[$0] > lexical[$1] }
            pool = Set(byLex.prefix(semanticPool * 2 / 3))
            // Evenly sample the remainder so purely semantic matches still have a chance.
            let rest = byLex.dropFirst(semanticPool * 2 / 3)
            let stride = max(1, rest.count / max(1, semanticPool / 3))
            for (i, idx) in rest.enumerated() where i % stride == 0 { pool.insert(idx) }
        }

        // Semantic: cosine distance between sentence embeddings (0 = identical, 2 = opposite).
        let language = NLLanguageRecognizer.dominantLanguage(for: query) ?? .english
        let embedding = NLEmbedding.sentenceEmbedding(for: language) ?? NLEmbedding.sentenceEmbedding(for: .english)
        var semantic = [Double](repeating: 0, count: passages.count)
        if let embedding {
            for i in pool {
                let d = embedding.distance(between: query, and: String(passages[i].text.prefix(1_500)), distanceType: .cosine)
                semantic[i] = d.isFinite ? max(0, 1 - d / 2) : 0
            }
        }

        let scored = passages.indices.map { i in (i, 0.55 * lexical[i] / maxLex + 0.45 * semantic[i]) }
        return scored.sorted { $0.1 > $1.1 }.map { passages[$0.0] }
    }

    /// Greedily take top-ranked passages until `budget` chars, then restore chronological order.
    public static func select(_ ranked: [Passage], budget: Int) -> [Passage] {
        var picked: [Passage] = []
        var used = 0
        for p in ranked {
            let cost = p.text.count + 40
            if used + cost > budget { continue }
            picked.append(p)
            used += cost
        }
        return picked.sorted {
            ($0.transcriptTitle, $0.start) < ($1.transcriptTitle, $1.start)
        }
    }

    // MARK: - Text utilities

    public static func terms(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var out: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let t = text[range].lowercased()
            if t.count > 2, !stopwords.contains(t) { out.append(t) }
            return true
        }
        return out
    }

    public static func split(_ text: String, maxChars: Int) -> [String] {
        guard text.count > maxChars else { return [text] }
        var pieces: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            if current.count + word.count + 1 > maxChars, !current.isEmpty {
                pieces.append(current)
                current = ""
            }
            current += current.isEmpty ? String(word) : " " + String(word)
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "any", "can", "had", "her", "was",
        "one", "our", "out", "has", "have", "him", "his", "how", "its", "may", "new", "now", "old",
        "see", "two", "who", "did", "get", "got", "let", "say", "she", "too", "use", "that", "this",
        "with", "from", "they", "will", "would", "there", "their", "what", "about", "which", "when",
        "were", "been", "into", "than", "then", "them", "these", "some", "could", "just", "like",
        "yeah", "okay", "right", "know", "think", "really", "mean", "going", "does", "said", "tell",
        "talk", "talked", "discuss", "discussed", "recording", "meeting", "call", "conversation",
    ]
}
