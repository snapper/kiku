import Foundation

extension Transcript {
    public mutating func renameSpeaker(_ key: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = speakers.firstIndex(where: { $0.id == key }) else { return }
        speakers[i].name = trimmed
        invalidateChatCaches()
    }

    /// Diarization sometimes splits one person into two clusters; fold `source` into `target`.
    public mutating func mergeSpeaker(_ source: String, into target: String) {
        guard source != target, speaker(target) != nil else { return }
        for i in utterances.indices where utterances[i].speakerKey == source {
            utterances[i].speakerKey = target
        }
        speakers.removeAll { $0.id == source }
        if meSpeakerKey == source { meSpeakerKey = target }
        coalesceAdjacentUtterances()
        invalidateChatCaches()
    }

    public mutating func reassign(utterance id: UUID, to key: String) {
        guard speaker(key) != nil, let i = utterances.firstIndex(where: { $0.id == id }) else { return }
        utterances[i].speakerKey = key
        coalesceAdjacentUtterances()
        invalidateChatCaches()
    }

    /// Number of transcript lines attributed to a speaker.
    public func lineCount(for key: String) -> Int {
        utterances.reduce(0) { $0 + ($1.speakerKey == key ? 1 : 0) }
    }

    /// Removes a speaker. A speaker with no lines is simply deleted; a speaker who has lines
    /// needs `target`, who takes them over (same as merging). The last speaker can't be removed.
    /// - Returns: whether anything changed.
    @discardableResult
    public mutating func removeSpeaker(_ key: String, reassigningTo target: String? = nil) -> Bool {
        guard speakers.count > 1, speaker(key) != nil else { return false }
        if lineCount(for: key) > 0 {
            guard let target, target != key, speaker(target) != nil else { return false }
            mergeSpeaker(key, into: target)
        } else {
            speakers.removeAll { $0.id == key }
            if meSpeakerKey == key { meSpeakerKey = nil }
        }
        return true
    }

    /// Adds a new, empty speaker (e.g. to split someone out by reassigning lines to them).
    @discardableResult
    public mutating func addSpeaker() -> String {
        var n = speakers.count + 1
        while speakers.contains(where: { $0.id == "spk\(n)" }) { n += 1 }
        let key = "spk\(n)"
        let usedColors = Set(speakers.map(\.colorIndex))
        let color = (0..<64).first { !usedColors.contains($0) } ?? n
        speakers.append(Speaker(id: key, name: "Speaker \(n)", colorIndex: color))
        return key
    }

    /// Merge neighbouring utterances by the same speaker separated by a short pause.
    public mutating func coalesceAdjacentUtterances(maxGap: Double = 1.5) {
        var merged: [Utterance] = []
        for u in utterances {
            if var last = merged.last, last.speakerKey == u.speakerKey, u.start - last.end <= maxGap {
                last.end = max(last.end, u.end)
                last.text += " " + u.text
                last.words += u.words
                merged[merged.count - 1] = last
            } else {
                merged.append(u)
            }
        }
        utterances = merged
    }

    /// After re-transcribing, give the new speaker clusters the names the user had assigned,
    /// matching each new speaker to the old speaker it overlaps most in time.
    /// Only names the user changed (not "Speaker N") are carried, and each at most once.
    public mutating func carryOverSpeakerNames(from old: Transcript, minimumShare: Double = 0.5) {
        // overlap[newKey][oldKey] = seconds both were attributed the same audio
        var overlap: [String: [String: Double]] = [:]
        var newTime: [String: Double] = [:]
        for n in utterances {
            newTime[n.speakerKey, default: 0] += n.end - n.start
            for o in old.utterances where o.end > n.start && o.start < n.end {
                overlap[n.speakerKey, default: [:]][o.speakerKey, default: 0] += min(n.end, o.end) - max(n.start, o.start)
            }
        }
        var pairs: [(new: String, old: String, seconds: Double)] = []
        for (newKey, row) in overlap {
            for (oldKey, seconds) in row { pairs.append((newKey, oldKey, seconds)) }
        }
        pairs.sort { $0.seconds > $1.seconds }

        var usedNew = Set<String>(), usedOld = Set<String>()
        for p in pairs where !usedNew.contains(p.new) && !usedOld.contains(p.old) {
            guard let oldSpeaker = old.speaker(p.old), !Vocabulary.isDefaultSpeakerName(oldSpeaker.name),
                  p.seconds >= minimumShare * (newTime[p.new] ?? .infinity),
                  let i = speakers.firstIndex(where: { $0.id == p.new })
            else { continue }
            speakers[i].name = oldSpeaker.name
            speakers[i].personID = oldSpeaker.personID
            speakers[i].recognition = oldSpeaker.recognition
            usedNew.insert(p.new)
            usedOld.insert(p.old)
        }
    }
}
