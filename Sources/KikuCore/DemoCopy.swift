import Foundation

/// Word replacements for demos ("Rowan = Casey"), applied to a copy of a recording so the original
/// is never touched.
public struct Replacement: Sendable, Hashable {
    /// What to look for (matched case-insensitively, as whole words).
    public var find: String
    public var replace: String

    public init(find: String, replace: String) {
        self.find = find
        self.replace = replace
    }
}

public enum DemoCopy {
    /// Settings key for the replacement list.
    public static let replacementsKey = "demoReplacements"

    /// Parse lines like "Rowan = Casey" or "Rowan, Rowen = Casey" (several spellings, one replacement).
    /// Longer phrases come first so "Kit Smith" wins over "Kit".
    public static func parse(_ text: String) -> [Replacement] {
        var out: [Replacement] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let to = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !to.isEmpty else { continue }
            for find in line[..<eq].split(separator: ",") {
                let f = find.trimmingCharacters(in: .whitespaces)
                if !f.isEmpty { out.append(Replacement(find: f, replace: to)) }
            }
        }
        return out.sorted { $0.find.count > $1.find.count }
    }

    /// Replace whole-word matches. "Rowan's" becomes "Casey's"; "Kitty" is left alone.
    public static func apply(_ rules: [Replacement], to text: String) -> String {
        var s = text
        for rule in rules {
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: rule.find) + "(?![\\p{L}\\p{N}])"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var result = s
            for m in matches.reversed() {
                guard let r = Range(m.range, in: result) else { continue }
                let found = String(result[r])
                let atSentenceStart = isSentenceStart(result, before: r.lowerBound)
                result.replaceSubrange(r, with: cased(rule.replace, like: found, atSentenceStart: atSentenceStart))
            }
            s = result
        }
        return s
    }

    /// A copy of `t` with replacements applied to everything shown or searched: title, speaker
    /// names, every line and word, vocabulary notes. Cached AI output and chat are dropped so they
    /// are regenerated from the new wording, and voice links are removed so the copy doesn't show
    /// up under People.
    public static func make(_ t: Transcript, rules: [Replacement], now: Date = Date()) -> Transcript {
        func r(_ s: String) -> String { apply(rules, to: s) }
        var c = t
        c.id = UUID()
        c.title = r(t.title) + " (demo)"
        c.createdAt = now
        c.speakers = t.speakers.map { s in
            var s = s
            s.name = r(s.name)
            s.voiceprint = nil
            s.personID = nil
            s.recognition = nil
            return s
        }
        c.utterances = t.utterances.map { u in
            var u = u
            u.id = UUID()
            u.text = r(u.text)
            u.words = u.words.map { w in
                var w = w
                w.text = r(w.text)
                return w
            }
            return u
        }
        c.vocabularyCorrections = t.vocabularyCorrections?.map(r)
        c.hiddenTopics = t.hiddenTopics?.map(r)
        c.chat = []
        c.sectionNotes = nil
        c.summary = nil
        c.aiDebrief = nil
        c.aiMoods = nil
        c.aiAnalysisKey = nil
        c.aiMoodsKey = nil
        return c
    }

    private static func isSentenceStart(_ s: String, before i: String.Index) -> Bool {
        var j = i
        while j > s.startIndex {
            j = s.index(before: j)
            let ch = s[j]
            if ch.isWhitespace || ch == "\"" || ch == "“" || ch == "(" { continue }
            return ".!?".contains(ch)
        }
        return true
    }

    /// Match the found word's capitalisation: "ROWAN" (a shout) stays loud, a capitalised word
    /// stays capitalised, and an acronym ("XYZ") becomes the replacement as written unless it
    /// starts a sentence.
    private static func cased(_ replacement: String, like found: String, atSentenceStart: Bool) -> String {
        guard let first = found.first, first.isUppercase else {
            return atSentenceStart ? capitalisedFirst(replacement) : replacement
        }
        let letters = found.filter(\.isLetter)
        let isAcronym = letters.count > 1 && letters.allSatisfy(\.isUppercase)
        if isAcronym { return atSentenceStart ? capitalisedFirst(replacement) : replacement }
        return capitalisedFirst(replacement)
    }

    private static func capitalisedFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }
}
