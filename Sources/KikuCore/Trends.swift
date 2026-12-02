import Foundation

// MARK: - Recording dates

public enum RecordingDate {
    /// Best guess at when a recording was made. A date in the filename wins (Plaud, Audio Hijack
    /// and most recorders put one there); otherwise the earlier of the file's creation and
    /// modification dates; otherwise nil.
    public static func guess(fileName: String, created: Date?, modified: Date?) -> Date? {
        if let fromName = fromFileName(fileName) { return fromName }
        return [created, modified].compactMap { $0 }.min()
    }

    /// Finds a date like 2026-11-03, 2026_11_03 or 20261103 (optionally followed by a time such as
    /// 10-15-23, 10_15, 101523 or T10:15) in a filename, read in the current time zone.
    public static func fromFileName(_ name: String) -> Date? {
        let pattern = #"(20\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?:[ T_\-]+([01]\d|2[0-3])[-_.:h]?([0-5]\d)(?:[-_.:m]?([0-5]\d))?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))
        else { return nil }
        func group(_ i: Int) -> Int? {
            guard let r = Range(m.range(at: i), in: name) else { return nil }
            return Int(name[r])
        }
        var c = DateComponents()
        c.year = group(1); c.month = group(2); c.day = group(3)
        c.hour = group(4) ?? 12; c.minute = group(5) ?? 0; c.second = group(6) ?? 0
        return Calendar.current.date(from: c)
    }

    /// The file's creation and modification dates, if it still exists.
    public static func fileDates(_ url: URL) -> (created: Date?, modified: Date?) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.creationDate] as? Date, attrs?[.modificationDate] as? Date)
    }
}

// MARK: - Trends

public enum TrendMetric: String, CaseIterable, Identifiable, Sendable {
    case talkShare, pace, questionsPer10Min, longestMonologue, fillersPer100Words, interruptions, tone

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .talkShare: return "Your talk share"
        case .pace: return "Pace"
        case .questionsPer10Min: return "Questions you asked"
        case .longestMonologue: return "Longest stretch talking"
        case .fillersPer100Words: return "Filler words"
        case .interruptions: return "Times you cut in"
        case .tone: return "Tone of your wording"
        }
    }

    public var unit: String {
        switch self {
        case .talkShare: return "% of talk time"
        case .pace: return "words per minute"
        case .questionsPer10Min: return "per 10 minutes"
        case .longestMonologue: return "minutes"
        case .fillersPer100Words: return "per 100 words"
        case .interruptions: return "per session"
        case .tone: return "−1 negative … +1 positive"
        }
    }

    enum Better { case lower, higher, inRange, none }

    var better: Better {
        switch self {
        case .talkShare, .longestMonologue, .fillersPer100Words, .interruptions: return .lower
        case .questionsPer10Min, .tone: return .higher
        case .pace: return .inRange
        }
    }

    /// Smallest change worth calling a trend.
    var meaningfulChange: Double {
        switch self {
        case .talkShare: return 0.05
        case .pace: return 10
        case .questionsPer10Min: return 1
        case .longestMonologue: return 30
        case .fillersPer100Words: return 0.5
        case .interruptions: return 1
        case .tone: return 0.1
        }
    }

    /// Human-readable value.
    public func format(_ v: Double) -> String {
        switch self {
        case .talkShare: return "\(Int((v * 100).rounded()))%"
        case .pace: return "\(Int(v.rounded())) wpm"
        case .questionsPer10Min: return String(format: "%.1f", v)
        case .longestMonologue: return TimeFormat.duration(v)
        case .fillersPer100Words: return String(format: "%.1f", v)
        case .interruptions: return "\(Int(v.rounded()))"
        case .tone: return String(format: "%+.2f", v)
        }
    }
}

public enum TrendDirection: String, Sendable {
    case improving, worsening, steady, notEnoughData

    public var label: String {
        switch self {
        case .improving: return "Improving"
        case .worsening: return "Getting worse"
        case .steady: return "Steady"
        case .notEnoughData: return "Not enough sessions yet"
        }
    }
}

public struct TrendPoint: Identifiable, Sendable, Hashable {
    public var transcriptID: UUID
    public var title: String
    public var date: Date
    public var value: Double
    public var id: UUID { transcriptID }
}

public struct TrendSeries: Identifiable, Sendable {
    public var metric: TrendMetric
    public var points: [TrendPoint]
    /// The target zone to draw (from the session type's benchmarks), if any.
    public var target: ClosedRange<Double>?
    public var direction: TrendDirection
    public var summary: String
    public var id: String { metric.rawValue }
}

public struct SessionRow: Identifiable, Sendable, Hashable {
    public var transcriptID: UUID
    public var title: String
    public var date: Date
    public var sessionType: SessionType
    public var duration: Double
    /// Whether "you" were identified in this recording.
    public var hasMe: Bool
    public var id: UUID { transcriptID }
}

