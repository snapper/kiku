import Foundation
import KikuCore

#if canImport(FoundationModels)
import FoundationModels
#endif

// Note: FoundationModels has its own `Transcript` type, so ours is always spelled
// `KikuCore.Transcript` in this file.

/// AI-written coaching with Apple's on-device model: a personal debrief, and mood labels per
/// section. Availability is the same as chat (`ChatEngine.availability`).
enum AICoach {

    /// Load the model ahead of the first request (call when a recording opens).
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { OnDeviceModel.prewarm() }
        #endif
    }

    /// Writes the debrief. Retries with less context if the prompt is too big for the model, and
    /// falls back to a plain-text debrief if Apple's safety filter refuses the structured one.
    static func debrief(for t: KikuCore.Transcript, insights: SessionInsights) async throws -> AIDebrief {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let started = Date()
            defer { AppLog.info("coach", "debrief total: \(AppLog.seconds(since: started))") }
            for budget in [6_000, 3_500] {
                let prompt = AICoachingPrompt.debriefPrompt(t, insights, budget: budget)
                do {
                    let generated = try await AppLog.timed("coach", "debrief (structured, \(prompt.count) chars)") {
                        try await AICoachBackend.debrief(prompt: prompt)
                    }
                    return AICoachBackend.convert(generated, transcript: t)
                } catch LLMError.contextTooLarge {
                    continue
                } catch LLMError.blocked {
                    AppLog.warn("coach", "structured debrief refused by the safety filter; retrying as plain text")
                    let text = try await AppLog.timed("coach", "debrief (plain text, \(prompt.count) chars)") {
                        try await AICoachBackend.plainDebrief(prompt: prompt)
                    }
                    return AIDebrief(summary: text, strengths: [], improvements: [], tryNext: "")
                }
            }
            throw LLMError.contextTooLarge
        }
        #endif
        throw LLMError.unavailable("AI coaching needs macOS 26 or later with Apple Intelligence.")
    }

    /// Labels the mood of each section. A section the safety filter refuses is marked
    /// "Not labelled" and the rest carry on. `progress(done, total)` runs on the main actor.
    static func moods(
        for t: KikuCore.Transcript, sessionType: SessionType,
        progress: @escaping @MainActor (Int, Int) -> Void
    ) async throws -> [MoodSection] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let sections = AICoachingPrompt.moodSections(t)
            let started = Date()
            AppLog.info("coach", "mood labelling: \(sections.count) sections")
            var out: [MoodSection] = []
            var skipped = 0
            for (n, section) in sections.enumerated() {
                try Task.checkCancellation()
                await progress(n, sections.count)
                let prompt = AICoachingPrompt.moodPrompt(section: section.text, sessionType: sessionType)
                do {
                    let reply = try await AppLog.timed("coach", "mood section \(n + 1)/\(sections.count) (\(prompt.count) chars)") {
                        try await AICoachBackend.mood(prompt: prompt)
                    }
                    let (mood, note) = AICoachingPrompt.parseMood(reply)
                    out.append(MoodSection(start: section.start, end: section.end, mood: mood, note: note))
                } catch LLMError.blocked {
                    skipped += 1
                    out.append(MoodSection(
                        start: section.start, end: section.end, mood: .skipped,
                        note: "Apple's safety filter declined to read this part."))
                }
            }
            await progress(sections.count, sections.count)
            AppLog.info("coach", "mood labelling total: \(AppLog.seconds(since: started)), \(skipped) section(s) not labelled")
            return out
        }
        #endif
        throw LLMError.unavailable("AI coaching needs macOS 26 or later with Apple Intelligence.")
    }
}

#if canImport(FoundationModels)

@available(macOS 26.0, *)
@Generable
struct GeneratedPoint {
    @Guide(description: "A short headline for the point, under 10 words.")
    var title: String
    @Guide(description: "One or two sentences: what happened and a concrete suggestion. For things to work on, include an example of what they could say instead.")
    var detail: String
    @Guide(description: "A short exact quote copied from the transcript excerpts that shows this, or an empty string if none fits.")
    var quote: String
    @Guide(description: "The m:ss timestamp of the evidence, copied from the excerpts or observations, or an empty string.")
    var timestamp: String
}

@available(macOS 26.0, *)
@Generable
struct GeneratedDebrief {
    @Guide(description: "Two or three sentences on how the session went overall, written to the person being coached.")
    var summary: String
    @Guide(description: "Two or three specific things that went well.")
    var strengths: [GeneratedPoint]
    @Guide(description: "Two or three specific things to work on, most important first.")
    var improvements: [GeneratedPoint]
    @Guide(description: "One concrete thing to try in the next session, in one sentence.")
    var tryNext: String
}

@available(macOS 26.0, *)
enum AICoachBackend {
    /// Structured debrief (guided generation uses Apple's default guardrails).
    static func debrief(prompt: String) async throws -> GeneratedDebrief {
        let session = OnDeviceModel.session(instructions: AICoachingPrompt.debriefInstructions, permissive: false)
        do {
            return try await session.respond(to: prompt, generating: GeneratedDebrief.self).content
        } catch {
            throw OnDeviceModel.map(error)
        }
    }

    /// Plain-text debrief under the permissive guardrails, used when the structured one is refused.
    static func plainDebrief(prompt: String) async throws -> String {
        let session = OnDeviceModel.session(instructions: AICoachingPrompt.debriefInstructions, permissive: true)
        do {
            let instructions = "\n\nWrite it as a short paragraph, then “Went well:”, “To work on:” and “Try next time:” sections with brief bullet points."
            return try await session.respond(to: prompt + instructions).content
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw OnDeviceModel.map(error)
        }
    }

    /// One "label: reason" line, under the permissive guardrails (they apply to plain text).
    static func mood(prompt: String) async throws -> String {
        let session = OnDeviceModel.session(instructions: AICoachingPrompt.moodInstructions, permissive: true)
        do {
            return try await session.respond(to: prompt).content
        } catch {
            throw OnDeviceModel.map(error)
        }
    }

    /// Converts model output to the stored form, keeping only quotes that really are in the
    /// transcript and timestamps that parse.
    static func convert(_ g: GeneratedDebrief, transcript t: KikuCore.Transcript) -> AIDebrief {
        func point(_ p: GeneratedPoint) -> AIPoint {
            AIPoint(
                title: p.title.trimmingCharacters(in: .whitespacesAndNewlines),
                detail: p.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                quote: AICoachingPrompt.verifiedQuote(p.quote, in: t),
                at: TimeFormat.parseClock(p.timestamp).flatMap { $0 <= t.duration + 1 ? $0 : nil })
        }
        return AIDebrief(
            summary: g.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            strengths: g.strengths.prefix(4).map(point),
            improvements: g.improvements.prefix(4).map(point),
            tryNext: g.tryNext.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

#endif
