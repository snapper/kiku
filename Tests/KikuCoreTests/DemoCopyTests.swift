import Foundation
import XCTest

@testable import KikuCore

final class DemoCopyTests: XCTestCase {
    private let rules = DemoCopy.parse("Rowan, Rowen = Casey\nKit = Morgan\nXYZ = course\nnot a rule\n = x")

    func testParse() {
        XCTAssertEqual(rules.count, 4)
        XCTAssertEqual(rules.first?.find, "Rowen", "longest first")
        XCTAssertTrue(rules.contains(Replacement(find: "Rowan", replace: "Casey")))
    }

    func testWholeWordsAndCase() {
        XCTAssertEqual(DemoCopy.apply(rules, to: "Thanks Rowan, and Rowan's team."), "Thanks Casey, and Casey's team.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "Kitty and skit stay. Kit goes."), "Kitty and skit stay. Morgan goes.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "The XYZ runs weekly."), "The course runs weekly.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "XYZ runs weekly."), "Course runs weekly.")
        XCTAssertEqual(DemoCopy.apply(rules, to: "rowen said so"), "Casey said so")
    }

    func testMakeCopy() {
        let speakers = [Speaker(id: "spk1", name: "Rowan", colorIndex: 0, voiceprint: [0.1], personID: UUID())]
        var t = Transcript(title: "XYZ sync with Rowan", sourcePath: "/tmp/a.mp3", createdAt: Date(), duration: 10,
                           modelName: "m", speakers: speakers,
                           utterances: [Utterance(speakerKey: "spk1", start: 0, end: 2, text: "Kit, the XYZ is ready.",
                                                  words: [Word(text: "Kit,", start: 0, end: 0.5), Word(text: "XYZ", start: 1, end: 1.4)])])
        t.summary = "Rowan talked about XYZ."
        t.chat = [ChatMessage(role: .user, text: "What did Rowan say?")]

        let c = DemoCopy.make(t, rules: rules)
        XCTAssertNotEqual(c.id, t.id)
        XCTAssertEqual(c.title, "Course sync with Casey (demo)")
        XCTAssertEqual(c.speakers.first?.name, "Casey")
        XCTAssertNil(c.speakers.first?.personID)
        XCTAssertNil(c.speakers.first?.voiceprint)
        XCTAssertEqual(c.utterances.first?.text, "Morgan, the course is ready.")
        XCTAssertEqual(c.utterances.first?.words.map(\.text), ["Morgan,", "course"])
        XCTAssertNil(c.summary)
        XCTAssertTrue(c.chat.isEmpty)
        XCTAssertEqual(c.sourcePath, t.sourcePath, "still plays the same audio")
    }
}
