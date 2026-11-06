import Foundation

/// A single recognized word with absolute timing (seconds from start of file).
struct Word: Codable, Hashable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// A run of consecutive words spoken by one speaker.
struct Utterance: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    /// Stable internal key ("spk1", "spk2", …). Display names live on `Speaker`.
    var speakerKey: String
    var start: Double
    var end: Double
    var text: String
    var words: [Word]
}

struct Speaker: Codable, Identifiable, Hashable, Sendable {
    /// Same value as `Utterance.speakerKey`.
    var id: String
    var name: String
    var colorIndex: Int
}

struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }

    var id: UUID = UUID()
    var role: Role
    var text: String
    var date: Date = Date()
}

struct Transcript: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var title: String
    var sourcePath: String
    var createdAt: Date
    var duration: Double
    var modelName: String
    var speakers: [Speaker]
    var utterances: [Utterance]
    var chat: [ChatMessage] = []

    /// Cached LLM notes, one per section of a long transcript (map step of map-reduce).
    var sectionNotes: [String]?
    /// Cached condensed summary used when chatting across the whole library.
    var summary: String?

    var sourceURL: URL { URL(fileURLWithPath: sourcePath) }

    func speakerName(_ key: String) -> String {
        speakers.first(where: { $0.id == key })?.name ?? key
    }

    func speaker(_ key: String) -> Speaker? {
        speakers.first(where: { $0.id == key })
    }

    struct SpeakerStat: Identifiable {
        var speaker: Speaker
        var talkTime: Double
        var wordCount: Int
        var share: Double
        var id: String { speaker.id }
    }

    var speakerStats: [SpeakerStat] {
        var time: [String: Double] = [:]
        var words: [String: Int] = [:]
        for u in utterances {
            time[u.speakerKey, default: 0] += max(0, u.end - u.start)
            words[u.speakerKey, default: 0] += u.words.count
        }
        let total = max(time.values.reduce(0, +), 0.001)
        return speakers.map {
            SpeakerStat(
                speaker: $0,
                talkTime: time[$0.id] ?? 0,
                wordCount: words[$0.id] ?? 0,
                share: (time[$0.id] ?? 0) / total
            )
        }
    }

    /// Plain "Name: text" rendering used by exporters and the chat context builder.
    func plainText(includeTimestamps: Bool = true) -> String {
        utterances.map { u in
            let prefix = includeTimestamps ? "[\(TimeFormat.clock(u.start))] " : ""
            return "\(prefix)\(speakerName(u.speakerKey)): \(u.text)"
        }.joined(separator: "\n")
    }

    /// Invalidate cached LLM artifacts (e.g. after renaming a speaker).
    mutating func invalidateChatCaches() {
        sectionNotes = nil
        summary = nil
    }
}

enum TimeFormat {
    /// 75.2 -> "1:15", 3725 -> "1:02:05"
    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, sec)
            : String(format: "%d:%02d", m, sec)
    }

    /// SRT uses comma, VTT uses period: 00:01:15,200
    static func subtitle(_ seconds: Double, separator: Character) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        let h = ms / 3_600_000, m = (ms % 3_600_000) / 60_000, s = (ms % 60_000) / 1000, milli = ms % 1000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, String(separator), milli)
    }

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }
}
