import Foundation

/// A custom vocabulary entry: the spelling you want, plus optional variants the recogniser
/// tends to produce instead ("Tincrane = tin crane, tin-crane").
public struct VocabularyTerm: Codable, Hashable, Sendable {
    public var text: String
    public var aliases: [String]

    public init(text: String, aliases: [String] = []) {
        self.text = text
        self.aliases = aliases
    }
}

public enum Vocabulary {
    /// The boosting engine ignores terms shorter than this (to avoid "or" -> "VR" style errors).
    public static let minimumTermLength = 3

    /// Parses one term per line. Optional aliases after "=", comma-separated. Lines starting
    /// with "#" are comments.
    ///
    ///     Tincrane = tin crane, tin-crane
    ///     Kubernetes
    public static func parse(_ text: String) -> [VocabularyTerm] {
        text.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard let term = parts.first, !term.isEmpty else { return nil }
            let aliases = parts.count > 1
                ? parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                : []
            return VocabularyTerm(text: term, aliases: aliases)
        }
    }

    /// Terms too short for the engine to use (shown as a warning in the UI).
    public static func tooShort(_ terms: [VocabularyTerm]) -> [String] {
        terms.map(\.text).filter { $0.count < minimumTermLength }
    }

    /// People's names the user has given speakers (not the default "Speaker N").
    /// Full names and first names are both added, since either may be spoken.
    public static func speakerNameTerms(from transcripts: [Transcript]) -> [VocabularyTerm] {
        var names: [String] = []
        for t in transcripts {
            for s in t.speakers where !isDefaultSpeakerName(s.name) {
                names.append(s.name)
                if let first = s.name.split(separator: " ").first, first.count != s.name.count {
                    names.append(String(first))
                }
            }
        }
        return names.map { VocabularyTerm(text: $0) }
    }

    public static func isDefaultSpeakerName(_ name: String) -> Bool {
        let parts = name.split(separator: " ")
        return parts.count == 2 && parts[0] == "Speaker" && Int(parts[1]) != nil
    }

    /// Merge term lists, de-duplicating case-insensitively (earlier lists win) and dropping
    /// terms the engine can't use.
    public static func merge(_ lists: [VocabularyTerm]...) -> [VocabularyTerm] {
        var seen: [String: Int] = [:]
        var result: [VocabularyTerm] = []
        for list in lists {
            for term in list where term.text.count >= minimumTermLength {
                let key = term.text.lowercased()
                if let i = seen[key] {
                    let extra = term.aliases.filter { a in !result[i].aliases.contains { $0.caseInsensitiveCompare(a) == .orderedSame } }
                    result[i].aliases += extra
                } else {
                    seen[key] = result.count
                    result.append(term)
                }
            }
        }
        return result
    }
}

/// After vocabulary rescoring changes the transcript text, map the corrected words back onto
/// the original word timings so speaker attribution keeps working.
public enum WordRealigner {
    /// - Parameters:
    ///   - words: Original recognised words with timings.
    ///   - correctedText: The full transcript text after rescoring.
    ///   - window: How far ahead to look to re-synchronise after a change.
    public static func realign(words: [Word], correctedText: String, window: Int = 8) -> [Word] {
        let target = correctedText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        guard !target.isEmpty else { return [] }

        let a = words.map { normalize($0.text) }
        let b = target.map(normalize)
        var out: [Word] = []
        out.reserveCapacity(target.count)
        var i = 0, j = 0

        while i < words.count, j < target.count {
            if a[i] == b[j] {
                out.append(Word(text: target[j], start: words[i].start, end: words[i].end))
                i += 1
                j += 1
                continue
            }
            // Find the nearest point where both sequences agree again (minimal di + dj).
            var best: (Int, Int)?
            search: for total in 1...(2 * window) {
                for di in 0...min(total, window) {
                    let dj = total - di
                    guard dj <= window, i + di < a.count, j + dj < b.count else { continue }
                    if a[i + di] == b[j + dj], (di + dj) > 0 {
                        best = (di, dj)
                        break search
                    }
                }
            }
            guard let (di, dj) = best else { break }  // lost sync: handle the tail below
            out += spread(Array(target[j..<(j + dj)]), over: Array(words[i..<(i + di)]), after: out.last)
            i += di
            j += dj
        }

        // Tail: whatever remains on both sides is one replaced span.
        if j < target.count {
            out += spread(Array(target[j...]), over: i < words.count ? Array(words[i...]) : [], after: out.last)
        }
        return out
    }

    /// Distribute `newWords` evenly over the time span of `oldWords`. Pure insertions get a
    /// zero-length slot right after the previous word.
    private static func spread(_ newWords: [String], over oldWords: [Word], after previous: Word?) -> [Word] {
        guard !newWords.isEmpty else { return [] }
        guard let first = oldWords.first, let last = oldWords.last else {
            let t = previous?.end ?? 0
            return newWords.map { Word(text: $0, start: t, end: t) }
        }
        let start = first.start, span = max(0, last.end - first.start)
        let step = span / Double(newWords.count)
        return newWords.enumerated().map { k, text in
            Word(text: text, start: start + step * Double(k), end: start + step * Double(k + 1))
        }
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
