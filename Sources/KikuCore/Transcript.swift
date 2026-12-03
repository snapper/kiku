import Foundation

/// A single recognized word with absolute timing (seconds from start of file).
public struct Word: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// A run of consecutive words spoken by one speaker.
public struct Utterance: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// Stable internal key ("spk1", "spk2", …). Display names live on `Speaker`.
    public var speakerKey: String
    public var start: Double
    public var end: Double
    public var text: String
    public var words: [Word]

    public init(id: UUID = UUID(), speakerKey: String, start: Double, end: Double, text: String, words: [Word]) {
        self.id = id
        self.speakerKey = speakerKey
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

public struct Speaker: Codable, Identifiable, Hashable, Sendable {
    /// Same value as `Utterance.speakerKey`.
    public var id: String
    public var name: String
    public var colorIndex: Int
    /// This speaker's voiceprint in this recording (nil for recordings made before voice
    /// signatures, or when there wasn't enough clean speech).
    public var voiceprint: [Float]?
    /// The person in the People list this speaker is linked to.
    public var personID: UUID?
    /// How the link was made: recognised automatically, suggested, or confirmed by you.
    public var recognition: Recognition?

    public init(
        id: String, name: String, colorIndex: Int, voiceprint: [Float]? = nil, personID: UUID? = nil,
        recognition: Recognition? = nil
    ) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.voiceprint = voiceprint
        self.personID = personID
        self.recognition = recognition
    }
}

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var id: UUID
    public var role: Role
    public var text: String
    public var date: Date

    public init(id: UUID = UUID(), role: Role, text: String, date: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.date = date
    }
}

/// A user-created folder of recordings. Recordings reference folders via `Transcript.folderID`.
public struct Folder: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var chat: [ChatMessage]
    /// Custom vocabulary for recordings in this folder (one term per line, see `Vocabulary.parse`).
    public var vocabulary: String
    /// Default session type for recordings in this folder (nil = General).
    public var sessionType: SessionType?

    public init(
        id: UUID = UUID(), name: String, createdAt: Date = Date(), chat: [ChatMessage] = [],
        vocabulary: String = "", sessionType: SessionType? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.chat = chat
        self.vocabulary = vocabulary
        self.sessionType = sessionType
    }

    private enum CodingKeys: String, CodingKey { case id, name, createdAt, chat, vocabulary, sessionType }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        chat = try c.decodeIfPresent([ChatMessage].self, forKey: .chat) ?? []
        vocabulary = try c.decodeIfPresent(String.self, forKey: .vocabulary) ?? ""
        // An unknown value (e.g. from a newer version) falls back to nil instead of failing.
        sessionType = (try? c.decodeIfPresent(SessionType.self, forKey: .sessionType)) ?? nil
    }
}

