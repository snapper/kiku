import Foundation
import XCTest

@testable import KikuCore

final class AICoachingTests: XCTestCase {
    private func longTranscript(minutes: Int) -> Transcript {
        let speakers = [Speaker(id: "spk1", name: "Jason", colorIndex: 0), Speaker(id: "spk2", name: "Ana", colorIndex: 1)]
        var utterances: [Utterance] = []
        for k in 0..<(minutes * 4) {
            let start = Double(k) * 15
            let key = k % 3 == 0 ? "spk2" : "spk1"
            let text = key == "spk2" ? "Could we revisit the onboarding budget for next quarter?" : "So the plan is we keep shipping the onboarding flow every week."
            utterances.append(Utterance(speakerKey: key, start: start, end: start + 13, text: text, words: []))
        }
        return Transcript(title: "Planning", sourcePath: "/tmp/p.m4a", createdAt: Date(), duration: Double(minutes * 60),
                          modelName: "m", speakers: speakers, utterances: utterances)
    }

    func testDebriefPromptRespectsBudgetAndNamesCoachee() {
        let t = longTranscript(minutes: 60)
        let i = InsightsEngine.analyze(t, sessionType: .workshop, meKey: "spk1", toneScorer: { _ in 0 })
        for budget in [6_000, 3_500] {
            let prompt = AICoachingPrompt.debriefPrompt(t, i, budget: budget)
            XCTAssertLessThanOrEqual(prompt.count, budget, "budget \(budget)")
            XCTAssertTrue(prompt.contains("Coach: Jason, who is the person you are writing to."))
            XCTAssertTrue(prompt.contains("Transcript excerpts:"))
            XCTAssertTrue(prompt.hasSuffix("Write the debrief."))
        }
    }

    func testDebriefPromptForGroupWhenNoMe() {
        let t = longTranscript(minutes: 5)
        let i = InsightsEngine.analyze(t, sessionType: .teamMeeting, meKey: nil, toneScorer: { _ in 0 })
        XCTAssertTrue(AICoachingPrompt.debriefPrompt(t, i).contains("the group as a whole"))
    }

    func testMoodSectionsAreBoundedAndOrdered() {
        let t = longTranscript(minutes: 90)
        let sections = AICoachingPrompt.moodSections(t, maxSections: 12, maxChars: 2_500)
        XCTAssertFalse(sections.isEmpty)
        XCTAssertLessThanOrEqual(sections.count, 14, "about maxSections (rounding can add one or two)")
        XCTAssertTrue(sections.allSatisfy { $0.text.count <= 2_600 })
        XCTAssertEqual(sections.map(\.start), sections.map(\.start).sorted())
    }

    func testVerifiedQuote() {
        let t = longTranscript(minutes: 2)
        XCTAssertEqual(AICoachingPrompt.verifiedQuote("“could we revisit the onboarding budget”", in: t),
                       "could we revisit the onboarding budget")
        XCTAssertNil(AICoachingPrompt.verifiedQuote("We should cancel the project", in: t), "invented quotes are dropped")
        XCTAssertNil(AICoachingPrompt.verifiedQuote("budget", in: t), "too short to be meaningful")
    }

    func testParseClock() {
        XCTAssertEqual(TimeFormat.parseClock("12:03"), 723)
        XCTAssertEqual(TimeFormat.parseClock("[1:02:05]"), 3725)
        XCTAssertNil(TimeFormat.parseClock(""))
        XCTAssertNil(TimeFormat.parseClock("12:75"))
        XCTAssertNil(TimeFormat.parseClock("soon"))
    }

    func testAnalysisKeyChangesWithSpeakersAndType() {
        var t = longTranscript(minutes: 1)
        let k1 = AICoachingPrompt.analysisKey(t, sessionType: .workshop, meKey: "spk1")
        XCTAssertNotEqual(k1, AICoachingPrompt.analysisKey(t, sessionType: .coaching, meKey: "spk1"))
        t.renameSpeaker("spk2", to: "Ana Lee")
        XCTAssertNotEqual(k1, AICoachingPrompt.analysisKey(t, sessionType: .workshop, meKey: "spk1"))
    }

    func testCachedAIOutputRoundTripsAndToleratesGarbage() throws {
        var t = longTranscript(minutes: 1)
        t.aiDebrief = AIDebrief(summary: "Good", strengths: [AIPoint(title: "A", detail: "B", at: 12)], improvements: [], tryNext: "C")
        t.aiMoods = [MoodSection(start: 0, end: 60, mood: .agreement, note: "n")]
        let back = try LibraryCoding.decoder().decode(Transcript.self, from: LibraryCoding.encoder().encode(t))
        XCTAssertEqual(back.aiDebrief?.strengths.first?.at, 12)
        XCTAssertEqual(back.aiMoods?.first?.mood, .agreement)

        let json = #"{"id":"\#(UUID().uuidString)","title":"x","aiDebrief":{"unexpected":true},"aiMoods":[{"mood":"elated"}]}"#
        let tolerant = try LibraryCoding.decoder().decode(Transcript.self, from: Data(json.utf8))
        XCTAssertNil(tolerant.aiDebrief)
        XCTAssertNil(tolerant.aiMoods)
    }

    func testParseMood() {
        XCTAssertEqual(AICoachingPrompt.parseMood("concern: Ana worries the budget is too tight.").0, .concern)
        XCTAssertEqual(AICoachingPrompt.parseMood("concern: Ana worries the budget is too tight.").1, "Ana worries the budget is too tight.")
        XCTAssertEqual(AICoachingPrompt.parseMood("**Enthusiasm**: everyone loves the new plan").0, .enthusiasm)
        XCTAssertEqual(AICoachingPrompt.parseMood("Mostly agreement, with some confusion about dates.").0, .agreement, "the first label named wins")
        let none = AICoachingPrompt.parseMood("They talk about lunch.")
        XCTAssertEqual(none.0, .neutral)
        XCTAssertEqual(none.1, "They talk about lunch.")
        XCTAssertEqual(AICoachingPrompt.parseMood("neutral – discussion of survey formats").1, "Discussion of survey formats.")
        XCTAssertEqual(AICoachingPrompt.parseMood("neutral, discussion of report structures.").1, "Discussion of report structures.")
        XCTAssertFalse(MoodLabel.choices.contains(.skipped))
    }

    func testMoodSectionsStayFewOnLongBusyRecordings() {
        // ~3 hours of dense talk: must still be about 12 sections, each within the size limit.
        let t = longTranscript(minutes: 190)
        let sections = AICoachingPrompt.moodSections(t, maxSections: 12, maxChars: 2_500)
        XCTAssertLessThanOrEqual(sections.count, 12)
        XCTAssertGreaterThanOrEqual(sections.count, 11)
        XCTAssertTrue(sections.allSatisfy { $0.text.count <= 2_500 })
        XCTAssertTrue(sections.allSatisfy { !$0.text.isEmpty })
    }
}
