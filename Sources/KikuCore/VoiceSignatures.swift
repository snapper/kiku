import Foundation

/// A voiceprint captured from one speaker in one recording (L2-normalised speaker embedding).
public struct Voiceprint: Codable, Hashable, Sendable {
    public var vector: [Float]
    public var transcriptID: UUID
    public var addedAt: Date

    public init(vector: [Float], transcriptID: UUID, addedAt: Date = Date()) {
        self.vector = vector
        self.transcriptID = transcriptID
        self.addedAt = addedAt
    }
}

/// Someone kiku can recognise by voice. Created when you name a speaker that has a voiceprint.
public struct Person: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// The app's user.
    public var isMe: Bool
    /// Voiceprints from separate recordings, oldest first (capped at `VoiceLibrary.maxVoiceprints`).
    public var voiceprints: [Voiceprint]
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, isMe: Bool = false, voiceprints: [Voiceprint] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.isMe = isMe
        self.voiceprints = voiceprints
        self.createdAt = createdAt
    }
}

/// How a speaker came to be linked to a person.
public enum Recognition: String, Codable, Sendable {
    /// Matched by voice with high confidence; named automatically.
    case automatic
    /// Matched by voice with medium confidence; named tentatively, waiting for you to confirm.
    case suggested
    /// You named or confirmed this speaker.
    case confirmed
}

public enum VoiceMatch {
    /// Cosine distance below which a match is confident enough to name automatically.
    public static let automaticThreshold: Float = 0.45
    /// Cosine distance below which a match is suggested for confirmation.
    public static let suggestionThreshold: Float = 0.60
    /// The best person must be at least this much closer than the next best to be automatic.
    public static let minimumMargin: Float = 0.08

    public struct Result: Equatable, Sendable {
        public var personID: UUID
        public var distance: Float
        public var recognition: Recognition
    }

    public static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        guard na > 0, nb > 0 else { return .infinity }
        return 1 - dot / (na.squareRoot() * nb.squareRoot())
    }

    /// Distance from a voiceprint to a person: the nearest of their stored voiceprints
    /// (people sound different across rooms and microphones, so nearest beats an average).
    public static func distance(_ vector: [Float], to person: Person) -> Float {
        person.voiceprints.map { cosineDistance(vector, $0.vector) }.min() ?? .infinity
    }

    /// Matches speakers to people one-to-one, closest pairs first.
    public static func assign(speakers: [(key: String, vector: [Float])], people: [Person]) -> [String: Result] {
        guard !speakers.isEmpty, !people.isEmpty else { return [:] }
        var table: [(key: String, person: UUID, distance: Float)] = []
        var bestTwo: [String: [Float]] = [:]
        for s in speakers {
            let distances = people.map { (id: $0.id, d: distance(s.vector, to: $0)) }
            for d in distances where d.d < suggestionThreshold { table.append((s.key, d.id, d.d)) }
            bestTwo[s.key] = Array(distances.map(\.d).sorted().prefix(2))
        }
        table.sort { $0.distance < $1.distance }

        var result: [String: Result] = [:]
        var usedPeople = Set<UUID>()
        for row in table where result[row.key] == nil && !usedPeople.contains(row.person) {
            let two = bestTwo[row.key] ?? []
            let margin = two.count > 1 ? two[1] - two[0] : .infinity
            let confident = row.distance < automaticThreshold && margin >= minimumMargin
            result[row.key] = Result(personID: row.person, distance: row.distance, recognition: confident ? .automatic : .suggested)
            usedPeople.insert(row.person)
        }
        return result
    }
}

/// Pure operations linking a transcript's speakers to the People list.
public enum VoiceLibrary {
    public static let maxVoiceprints = 20

    /// Name unnamed speakers whose voice matches someone in `people`.
    /// Speakers you've already named are left alone.
    public static func recognise(_ t: inout Transcript, people: [Person]) {
        let alreadyLinked = Set(t.speakers.compactMap(\.personID))
        let candidates = t.speakers.compactMap { s -> (key: String, vector: [Float])? in
            guard let v = s.voiceprint, s.personID == nil, Vocabulary.isDefaultSpeakerName(s.name) else { return nil }
            return (s.id, v)
        }
        let matches = VoiceMatch.assign(speakers: candidates, people: people.filter { !alreadyLinked.contains($0.id) })
        for (key, match) in matches {
            guard let i = t.speakers.firstIndex(where: { $0.id == key }),
                  let person = people.first(where: { $0.id == match.personID }) else { continue }
            t.speakers[i].name = person.name
            t.speakers[i].personID = person.id
            t.speakers[i].recognition = match.recognition
            if person.isMe, match.recognition == .automatic, t.meSpeakerKey == nil { t.meSpeakerKey = key }
        }
        if !matches.isEmpty { t.invalidateChatCaches() }
    }

    /// You named a speaker: rename them and, if they have a voiceprint, file it under that person
    /// (creating them if needed). A voiceprint previously filed under someone else moves.
    public static func name(_ t: inout Transcript, speaker key: String, as newName: String, people: inout [Person]) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = t.speakers.firstIndex(where: { $0.id == key }) else { return }
        unfile(t.id, from: t.speakers[i].personID, people: &people)
        t.renameSpeaker(key, to: name)

