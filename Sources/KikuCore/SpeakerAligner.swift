import Foundation

/// A diarization span: "this speaker was talking between start and end".
public struct SpeakerSpan: Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// Merges word-level ASR output with diarization spans into speaker-attributed utterances.
///
/// Pure Swift with no Apple-framework dependencies so it can be unit-tested anywhere.
public enum SpeakerAligner {

    public struct Options {
        /// Start a new utterance (same speaker) after a silence this long.
        public var maxGap: Double = 1.5
        /// Break very long monologues at the next sentence end after this many seconds.
        public var maxUtteranceDuration: Double = 45
        /// Words shorter than this that flip speaker between two identical neighbours are
        /// treated as boundary jitter and re-assigned to the neighbours' speaker.
        public var jitterWordMaxDuration: Double = 0.6

        public init() {}
    }

    public static func align(
        words: [Word],
        spans rawSpans: [SpeakerSpan],
        options: Options = Options()
    ) -> (speakers: [Speaker], utterances: [Utterance]) {
        let r = alignWithMapping(words: words, spans: rawSpans, options: options)
        return (r.speakers, r.utterances)
    }

    /// Like `align`, plus the mapping from the diarizer's raw speaker IDs to speaker keys
    /// (used to attach per-speaker voiceprints).
    public static func alignWithMapping(
        words: [Word],
        spans rawSpans: [SpeakerSpan],
        options: Options = Options()
    ) -> (speakers: [Speaker], utterances: [Utterance], keyForRaw: [String: String]) {
        guard !words.isEmpty else { return ([], [], [:]) }

        let spans = rawSpans.filter { $0.end > $0.start }.sorted { $0.start < $1.start }

        // 1. Assign each word to the span with the greatest time overlap (or nearest span).
        var labels = words.map { assign(word: $0, spans: spans) }

        // 2. Smooth single-word flips (A A B A A -> A A A A A) caused by boundary jitter.
        if labels.count >= 3 {
            for i in 1..<(labels.count - 1) {
                let w = words[i]
                if labels[i - 1] == labels[i + 1], labels[i] != labels[i - 1],
                   w.end - w.start <= options.jitterWordMaxDuration {
                    labels[i] = labels[i - 1]
                }
            }
        }

        // 3. Map raw diarizer IDs to stable keys ordered by first appearance.
        var keyForRaw: [String: String] = [:]
        var speakers: [Speaker] = []
        for raw in labels where keyForRaw[raw] == nil {
            let n = speakers.count + 1
            let key = "spk\(n)"
            keyForRaw[raw] = key
            speakers.append(Speaker(id: key, name: "Speaker \(n)", colorIndex: n - 1))
        }

        // 4. Group words into utterances.
        var utterances: [Utterance] = []
        var current: [Word] = []
        var currentKey = ""

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            utterances.append(
                Utterance(
                    speakerKey: currentKey,
                    start: first.start,
                    end: last.end,
                    text: joinWords(current),
                    words: current
                ))
            current.removeAll(keepingCapacity: true)
        }

        for (i, word) in words.enumerated() {
            let key = keyForRaw[labels[i]]!
            if let last = current.last {
                let speakerChanged = key != currentKey
                let longPause = word.start - last.end > options.maxGap
                let tooLong =
                    (last.end - (current.first?.start ?? last.end)) > options.maxUtteranceDuration
                    && endsSentence(last.text)
                if speakerChanged || longPause || tooLong { flush() }
            }
            if current.isEmpty { currentKey = key }
            current.append(word)
        }
        flush()

        return (speakers, utterances, keyForRaw)
    }

    // MARK: - Helpers

    public static func assign(word: Word, spans: [SpeakerSpan]) -> String {
        guard !spans.isEmpty else { return "unknown" }

        var bestOverlap = 0.0
        var bestSpeaker: String?
        for span in spans {
            if span.start > word.end { break }  // spans are sorted by start
            let overlap = min(word.end, span.end) - max(word.start, span.start)
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestSpeaker = span.speaker
            }
        }
        if let bestSpeaker { return bestSpeaker }

        // No overlap (word fell in a gap the diarizer marked as non-speech): nearest span wins.
        let mid = (word.start + word.end) / 2
        var bestDistance = Double.infinity
        var nearest = spans[0].speaker
        for span in spans {
            let d = mid < span.start ? span.start - mid : (mid > span.end ? mid - span.end : 0)
            if d < bestDistance {
                bestDistance = d
                nearest = span.speaker
            }
        }
        return nearest
    }

    public static func joinWords(_ words: [Word]) -> String {
        words.map(\.text).joined(separator: " ")
    }

    public static func endsSentence(_ text: String) -> Bool {
        guard let c = text.last else { return false }
        return ".?!…。？！".contains(c)
    }
}
