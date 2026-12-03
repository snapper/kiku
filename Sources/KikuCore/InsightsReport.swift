import Foundation

/// Human- and LLM-readable write-up of `SessionInsights` (export and the MCP server).
public enum InsightsReport {
    public static func markdown(_ t: Transcript, _ i: SessionInsights) -> String {
        func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
        func tone(_ x: Double?) -> String {
            guard let x else { return "–" }
            // Apple's sentiment scorer reads everyday speech as slightly negative (~-0.2), so the
            // neutral band is shifted and wide.
            let label = x > 0.2 ? "positive" : (x < -0.45 ? "negative" : "neutral")
            return String(format: "%@ (%+.2f)", label, x)
        }

        var md = "# Insights: \(t.title)\n\n"
        let me = i.meKey.flatMap { t.speaker($0)?.name }
        md += "*\(i.sessionType.label) · \(TimeFormat.duration(i.duration)) · \(i.speakers.filter { $0.talkTime > 0 }.count) speakers"
        if let me { md += " · you: \(me)" }
        md += "*\n\n"

        md += "## At a glance\n\n"
        md += "- Talking: \(pct(i.duration > 0 ? i.speechTime / i.duration : 0)) of the time; longest silence \(i.longestSilence.map { "\(TimeFormat.duration($0.duration)) at \(TimeFormat.clock($0.start))" } ?? "under 3s")\n"
        if let balance = i.balance { md += "- Balance of talk time: \(Int((balance * 100).rounded()))/100 (100 = perfectly even)\n" }
        md += "- Questions asked: \(i.questions) · Interruptions: \(i.interruptions) · Turn changes: \(String(format: "%.1f", i.turnsPerMinute)) per minute\n"
        md += "- Overall tone: \(tone(i.overallTone)) (estimated from wording by Apple's sentiment scorer, which reads everyday speech as slightly negative; a rough signal)\n\n"

        let strengths = i.tips.filter { $0.kind == .strength }
        let improve = i.tips.filter { $0.kind == .improve }
        let notes = i.tips.filter { $0.kind == .note }
        func list(_ tips: [CoachingTip]) -> String {
            tips.map { tip in
                "- **\(tip.title)**\(tip.at.map { " (at \(TimeFormat.clock($0)))" } ?? ""). \(tip.detail)"
            }.joined(separator: "\n") + "\n\n"
        }
        if !i.tips.isEmpty {
            md += "## Coaching\n\n"
            if !strengths.isEmpty { md += "### What went well\n\n" + list(strengths) }
            if !improve.isEmpty { md += "### To work on\n\n" + list(improve) }
            if !notes.isEmpty { md += "### Worth noting\n\n" + list(notes) }
        }

        if let d = t.aiDebrief {
            md += "## AI debrief\n\n"
            md += "_Written on-device by Apple Intelligence on \(d.generatedAt.formatted(date: .abbreviated, time: .shortened))._\n\n"
            md += d.summary + "\n\n"
            func points(_ title: String, _ ps: [AIPoint]) {
                guard !ps.isEmpty else { return }
                md += "### \(title)\n\n"
                for p in ps {
                    md += "- **\(p.title)**\(p.at.map { " (at \(TimeFormat.clock($0)))" } ?? ""). \(p.detail)"
                    if let q = p.quote { md += " “\(q)”" }
                    md += "\n"
                }
                md += "\n"
            }
            points("Went well", d.strengths)
            points("To work on", d.improvements)
            if !d.tryNext.isEmpty { md += "**Try next time:** \(d.tryNext)\n\n" }
        }

        if let moods = t.aiMoods, !moods.isEmpty {
            md += "## Mood by section\n\n"
            for m in moods {
                md += "- \(TimeFormat.clock(m.start))–\(TimeFormat.clock(m.end)): **\(m.mood.label)**. \(m.note)\n"
            }
            md += "\n"
        }

        md += "## Speakers\n\n"
        md += "| Speaker | Talk time | Share | Turns | Longest turn | Pace (wpm) | Questions | Fillers /100w | Interruptions (made/received) | Tone |\n"
        md += "|---|---|---|---|---|---|---|---|---|---|\n"
        for s in i.speakers {
            let name = s.speaker.name + (s.id == i.meKey ? " (you)" : "")
            md += "| \(name) | \(TimeFormat.duration(s.talkTime)) | \(pct(s.share)) | \(s.turns) | "
            md += "\(s.longestTurn.map { "\(TimeFormat.duration($0.duration)) at \(TimeFormat.clock($0.start))" } ?? "–") | "
            md += "\(s.wordsPerMinute.map { "\(Int($0))" } ?? "–") | \(s.questions) | \(String(format: "%.1f", s.fillersPer100Words)) | "
            md += "\(s.interruptionsMade)/\(s.interruptionsReceived) | \(tone(s.tone)) |\n"
        }
        md += "\n"

        if !i.topics.isEmpty {
            md += "## Hot topics\n\n"
            for topic in i.topics {
                let who = topic.speakerKeys.compactMap { t.speaker($0)?.name }.joined(separator: ", ")
                md += "- **\(topic.phrase)**: \(topic.mentions) mentions, first at \(TimeFormat.clock(topic.firstMention))\(who.isEmpty ? "" : " (\(who))")\n"
            }
            md += "\n"
        }

        md += "_Generated on-device by kiku. Counts come from the transcript, so filler words may be under-counted; tone is estimated from wording by Apple's on-device sentiment model._\n"
        return md
    }
}