        if Vocabulary.isDefaultSpeakerName(name) {
            t.speakers[i].personID = nil
            t.speakers[i].recognition = nil
            return
        }
        guard let vector = t.speakers[i].voiceprint else {
            // No voiceprint (e.g. transcribed before voice signatures): link by name if known.
            if let existing = people.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                t.speakers[i].personID = existing.id
                t.speakers[i].recognition = .confirmed
            } else {
                t.speakers[i].personID = nil
                t.speakers[i].recognition = nil
            }
            return
        }
        let pid = file(vector, from: t.id, as: name, people: &people)
        t.speakers[i].personID = pid
        t.speakers[i].recognition = .confirmed
        if t.meSpeakerKey == key, let p = people.firstIndex(where: { $0.id == pid }) { setMe(p, in: &people) }
    }

    /// "Yes, that's them": confirm a suggested or automatic match, strengthening their voiceprint.
    public static func confirm(_ t: inout Transcript, speaker key: String, people: inout [Person]) {
        guard let i = t.speakers.firstIndex(where: { $0.id == key }), let pid = t.speakers[i].personID,
              let p = people.firstIndex(where: { $0.id == pid }) else { return }
        t.speakers[i].recognition = .confirmed
        if let v = t.speakers[i].voiceprint { add(Voiceprint(vector: v, transcriptID: t.id), to: &people[p]) }
        if people[p].isMe, t.meSpeakerKey == nil { t.meSpeakerKey = key }
    }

    /// "No, that's not them": undo a voice match and go back to the default name.
    public static func reject(_ t: inout Transcript, speaker key: String, people: inout [Person]) {
        guard let i = t.speakers.firstIndex(where: { $0.id == key }) else { return }
        unfile(t.id, from: t.speakers[i].personID, people: &people)
        t.speakers[i].name = defaultName(for: key, in: t)
        t.speakers[i].personID = nil
        t.speakers[i].recognition = nil
        if t.meSpeakerKey == key { t.meSpeakerKey = nil }
        t.invalidateChatCaches()
    }

    /// "This is me" on or off. Marks the linked person as you (only one person can be).
    public static func setMe(_ t: inout Transcript, speaker key: String, isMe: Bool, people: inout [Person]) {
        guard let i = t.speakers.firstIndex(where: { $0.id == key }) else { return }
        if isMe {
            t.meSpeakerKey = key
            if let pid = t.speakers[i].personID, let p = people.firstIndex(where: { $0.id == pid }) { setMe(p, in: &people) }
        } else {
            if t.meSpeakerKey == key { t.meSpeakerKey = nil }
            if let pid = t.speakers[i].personID, let p = people.firstIndex(where: { $0.id == pid }) { people[p].isMe = false }
        }
    }

    /// Learn from speakers that already carry a name you gave them (e.g. names carried over when
    /// re-transcribing an older recording, which now has voiceprints).
    public static func enrollNamedSpeakers(_ t: inout Transcript, people: inout [Person]) {
        for i in t.speakers.indices {
            let s = t.speakers[i]
            guard let v = s.voiceprint, !Vocabulary.isDefaultSpeakerName(s.name),
                  s.recognition == nil || s.recognition == .confirmed else { continue }
            let pid = file(v, from: t.id, as: s.name, people: &people)
            t.speakers[i].personID = pid
            t.speakers[i].recognition = .confirmed
            if t.meSpeakerKey == s.id, let p = people.firstIndex(where: { $0.id == pid }) { setMe(p, in: &people) }
        }
    }

    /// Forget a person: delete their stored voiceprints and the voiceprints on every speaker
    /// linked to them, and unlink those speakers. Names in transcripts stay.
    public static func forget(person id: UUID, people: inout [Person], transcripts: inout [Transcript]) {
        people.removeAll { $0.id == id }
        for t in transcripts.indices {
            for s in transcripts[t].speakers.indices where transcripts[t].speakers[s].personID == id {
                transcripts[t].speakers[s].personID = nil
                transcripts[t].speakers[s].recognition = nil
                transcripts[t].speakers[s].voiceprint = nil
            }
        }
    }

    /// Rename a person everywhere their voice is linked.
    public static func rename(person id: UUID, to newName: String, people: inout [Person], transcripts: inout [Transcript]) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let p = people.firstIndex(where: { $0.id == id }) else { return }
        people[p].name = name
        for t in transcripts.indices {
            for s in transcripts[t].speakers.indices where transcripts[t].speakers[s].personID == id {
                transcripts[t].speakers[s].name = name
            }
            transcripts[t].invalidateChatCaches()
        }
    }

    // MARK: - Helpers

    /// File a voiceprint under the person with `name` (case-insensitive), creating them if needed.
    @discardableResult
    static func file(_ vector: [Float], from transcriptID: UUID, as name: String, people: inout [Person]) -> UUID {
        let p: Int
        if let existing = people.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            p = existing
        } else {
            people.append(Person(name: name))
            p = people.count - 1
        }
        add(Voiceprint(vector: vector, transcriptID: transcriptID), to: &people[p])
        return people[p].id
    }

    /// One voiceprint per person per recording; the newest replaces an older one from the same recording.
    static func add(_ print: Voiceprint, to person: inout Person) {
        person.voiceprints.removeAll { $0.transcriptID == print.transcriptID }
        person.voiceprints.append(print)
        if person.voiceprints.count > maxVoiceprints {
            person.voiceprints.removeFirst(person.voiceprints.count - maxVoiceprints)
        }
    }

    static func unfile(_ transcriptID: UUID, from personID: UUID?, people: inout [Person]) {
        guard let personID, let p = people.firstIndex(where: { $0.id == personID }) else { return }
        people[p].voiceprints.removeAll { $0.transcriptID == transcriptID }
    }

    static func setMe(_ index: Int, in people: inout [Person]) {
        for i in people.indices { people[i].isMe = (i == index) }
    }

    /// "spk3" -> "Speaker 3"; falls back to the speaker's position.
    static func defaultName(for key: String, in t: Transcript) -> String {
        if key.hasPrefix("spk"), let n = Int(key.dropFirst(3)) { return "Speaker \(n)" }
        let n = (t.speakers.firstIndex { $0.id == key } ?? 0) + 1
        return "Speaker \(n)"
    }
}
