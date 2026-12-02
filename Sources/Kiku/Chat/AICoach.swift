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

    /// Writes the debrief. Retries with less context if the prompt is too big for the model.
    static func debrief(for t: KikuCore.Transcript, insights: SessionInsights) async throws -> AIDebrief {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            for budget in [6_000, 3_500] {
                do {
                    let prompt = AICoachingPrompt.debriefPrompt(t, insights, budget: budget)
                    let generated = try await AICoachBackend.debrief(prompt: prompt)
                    return AICoachBackend.convert(generated, transcript: t)
                } catch LLMError.contextTooLarge {
                    continue
                }
            }
            throw LLMError.contextTooLarge
        }
        #endif
        throw LLMError.unavailable("AI coaching needs macOS 26 or later with Apple Intelligence.")
    }

    /// Labels the mood of each section. `progress(done, total)` is called on the main actor.
    static func moods(
        for t: KikuCore.Transcript, sessionType: SessionType,
        progress: @escaping @MainActor (Int, Int) -> Void
    ) async throws -> [MoodSection] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let sections = AICoachingPrompt.moodSections(t)
            var out: [MoodSection] = []
            for (n, section) in sections.enumerated() {
                try Task.checkCancellation()
                await progress(n, sections.count)
                let prompt = AICoachingPrompt.moodPrompt(section: section.text, sessionType: sessionType)
                let (mood, note) = try await AICoachBackend.mood(prompt: prompt)
                out.append(MoodSection(start: section.start, end: section.end, mood: mood, note: note))
            }
            await progress(sections.count, sections.count)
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
@Generable
enum GeneratedMood {
    case enthusiasm, agreement, neutral, confusion, concern, frustration
}

@available(macOS 26.0, *)
@Generable
struct GeneratedMoodResult {
    @Guide(description: "The overall mood of this section of the conversation.")
    var mood: GeneratedMood
    @Guide(description: "One short sentence explaining the mood: who, and about what.")
    var note: String
}

@available(macOS 26.0, *)
enum AICoachBackend {
    static func debrief(prompt: String) async throws -> GeneratedDebrief {
        let session = LanguageModelSession(instructions: AICoachingPrompt.debriefInstructions)
        return try await run { try await session.respond(to: prompt, generating: GeneratedDebrief.self).content }
    }

    static func mood(prompt: String) async throws -> (MoodLabel, String) {
        let session = LanguageModelSession(instructions: AICoachingPrompt.moodInstructions)
        let result = try await run { try await session.respond(to: prompt, generating: GeneratedMoodResult.self).content }
        let label: MoodLabel
        switch result.mood {
        case .enthusiasm: label = .enthusiasm
        case .agreement: label = .agreement
        case .neutral: label = .neutral
        case .confusion: label = .confusion
        case .concern: label = .concern
        case .frustration: label = .frustration
        }
        return (label, result.note.trimmingCharacters(in: .whitespacesAndNewlines))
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

    private static func run<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: throw LLMError.contextTooLarge
            case .guardrailViolation: throw LLMError.blocked
            default: throw LLMError.failed(error.localizedDescription)
            }
        }
    }
}

#endif
