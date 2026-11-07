import Foundation
import XCTest

@testable import SpeakerScribeCore

final class VocabularyTests: XCTestCase {
    func testParse() {
        let terms = Vocabulary.parse("""
            # company
            Tincrane = tin crane, tin-crane
              Kubernetes

            =broken
            """)
        XCTAssertEqual(terms, [
            VocabularyTerm(text: "Tincrane", aliases: ["tin crane", "tin-crane"]),
            VocabularyTerm(text: "Kubernetes"),
        ])
    }

    func testMergeDedupesAndDropsShortTerms() {
        let merged = Vocabulary.merge(
            [VocabularyTerm(text: "Tincrane", aliases: ["tin crane"]), VocabularyTerm(text: "AI")],
            [VocabularyTerm(text: "tincrane", aliases: ["tin-crane", "Tin Crane"])]
        )
        XCTAssertEqual(merged, [VocabularyTerm(text: "Tincrane", aliases: ["tin crane", "tin-crane"])])
    }

    func testSpeakerNameTermsSkipDefaults() {
        var t = TranscriptTests.sample()
        t.renameSpeaker("spk2", to: "Dana Whitfield")
        XCTAssertEqual(Vocabulary.speakerNameTerms(from: [t]).map(\.text), ["Dana Whitfield", "Dana"])
    }
}

final class WordRealignerTests: XCTestCase {
    private func words(_ spec: [(String, Double, Double)]) -> [Word] { spec.map { Word(text: $0.0, start: $0.1, end: $0.2) } }

    func testIdenticalKeepsTimingsAndUsesNewSpelling() {
        let w = words([("hello", 0, 0.5), ("world", 0.6, 1.0)])
        let out = WordRealigner.realign(words: w, correctedText: "Hello world.")
        XCTAssertEqual(out, [Word(text: "Hello", start: 0, end: 0.5), Word(text: "world.", start: 0.6, end: 1.0)])
    }

    func testTwoWordsBecomeOne() {
        let w = words([("we", 0, 0.2), ("love", 0.3, 0.5), ("tin", 0.6, 0.8), ("crane", 0.8, 1.2), ("today.", 1.3, 1.6)])
        let out = WordRealigner.realign(words: w, correctedText: "we love Tincrane today.")
        XCTAssertEqual(out.map(\.text), ["we", "love", "Tincrane", "today."])
        XCTAssertEqual(out[2].start, 0.6)
        XCTAssertEqual(out[2].end, 1.2, accuracy: 1e-9)
        XCTAssertEqual(out[3].start, 1.3)
    }

    func testOneWordBecomesTwo() {
        let w = words([("ask", 0, 0.4), ("nvidia", 0.5, 1.1), ("now", 1.2, 1.4)])
        let out = WordRealigner.realign(words: w, correctedText: "ask NVIDIA Corp now")
        XCTAssertEqual(out.map(\.text), ["ask", "NVIDIA", "Corp", "now"])
        XCTAssertEqual(out[1].start, 0.5)
        XCTAssertEqual(out[2].end, 1.1, accuracy: 1e-9)
        XCTAssertEqual(out[3].start, 1.2)
    }

    func testReplacementAtEnd() {
        let w = words([("call", 0, 0.3), ("cooper", 0.4, 0.9)])
        let out = WordRealigner.realign(words: w, correctedText: "call Kupa")
        XCTAssertEqual(out.map(\.text), ["call", "Kupa"])
        XCTAssertEqual(out[1].start, 0.4)
    }
}

final class CarryOverNamesTests: XCTestCase {
    func testNamesFollowTimeOverlap() {
        var old = TranscriptTests.sample()
        old.renameSpeaker("spk1", to: "Dana")
        old.renameSpeaker("spk2", to: "Lee")
        // New run swapped cluster order: spk1 is now the person who was "Lee".
        var new = old
        new.speakers = [Speaker(id: "spk1", name: "Speaker 1", colorIndex: 0), Speaker(id: "spk2", name: "Speaker 2", colorIndex: 1)]
        new.utterances = old.utterances.map { u in
            var u = u
            u.speakerKey = u.speakerKey == "spk1" ? "spk2" : "spk1"
            return u
        }
        new.carryOverSpeakerNames(from: old)
        XCTAssertEqual(new.speakerName("spk1"), "Lee")
        XCTAssertEqual(new.speakerName("spk2"), "Dana")
    }

    func testDefaultNamesAreNotCarried() {
        let old = TranscriptTests.sample()
        var new = old
        new.speakers[0].name = "Speaker 9"
        new.carryOverSpeakerNames(from: old)
        XCTAssertEqual(new.speakerName("spk1"), "Speaker 9")
    }
}
