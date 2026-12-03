import Foundation
import XCTest

@testable import KikuCore

final class DemoCopyTests: XCTestCase {
    private let rules = DemoCopy.parse("Hani, Hanni = Alex\nAsh = Michael\nIDF = course\nnot a rule\n = x")

    func testParse() {
        XCTAssertEqual(rules.count, 4)
        XCTAssertEqual(rules.first?.find, "Hanni", "longest first")
        XCTAssertTrue(rules.contains(Replacement(find: "Hani", replace: "Alex")))
    }

    func testWholeWordsAndCase() {
        XCTAssertEqual(DemoCopy.apply(rules, to: "Thanks Hani, and Hani's team."), "Thanks Alex, and Alex's team.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "Ashley and cash stay. Ash goes."), "Ashley and cash stay. Michael goes.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "The IDF runs weekly."), "The course runs weekly.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "IDF runs weekly."), "Course runs weekly.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "hanni said so"), "Alex said so")
    }

    func testMakeCopy() {
        let speakers = [Speaker(id: "spk1", name: "Hani", colorIndex: 0, voiceprint: [0.1], personID: UUID())]
        var t = Transcript(title: "IDF sync with Hani", sourcePath: "/tmp/a.mp3", createdAt: Date(), duration: 10,
                           modelName: "m", speakers: speakers,
                           utterances: [Utterance(speakerKey: "spk1", start: 0, end: 2, text: "Ash, the IDF is ready.",
                                                  words: [Word(text: "Ash,", start: 0, end: 0.5), Word(text: "IDF", start: 1, end: 1.4)])])
        t.summary = "Hani talked about IDF."
        t.chat = [ChatMessage(role: .user, text: "What did Hani say?")]

        let c = DemoCopy.make(t, rules: rules)
        XCTAssertNotEqual(c.id, t.id)
        XCTAssertEqual(c.title, "Course sync with Alex (demo)")
        XCTAssertEqual(c.speakers.first?.name, "Alex")
        XCTAssertNil(c.speakers.first?.personID)
        XCTAssertNil(c.speakers.first?.voiceprint)
        XCTAssertEqual(c.utterances.first?.text, "Michael, the course is ready.")
        XCTAssertEqual(c.utterances.first?.words.map(\.text), ["Michael,", "course"])
        XCTAssertNil(c.summary)
        XCTAssertTrue(c.chat.isEmpty)
        XCTAssertEqual(c.sourcePath, t.sourcePath, "still plays the same audio")
    }
}