/// One person's participation across the folder.
public struct PersonTrend: Identifiable, Sendable {
    /// Person ID if linked by voice, else the lower-cased name.
    public var key: String
    public var name: String
    public var isMe: Bool
    /// Talk-time share per recording they were in.
    public var shares: [UUID: Double]
    public var direction: TrendDirection
    public var summary: String
    public var id: String { key }
}

public struct FolderTrends: Sendable {
    public var sessions: [SessionRow]
    public var mySeries: [TrendSeries]
    public var people: [PersonTrend]
    public var highlights: [String]
    public var mainSessionType: SessionType
}

public enum TrendsEngine {

    /// - Parameters:
    ///   - myName / mePersonID: how "you" are recognised (as in Insights).
    ///   - folder: supplies the default session type for recordings without their own.
    public static func compute(
        _ transcripts: [Transcript],
        folder: Folder?,
        myName: String?,
        mePersonID: UUID?,
        toneScorer: ((String) -> Double?)? = nil
    ) -> FolderTrends {
        let scorer = toneScorer ?? NaturalLanguageTone.makeScorer()
        let ordered = transcripts.sorted { date(of: $0) < date(of: $1) }

        var sessions: [SessionRow] = []
        var values: [TrendMetric: [TrendPoint]] = [:]
        var people: [String: (name: String, isMe: Bool, shares: [UUID: Double])] = [:]
        var typeCounts: [SessionType: Int] = [:]

        for t in ordered {
            let type = t.effectiveSessionType(folder: folder)
            typeCounts[type, default: 0] += 1
            let meKey = t.resolvedMeKey(myName: myName, mePersonID: mePersonID)
            let insights = InsightsEngine.analyze(t, sessionType: type, meKey: meKey, toneScorer: scorer, includeTopics: false)
            let when = date(of: t)
            sessions.append(SessionRow(transcriptID: t.id, title: t.title, date: when, sessionType: type,
                                       duration: insights.duration, hasMe: meKey != nil))

            if let meKey, let me = insights.speaker(meKey), me.talkTime > 0 {
                func add(_ metric: TrendMetric, _ v: Double?) {
                    guard let v, v.isFinite else { return }
                    values[metric, default: []].append(TrendPoint(transcriptID: t.id, title: t.title, date: when, value: v))
                }
                add(.talkShare, me.share)
                add(.pace, me.wordsPerMinute)
                add(.questionsPer10Min, insights.duration >= 180 ? Double(me.questions) / (insights.duration / 600) : nil)
                add(.longestMonologue, me.longestTurn?.duration)
                add(.fillersPer100Words, me.words >= 100 ? me.fillersPer100Words : nil)
                add(.interruptions, Double(me.interruptionsMade))
                add(.tone, me.tone)
            }

            for s in insights.speakers where s.talkTime > 0 {
                let speaker = s.speaker
                let key: String
                if let pid = speaker.personID, speaker.recognition != .suggested {
                    key = pid.uuidString
                } else if !Vocabulary.isDefaultSpeakerName(speaker.name) {
                    key = speaker.name.lowercased()
                } else {
                    continue  // unnamed speakers can't be followed across recordings
                }
                var entry = people[key] ?? (speaker.name, false, [:])
                entry.name = speaker.name
                entry.isMe = entry.isMe || s.id == meKey
                entry.shares[t.id] = s.share
                people[key] = entry
            }
        }

        let mainType = typeCounts.max { $0.value < $1.value }?.key ?? folder?.sessionType ?? .general
        let b = mainType.benchmarks
        let mySeries: [TrendSeries] = TrendMetric.allCases.compactMap { metric in
            guard let points = values[metric], !points.isEmpty else { return nil }
            let target: ClosedRange<Double>? = {
                switch metric {
                case .talkShare: return b.myMaxShare.map { 0...$0 }
                case .pace: return b.pace
                case .questionsPer10Min: return b.minQuestionsPer10Min.map { $0...max($0 * 3, (points.map(\.value).max() ?? $0) + 1) }
                case .longestMonologue: return b.maxMonologue.map { 0...$0 }
                case .fillersPer100Words: return 0...3
                case .interruptions, .tone: return nil
                }
            }()
            let direction = trend(points.map(\.value), metric: metric, target: target)
            return TrendSeries(metric: metric, points: points, target: target, direction: direction,
                               summary: summary(metric, points, direction, target))
        }

        let orderIndex = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.id, $0) })
        let personTrends: [PersonTrend] = people.map { key, entry in
            let series = entry.shares.sorted { (orderIndex[$0.key] ?? 0) < (orderIndex[$1.key] ?? 0) }.map(\.value)
            let direction = participationTrend(series)
            return PersonTrend(key: key, name: entry.name, isMe: entry.isMe, shares: entry.shares,
                               direction: direction, summary: participationSummary(entry.name, series, direction))
        }
        .sorted { ($0.isMe ? 1 : 0, $0.shares.count) > ($1.isMe ? 1 : 0, $1.shares.count) }

        var highlights: [String] = []
        for s in mySeries where s.direction == .improving { highlights.append("✓ \(s.summary)") }
        for s in mySeries where s.direction == .worsening { highlights.append("↗ \(s.summary)") }
        for p in personTrends where !p.isMe && p.direction == .worsening { highlights.append("• \(p.summary)") }
        let missingMe = sessions.filter { !$0.hasMe }.count
        if missingMe > 0, mainType.wantsMe || !mySeries.isEmpty {
            highlights.append("You weren't identified in \(missingMe) of \(sessions.count) recordings. Mark “This is me” in them to include them.")
        }

        return FolderTrends(sessions: sessions, mySeries: mySeries, people: personTrends,
                            highlights: highlights, mainSessionType: mainType)
    }

    public static func date(of t: Transcript) -> Date { t.recordedAt ?? t.createdAt }

    /// Compares the later sessions with the earlier ones.
    static func trend(_ values: [Double], metric: TrendMetric, target: ClosedRange<Double>?) -> TrendDirection {
        guard values.count >= 3 else { return .notEnoughData }
        let span = values.count >= 6 ? values.count / 3 : values.count / 2
        let early = mean(Array(values.prefix(span))), late = mean(Array(values.suffix(span)))
        switch metric.better {
        case .none:
            return .steady
        case .inRange:
            guard let target else { return .steady }
            func distance(_ v: Double) -> Double { v < target.lowerBound ? target.lowerBound - v : max(0, v - target.upperBound) }
            let change = distance(early) - distance(late)
            if abs(change) < metric.meaningfulChange { return .steady }
            return change > 0 ? .improving : .worsening
        case .lower, .higher:
            let delta = late - early
            if abs(delta) < metric.meaningfulChange { return .steady }
            let wentDown = delta < 0
            return (metric.better == .lower) == wentDown ? .improving : .worsening
        }
    }

    /// For participation, "worsening" means someone has gone noticeably quieter recently.
    static func participationTrend(_ shares: [Double]) -> TrendDirection {
        guard shares.count >= 3 else { return .notEnoughData }
        let recent = mean(Array(shares.suffix(2))), earlier = mean(Array(shares.dropLast(2)))
        if earlier >= 0.08, recent < earlier * 0.5 { return .worsening }
        if recent > earlier * 1.5, recent - earlier >= 0.05 { return .improving }
        return .steady
    }

    static func summary(_ metric: TrendMetric, _ points: [TrendPoint], _ d: TrendDirection, _ target: ClosedRange<Double>?) -> String {
        guard let first = points.first, let last = points.last else { return metric.label }
        var s = "\(metric.label): \(metric.format(first.value)) → \(metric.format(last.value)) over \(points.count) session\(points.count == 1 ? "" : "s")"
        if let target {
            switch metric.better {
            case .lower: s += " (aim ≤ \(metric.format(target.upperBound)))"
            case .higher: s += " (aim ≥ \(metric.format(target.lowerBound)))"
            case .inRange: s += " (aim \(metric.format(target.lowerBound))–\(metric.format(target.upperBound)))"
            case .none: break
            }
        }
        if d == .improving || d == .worsening { s += ". \(d.label)." }
        return s
    }

    static func participationSummary(_ name: String, _ shares: [Double], _ d: TrendDirection) -> String {
        func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
        switch d {
        case .worsening:
            return "\(name) has been quieter lately (\(pct(mean(Array(shares.dropLast(2))))) → \(pct(mean(Array(shares.suffix(2))))) of talk time)"
        case .improving:
            return "\(name) is speaking up more (\(pct(mean(Array(shares.dropLast(2))))) → \(pct(mean(Array(shares.suffix(2))))) of talk time)"
        case .steady:
            return "\(name): steady at about \(pct(mean(shares))) of talk time"
        case .notEnoughData:
            return "\(name): in \(shares.count) session\(shares.count == 1 ? "" : "s") so far"
        }
    }

    static func mean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
}

// MARK: - Report

public enum TrendsReport {
    public static func markdown(folderName: String, _ trends: FolderTrends) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        var md = "# Trends: \(folderName)\n\n"
        md += "*\(trends.sessions.count) recordings · mostly \(trends.mainSessionType.label)"
        if let first = trends.sessions.first, let last = trends.sessions.last {
            md += " · \(df.string(from: first.date)) – \(df.string(from: last.date))"
        }
        md += "*\n\n"
        if !trends.highlights.isEmpty {
            md += "## Highlights\n\n" + trends.highlights.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !trends.mySeries.isEmpty {
            md += "## You, session by session\n\n"
            for s in trends.mySeries {
                md += "### \(s.metric.label) (\(s.direction.label))\n\n"
                md += s.points.map { "- \(df.string(from: $0.date)), \($0.title): \(s.metric.format($0.value))" }.joined(separator: "\n") + "\n\n"
            }
        }
        if !trends.people.isEmpty {
            md += "## Participation\n\n"
            for p in trends.people { md += "- \(p.summary)\(p.isMe ? " (you)" : "")\n" }
            md += "\n"
        }
        md += "_Computed on-device by kiku from the transcripts. Dates are recording dates where known._\n"
        return md
    }
}
