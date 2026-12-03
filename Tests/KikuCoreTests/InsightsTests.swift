import Foundation
import XCTest

@testable import KikuCore

final class InsightsTests: XCTestCase {
    private func u(_ key: String, _ start: Double, _ end: Double, _ text: String) -> Utterance {
        Utterance(speakerKey: key, start: start, end: end, text: text, words: [])
    }

    /// A 10-minute "workshop": spk1 (the facilitator) talks most.
    private func workshop() -> Transcript {
        let long = Array(repeating: "so um the idea is that we just sort of build it", count: 40).joined(separator: " ")
        return Transcript(
            title: "Workshop", sourcePath: "/tmp/w.m4a", createdAt: Date(timeIntervalSince1970: 0),
            duration: 600, modelName: "Test",
            speakers: [
                Speaker(id: "spk1", name: "Jason", colorIndex: 0),
                Speaker(id: "spk2", name: "Ana", colorIndex: 1),
                Speaker(id: "spk3", name: "Bo", colorIndex: 2),
            ],
            utterances: [
                u("spk1", 0, 300, long),                                          // 5-minute monologue
                u("spk2", 300.1, 330, "I have a question about the pricing model?"),
                u("spk1", 330.2, 420, "Good question and the pricing model is simple."),
                u("spk3", 425, 430, "Okay."),
                u("spk1", 431, 590, "Let's wrap up the pricing model and the budget."),
            ]
        )
    }

    private let neutral: (String) -> Double? = { _ in 0 }

    func testPerSpeakerCounts() {
        let i = InsightsEngine.analyze(workshop(), sessionType: .workshop, meKey: "spk1", toneScorer: neutral)
        let jason = i.speaker("spk1")!
        XCTAssertEqual(i.speakers.first?.id, "spk1", "sorted by talk time")
        XCTAssertEqual(jason.turns, 3, "spk1, spk2, spk1, spk3, spk1")
        XCTAssertEqual(jason.longestTurn?.duration, 300)
        XCTAssertEqual(jason.fillers, 40, "one 'um' per repeated sentence")
        XCTAssertEqual(jason.hedges, 80, "'just' + 'sort of' per sentence")
        XCTAssertEqual(i.speaker("spk2")!.questions, 1)
        XCTAssertEqual(i.speakers.map(\.share).reduce(0, +), 1, accuracy: 0.0001)
    }

    func testInterruptionNeedsUnfinishedSentence() {
        // spk2 starts 0.1s after spk1, but spk1 had not finished a sentence ("…build it").
        let i = InsightsEngine.analyze(workshop(), sessionType: .workshop, meKey: "spk1", toneScorer: neutral)
        XCTAssertEqual(i.speaker("spk2")!.interruptionsMade, 1)
        XCTAssertEqual(i.speaker("spk1")!.interruptionsReceived, 1)
        // spk1 replying 0.1s after a finished question is not an interruption.
        XCTAssertEqual(i.speaker("spk1")!.interruptionsMade, 0)
    }

    func testWorkshopCoachingFlagsFacilitatorTalkAndMonologue() {
        let i = InsightsEngine.analyze(workshop(), sessionType: .workshop, meKey: "spk1", toneScorer: neutral)
        let titles = i.tips.map(\.title)
        XCTAssertTrue(titles.contains { $0.hasPrefix("You spoke") }, "\(titles)")
        XCTAssertTrue(titles.contains { $0.contains("longest stretch") }, "\(titles)")
        XCTAssertTrue(titles.contains { $0.hasPrefix("Filler words") }, "\(titles)")
        XCTAssertTrue(titles.contains { $0.hasPrefix("Bo barely spoke") }, "\(titles)")
        XCTAssertEqual(i.tips.first { $0.title.contains("longest stretch") }?.at, 0)
        XCTAssertEqual(i.focusKeys, ["spk1"])
    }

    func testAsksToMarkMeWhenNeeded() {
        let i = InsightsEngine.analyze(workshop(), sessionType: .coaching, meKey: nil, toneScorer: neutral)
        XCTAssertTrue(i.tips.contains { $0.title == "Mark which speaker is you" })
        XCTAssertTrue(i.focusKeys.isEmpty)
    }

    func testPresentationFocusesOnTopTalker() {
        let i = InsightsEngine.analyze(workshop(), sessionType: .presentation, meKey: nil, toneScorer: neutral)
        XCTAssertEqual(i.focusKeys, ["spk1"])
        XCTAssertFalse(i.tips.contains { $0.title == "Mark which speaker is you" })
    }

    func testBalance() {
        var t = workshop()
        t.utterances = [u("spk1", 0, 100, "a."), u("spk2", 100, 200, "b."), u("spk3", 200, 300, "c.")]
        let even = InsightsEngine.analyze(t, sessionType: .general, meKey: nil, toneScorer: neutral)
        XCTAssertEqual(even.balance ?? 0, 1, accuracy: 0.001)
        let lopsided = InsightsEngine.analyze(workshop(), sessionType: .general, meKey: nil, toneScorer: neutral)
        XCTAssertLessThan(lopsided.balance ?? 1, 0.6)
    }

