import Foundation

#if canImport(FoundationModels)
import FoundationModels

/// Shared setup for Apple's on-device model.
@available(macOS 26.0, *)
enum OnDeviceModel {
    /// Apple's guardrails tuned for transforming the user's own text (summaries, notes, tags).
    /// The default guardrails often refuse ordinary meeting transcripts as "likely to be unsafe".
    /// Apple applies the permissive setting to plain-text generation.
    static var transforming: SystemLanguageModel {
        SystemLanguageModel(guardrails: .permissiveContentTransformations)
    }

    /// A fresh session per request: kiku manages context itself, so nothing accumulates past
    /// the model's context window.
    static func session(instructions: String, permissive: Bool) -> LanguageModelSession {
        permissive
            ? LanguageModelSession(model: transforming, instructions: instructions)
            : LanguageModelSession(instructions: instructions)
    }

    /// Load the model ahead of the first request so it isn't slow.
    static func prewarm() {
        guard case .available = SystemLanguageModel.default.availability else { return }
        session(instructions: "You help with recorded conversations.", permissive: true).prewarm()
        AppLog.info("model", "prewarmed")
    }

    /// Maps model errors to kiku's own, so callers can react (shrink the prompt, skip a section).
    static func map(_ error: Error) -> Error {
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return LLMError.contextTooLarge
            case .guardrailViolation: return LLMError.blocked
            default: break
            }
        }
        // Belt and braces: the safety filter's refusal reads "Detected content likely to be unsafe".
        let text = error.localizedDescription.lowercased()
        if text.contains("unsafe") || text.contains("guardrail") { return LLMError.blocked }
        if text.contains("context window") { return LLMError.contextTooLarge }
        return error is LLMError ? error : LLMError.failed(error.localizedDescription)
    }
}
#endif