public struct Transcript: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var sourcePath: String
    /// When it was transcribed.
    public var createdAt: Date
    /// When the recording was made (from the filename or file dates), if known. Used for trends.
    public var recordedAt: Date?
    public var duration: Double
    public var modelName: String
    public var speakers: [Speaker]
    public var utterances: [Utterance]
    /// nil = not in any folder ("Unfiled").
    public var folderID: UUID?
    public var chat: [ChatMessage]

    /// Cached LLM notes, one per section of a long transcript (map step of map-reduce).
    public var sectionNotes: [String]?
    /// Cached condensed summary used when chatting across many recordings.
    public var summary: String?
    /// Format of `summary`; summaries from older versions are rebuilt (they could drop the end).
    public var summaryVersion: Int?
    /// Corrections made by custom vocabulary, e.g. "tin crane → Tincrane".
    public var vocabularyCorrections: [String]?
    /// Overrides the folder's session type (nil = use the folder's, else General).
    public var sessionType: SessionType?
    /// The speaker who is the app's user ("This is me").
    public var meSpeakerKey: String?
    /// AI-written debrief (Apple on-device model), cached.
    public var aiDebrief: AIDebrief?
    /// AI mood labels per section, cached.
    public var aiMoods: [MoodSection]?
    /// `AICoachingPrompt.analysisKey` when the debrief was written; a different key means stale.
    public var aiAnalysisKey: String?
    /// Same, for the mood labels.
    public var aiMoodsKey: String?
    /// Words or phrases hidden from this recording's hot topics.
    public var hiddenTopics: [String]?

    public init(
        id: UUID = UUID(),
        title: String,
        sourcePath: String,
        createdAt: Date,
        duration: Double,
        modelName: String,
        speakers: [Speaker],
        utterances: [Utterance],
        folderID: UUID? = nil,
        chat: [ChatMessage] = [],
        sectionNotes: [String]? = nil,
        summary: String? = nil,
        vocabularyCorrections: [String]? = nil,
        sessionType: SessionType? = nil,
        meSpeakerKey: String? = nil
    ) {
        self.id = id
        self.title = title
        self.sourcePath = sourcePath
        self.createdAt = createdAt
        self.duration = duration
        self.modelName = modelName
        self.speakers = speakers
        self.utterances = utterances
        self.folderID = folderID
        self.chat = chat
        self.sectionNotes = sectionNotes
        self.summary = summary
        self.vocabularyCorrections = vocabularyCorrections
        self.sessionType = sessionType
        self.meSpeakerKey = meSpeakerKey
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, sourcePath, createdAt, recordedAt, duration, modelName, speakers, utterances
        case folderID, chat, sectionNotes, summary, summaryVersion, vocabularyCorrections, sessionType, meSpeakerKey
        case aiDebrief, aiMoods, aiAnalysisKey, aiMoodsKey, hiddenTopics
    }

    /// Tolerant decoding so files written by older versions keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        sourcePath = try c.decodeIfPresent(String.self, forKey: .sourcePath) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        recordedAt = try? c.decodeIfPresent(Date.self, forKey: .recordedAt)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        speakers = try c.decodeIfPresent([Speaker].self, forKey: .speakers) ?? []
        utterances = try c.decodeIfPresent([Utterance].self, forKey: .utterances) ?? []
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        chat = try c.decodeIfPresent([ChatMessage].self, forKey: .chat) ?? []
        sectionNotes = try c.decodeIfPresent([String].self, forKey: .sectionNotes)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        summaryVersion = try? c.decodeIfPresent(Int.self, forKey: .summaryVersion)
        vocabularyCorrections = try c.decodeIfPresent([String].self, forKey: .vocabularyCorrections)
        sessionType = (try? c.decodeIfPresent(SessionType.self, forKey: .sessionType)) ?? nil
        meSpeakerKey = try c.decodeIfPresent(String.self, forKey: .meSpeakerKey)
        // Cached AI output: never let a format change stop a transcript from loading.
        aiDebrief = (try? c.decodeIfPresent(AIDebrief.self, forKey: .aiDebrief)) ?? nil
        aiMoods = (try? c.decodeIfPresent([MoodSection].self, forKey: .aiMoods)) ?? nil
        aiAnalysisKey = try? c.decodeIfPresent(String.self, forKey: .aiAnalysisKey)
        aiMoodsKey = try? c.decodeIfPresent(String.self, forKey: .aiMoodsKey)
        hiddenTopics = try? c.decodeIfPresent([String].self, forKey: .hiddenTopics)
    }

    /// The session type in effect: the recording's own, else its folder's, else General.
    public func effectiveSessionType(folder: Folder?) -> SessionType {
        sessionType ?? folder?.sessionType ?? .general
    }

    /// Which speaker is you: the one marked "This is me", else the one whose voice is linked to
    /// your person in the People list (`mePersonID`), else one named `myName`.
    public func resolvedMeKey(myName: String?, mePersonID: UUID? = nil) -> String? {
        if let meSpeakerKey, speaker(meSpeakerKey) != nil { return meSpeakerKey }
        if let mePersonID,
           let s = speakers.first(where: { $0.personID == mePersonID && $0.recognition != .suggested }) {
            return s.id
        }
        guard let name = myName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return speakers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id
    }

    public var sourceURL: URL { URL(fileURLWithPath: sourcePath) }

    public func speakerName(_ key: String) -> String {
        speakers.first(where: { $0.id == key })?.name ?? key
    }

    public func speaker(_ key: String) -> Speaker? {
        speakers.first(where: { $0.id == key })
    }

    public struct SpeakerStat: Identifiable, Sendable {
        public var speaker: Speaker
        public var talkTime: Double
        public var wordCount: Int
        public var share: Double
        public var id: String { speaker.id }
    }

    public var speakerStats: [SpeakerStat] {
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

    /// "[m:ss] Name: text" lines, optionally limited to a time window.
    public func plainText(includeTimestamps: Bool = true, from start: Double? = nil, to end: Double? = nil) -> String {
        utterances
            .filter { u in (start.map { u.end >= $0 } ?? true) && (end.map { u.start <= $0 } ?? true) }
            .map { u in
                let prefix = includeTimestamps ? "[\(TimeFormat.clock(u.start))] " : ""
                return "\(prefix)\(speakerName(u.speakerKey)): \(u.text)"
            }
            .joined(separator: "\n")
    }

    /// Invalidate cached LLM artifacts (e.g. after renaming a speaker).
    public mutating func invalidateChatCaches() {
        sectionNotes = nil
        summary = nil
        summaryVersion = nil
    }
}

public enum TimeFormat {
    /// 75.2 -> "1:15", 3725 -> "1:02:05"
    public static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, sec)
            : String(format: "%d:%02d", m, sec)
    }

    /// SRT uses comma, VTT uses period: 00:01:15,200
    public static func subtitle(_ seconds: Double, separator: Character) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        let h = ms / 3_600_000, m = (ms % 3_600_000) / 60_000, s = (ms % 60_000) / 1000, milli = ms % 1000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, String(separator), milli)
    }

    public static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }

    /// Spoken form for VoiceOver: 75 -> "1 minute 15 seconds".
    public static func spoken(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) hour\(h == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) minute\(m == 1 ? "" : "s")") }
        if sec > 0 || parts.isEmpty { parts.append("\(sec) second\(sec == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }
}