    func testToneDipNote() {
        var t = workshop()
        t.duration = 600
        t.utterances = (0..<12).map { k in u("spk\(k % 3 + 1)", Double(k) * 50, Double(k) * 50 + 40, "word word word \(k < 6 ? "great" : "awful").") }
        let i = InsightsEngine.analyze(t, sessionType: .general, meKey: nil, toneScorer: { $0.contains("great") ? 0.8 : -0.6 })
        XCTAssertGreaterThanOrEqual(i.tone.count, 6)
        XCTAssertTrue(i.tips.contains { $0.title == "Tone dipped towards the end" })
    }

    func testTopicsFindRepeatedPhrase() {
        let i = InsightsEngine.analyze(workshop(), sessionType: .general, meKey: nil, toneScorer: neutral)
        // "pricing" may be tagged as a verb or a noun, so accept either "pricing model" or "model".
        XCTAssertTrue(i.topics.contains { $0.phrase.contains("model") }, "\(i.topics.map(\.phrase))")
        XCTAssertFalse(i.topics.contains { $0.phrase == "jason" }, "speaker names are not topics")
    }

    func testTopicFilterHidesAndRenames() {
        let f = TopicFilter(hidden: ["Acme", "pricing model"], renames: ["Budget": "Money"])
        XCTAssertTrue(f.hides("acme"))
        XCTAssertTrue(f.hides("acme project"), "a hidden word hides phrases containing it")
        XCTAssertFalse(f.hides("acmes"), "whole words only")
        XCTAssertTrue(f.hides("new pricing model"))
        XCTAssertFalse(f.hides("pricing"))
        XCTAssertEqual(f.display("budget"), "Money")
        XCTAssertEqual(f.display("roadmap"), "roadmap")

        XCTAssertEqual(TopicFilter.list(" Acme \n\nfoo\n"), ["acme", "foo"])
        let renames = TopicFilter.renames("Acme = Client A\nbad line\n = x\nfoo =  Bar ")
        XCTAssertEqual(renames, ["acme": "Client A", "foo": "Bar"])
        XCTAssertEqual(TopicFilter.renames(TopicFilter.renamesText(renames)), renames)

        var t = workshop()
        t.hiddenTopics = ["Roadmap"]
        let per = TopicFilter.forRecording(t, hiddenText: "acme", renamesText: "")
        XCTAssertEqual(per.hidden, ["acme", "roadmap"])
    }

    func testHiddenAndRenamedTopicsInAnalysis() {
        let t = workshop()
        let before = InsightsEngine.analyze(t, sessionType: .general, meKey: nil, toneScorer: neutral)
        guard let first = before.topics.first else { return XCTFail("expected topics") }

        let hidden = InsightsEngine.analyze(t, sessionType: .general, meKey: nil, toneScorer: neutral,
                                            topicFilter: TopicFilter(hidden: [first.originalPhrase]))
        XCTAssertFalse(hidden.topics.contains { $0.originalPhrase == first.originalPhrase })

        let renamed = InsightsEngine.analyze(t, sessionType: .general, meKey: nil, toneScorer: neutral,
                                             topicFilter: TopicFilter(renames: [first.originalPhrase: "Client A"]))
        let topic = renamed.topics.first { $0.originalPhrase == first.originalPhrase }
        XCTAssertEqual(topic?.phrase, "Client A")
        XCTAssertTrue(InsightsReport.markdown(t, renamed).contains("**Client A**"))
    }

    func testEffectiveSessionTypeAndMe() {
        var t = workshop()
        let folder = Folder(name: "Clients", sessionType: .clientCall)
        XCTAssertEqual(t.effectiveSessionType(folder: folder), .clientCall)
        t.sessionType = .presentation
        XCTAssertEqual(t.effectiveSessionType(folder: folder), .presentation)
        XCTAssertEqual(t.effectiveSessionType(folder: nil), .presentation)
        XCTAssertEqual(t.resolvedMeKey(myName: "jason"), "spk1")
        t.meSpeakerKey = "spk2"
        XCTAssertEqual(t.resolvedMeKey(myName: "jason"), "spk2")
        t.mergeSpeaker("spk2", into: "spk3")
        XCTAssertEqual(t.meSpeakerKey, "spk3", "me follows a merge")
    }

    func testReportMentionsSections() {
        let t = workshop()
        let i = InsightsEngine.analyze(t, sessionType: .workshop, meKey: "spk1", toneScorer: neutral)
        let md = InsightsReport.markdown(t, i)
        XCTAssertTrue(md.contains("## Coaching"))
        XCTAssertTrue(md.contains("| Jason (you) |"))
        XCTAssertTrue(md.contains("Workshop / teaching"))
    }

    func testUnknownSessionTypeDecodesAsNil() throws {
        let json = """
            {"id":"\(UUID().uuidString)","title":"x","sessionType":"futureType"}
            """
        let t = try LibraryCoding.decoder().decode(Transcript.self, from: Data(json.utf8))
        XCTAssertNil(t.sessionType)
    }
}
