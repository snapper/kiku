import Foundation

/// What kind of session a recording is. Decides who gets coached and which benchmarks apply.
/// Set on a folder (default for its recordings) and overridable per recording.
public enum SessionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case general
    case presentation
    case workshop
    case coaching
    case clientCall
    case teamMeeting

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .general: return "General"
        case .presentation: return "Presentation / talk"
        case .workshop: return "Workshop / teaching"
        case .coaching: return "Coaching / 1:1"
        case .clientCall: return "Client / sales call"
        case .teamMeeting: return "Team meeting"
        }
    }

    public var summary: String {
        switch self {
        case .general: return "Balanced view of everyone."
        case .presentation: return "Coaches the presenter: pace, filler words, energy, audience questions."
        case .workshop: return "Coaches you as facilitator, and shows how evenly participants took part."
        case .coaching: return "Coaches you as coach: listening, open questions, room for the other person."
        case .clientCall: return "Coaches you: listening, questions, the client's concerns and next steps."
        case .teamMeeting: return "Looks at the group: balance, interruptions, hot topics."
        }
    }

    /// Lower-case noun used in coaching sentences ("in a workshop…").
    var noun: String {
        switch self {
        case .general: return "session"
        case .presentation: return "presentation"
        case .workshop: return "workshop"
        case .coaching: return "coaching session"
        case .clientCall: return "client call"
        case .teamMeeting: return "team meeting"
        }
    }

    /// Whether personal coaching needs to know which speaker is you.
    public var wantsMe: Bool {
        switch self {
        case .workshop, .coaching, .clientCall: return true
        case .general, .presentation, .teamMeeting: return false
        }
    }

    public var benchmarks: SessionBenchmarks {
        switch self {
        case .general:
            return SessionBenchmarks(myMaxShare: nil, pace: 120...170, maxMonologue: 180, minQuestionsPer10Min: nil, minBalance: nil)
        case .presentation:
            return SessionBenchmarks(myMaxShare: nil, pace: 120...160, maxMonologue: nil, minQuestionsPer10Min: nil, minBalance: nil)
        case .workshop:
            return SessionBenchmarks(myMaxShare: 0.40, pace: 120...165, maxMonologue: 120, minQuestionsPer10Min: 3, minBalance: 0.6)
        case .coaching:
            return SessionBenchmarks(myMaxShare: 0.35, pace: 100...160, maxMonologue: 90, minQuestionsPer10Min: 4, minBalance: nil)
        case .clientCall:
            return SessionBenchmarks(myMaxShare: 0.45, pace: 120...165, maxMonologue: 150, minQuestionsPer10Min: 2, minBalance: nil)
        case .teamMeeting:
            return SessionBenchmarks(myMaxShare: nil, pace: 120...170, maxMonologue: 180, minQuestionsPer10Min: nil, minBalance: 0.7)
        }
    }
}

/// Rule-of-thumb targets used for coaching. Deliberately simple and visible to the user.
public struct SessionBenchmarks: Sendable, Equatable {
    /// Your talk-time share should stay at or below this.
    public var myMaxShare: Double?
    /// Comfortable speaking pace, words per minute.
    public var pace: ClosedRange<Double>
    /// Longest stretch of talking without a break, in seconds.
    public var maxMonologue: Double?
    /// Questions you ask per 10 minutes.
    public var minQuestionsPer10Min: Double?
    /// How evenly the group shared talk time (0 = one voice, 1 = perfectly even).
    public var minBalance: Double?
}
