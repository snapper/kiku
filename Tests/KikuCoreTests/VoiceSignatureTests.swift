import Foundation
import XCTest

@testable import KikuCore

final class VoiceSignatureTests: XCTestCase {
    // Unit vectors with known cosine distances: distance = 1 - dot product.
    private let a: [Float] = [1, 0, 0, 0]
    private let b: [Float] = [0, 1, 0, 0]
    private func vec(_ x: Float, _ y: Float, _ z: Float) -> [Float] {
        let n = (x * x + y * y + z * z).squareRoot()
        return [x / n, y / n, z / n, 0]
    }

    private func person(_ name: String, _ v: [Float], isMe: Bool = false) -> Person {
        Person(name: name, isMe: isMe, voiceprints: [Voiceprint(vector: v, transcriptID: UUID())])
    }

    private func transcript(_ prints: [[Float]?]) -> Transcript {
        let speakers = prints.enumerated().map { i, v in
            Speaker(id: "spk\(i + 1)", name: "Speaker \(i + 1)", colorIndex: i, voiceprint: v)
        }
        let utterances = speakers.enumerated().map { i, s in
            Utterance(speakerKey: s.id, start: Double(i) * 10, end: Double(i) * 10 + 8, text: "Hello there.", words: [])
        }
        return Transcript(title: "T", sourcePath: "/tmp/t.wav", createdAt: Date(), duration: 40, modelName: "m",
                          speakers: speakers, utterances: utterances)
    }

    func testDistance() {
        XCTAssertEqual(VoiceMatch.cosineDistance(a, a), 0, accuracy: 1e-6)
        XCTAssertEqual(VoiceMatch.cosineDistance(a, b), 1, accuracy: 1e-6)
        XCTAssertEqual(VoiceMatch.cosineDistance(a, vec(0.6, 0, 0.8)), 0.4, accuracy: 1e-5)
    }

    func testAutomaticSuggestedAndNoMatch() {
        let people = [person("Dana", a), person("Lee", b)]
        let matches = VoiceMatch.assign(
            speakers: [("s1", vec(0.6, 0, 0.8)), ("s2", vec(0, 0.5, 0.866)), ("s3", vec(0.3, 0, 0.954))],
            people: people)
        XCTAssertEqual(matches["s1"]?.personID, people[0].id)
        XCTAssertEqual(matches["s1"]?.recognition, .automatic)     // distance 0.4
        XCTAssertEqual(matches["s2"]?.personID, people[1].id)
        XCTAssertEqual(matches["s2"]?.recognition, .suggested)     // distance 0.5
        XCTAssertNil(matches["s3"])                                // distance 0.7
    }

    func testSmallMarginIsOnlySuggested() {
        let people = [person("Dana", a), person("Dina", vec(0.98, 0.199, 0))]
        let m = VoiceMatch.assign(speakers: [("s1", a)], people: people)
        XCTAssertEqual(m["s1"]?.personID, people[0].id)
        XCTAssertEqual(m["s1"]?.recognition, .suggested, "two people sound almost the same")
    }

    func testOnePersonPerSpeaker() {
        let people = [person("Dana", a)]
        let m = VoiceMatch.assign(speakers: [("s1", a), ("s2", vec(0.9, 0, 0.1))], people: people)
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m["s1"]?.personID, people[0].id, "the closest speaker wins")
    }

    func testRecogniseNamesSpeakersAndSetsMe() {
        let people = [person("Jason", a, isMe: true), person("Lee", b)]
        var t = transcript([vec(0.95, 0.05, 0), vec(0.05, 0.5, 0.866), nil])  // spk2 is ~0.50 from Lee
        VoiceLibrary.recognise(&t, people: people)
        XCTAssertEqual(t.speakers[0].name, "Jason")
        XCTAssertEqual(t.speakers[0].recognition, .automatic)
        XCTAssertEqual(t.meSpeakerKey, "spk1")
        XCTAssertEqual(t.speakers[1].name, "Lee")
        XCTAssertEqual(t.speakers[1].recognition, .suggested)
        XCTAssertEqual(t.speakers[2].name, "Speaker 3", "no voiceprint, no match")
    }

    func testRecogniseLeavesNamedSpeakersAlone() {
        var t = transcript([a])
        t.renameSpeaker("spk1", to: "Someone")
        VoiceLibrary.recognise(&t, people: [person("Jason", a)])
        XCTAssertEqual(t.speakers[0].name, "Someone")
    }

    func testNamingCreatesPersonAndLearnsVoice() {
        var people: [Person] = []
        var t = transcript([a, b])
        VoiceLibrary.name(&t, speaker: "spk1", as: "Dana", people: &people)
        XCTAssertEqual(people.map(\.name), ["Dana"])
        XCTAssertEqual(people[0].voiceprints.count, 1)
        XCTAssertEqual(t.speakers[0].personID, people[0].id)
        XCTAssertEqual(t.speakers[0].recognition, .confirmed)

        // A new recording with Dana's voice is recognised.
        var next = transcript([vec(0.97, 0.05, 0)])
        VoiceLibrary.recognise(&next, people: people)
        XCTAssertEqual(next.speakers[0].name, "Dana")
    }

    func testCorrectionMovesVoiceprint() {
        let dana = person("Dana", a)
        var people = [dana]
        var t = transcript([vec(0.95, 0.05, 0)])
        VoiceLibrary.recognise(&t, people: people)
        XCTAssertEqual(t.speakers[0].name, "Dana")
        VoiceLibrary.confirm(&t, speaker: "spk1", people: &people)
        XCTAssertEqual(people[0].voiceprints.count, 2, "confirming strengthens the voiceprint")

        VoiceLibrary.name(&t, speaker: "spk1", as: "Sam", people: &people)
        XCTAssertEqual(people.first { $0.name == "Dana" }?.voiceprints.count, 1, "wrong match is unlearned")
        XCTAssertEqual(people.first { $0.name == "Sam" }?.voiceprints.count, 1)
    }

    func testRejectRestoresDefaultName() {
        var people = [person("Jason", a, isMe: true)]
        var t = transcript([a])
        VoiceLibrary.recognise(&t, people: people)
        XCTAssertEqual(t.meSpeakerKey, "spk1")
        VoiceLibrary.reject(&t, speaker: "spk1", people: &people)
        XCTAssertEqual(t.speakers[0].name, "Speaker 1")
        XCTAssertNil(t.speakers[0].personID)
        XCTAssertNil(t.meSpeakerKey)
    }

    func testMeIsExclusive() {
        var people: [Person] = []
        var t = transcript([a, b])
        VoiceLibrary.name(&t, speaker: "spk1", as: "Jason", people: &people)
        VoiceLibrary.name(&t, speaker: "spk2", as: "Lee", people: &people)
        VoiceLibrary.setMe(&t, speaker: "spk1", isMe: true, people: &people)
        VoiceLibrary.setMe(&t, speaker: "spk2", isMe: true, people: &people)
        XCTAssertEqual(people.filter(\.isMe).map(\.name), ["Lee"])
        XCTAssertEqual(t.meSpeakerKey, "spk2")
    }

    func testEnrollNamedSpeakersFromRetranscription() {
        var people: [Person] = []
        var t = transcript([a, b])
        t.renameSpeaker("spk1", to: "Jason")  // carried over from before voiceprints existed
        t.meSpeakerKey = "spk1"
        VoiceLibrary.enrollNamedSpeakers(&t, people: &people)
        XCTAssertEqual(people.map(\.name), ["Jason"])
        XCTAssertTrue(people[0].isMe)
        XCTAssertEqual(t.speakers[0].recognition, .confirmed)
        XCTAssertNil(t.speakers[1].personID, "default-named speakers are not enrolled")
    }

    func testForgetAndRenamePerson() {
        var people: [Person] = []
        var t = transcript([a])
        VoiceLibrary.name(&t, speaker: "spk1", as: "Dana", people: &people)
        var all = [t]
        VoiceLibrary.rename(person: people[0].id, to: "Dana Lee", people: &people, transcripts: &all)
        XCTAssertEqual(all[0].speakers[0].name, "Dana Lee")
        VoiceLibrary.forget(person: people[0].id, people: &people, transcripts: &all)
        XCTAssertTrue(people.isEmpty)
        XCTAssertNil(all[0].speakers[0].personID)
        XCTAssertEqual(all[0].speakers[0].name, "Dana Lee", "names stay in transcripts")
        XCTAssertNil(all[0].speakers[0].voiceprint, "forgetting removes the voiceprint from transcripts too")
    }

    func testVoiceprintCapAndOnePerRecording() {
        var p = Person(name: "X")
        let tid = UUID()
        VoiceLibrary.add(Voiceprint(vector: a, transcriptID: tid), to: &p)
        VoiceLibrary.add(Voiceprint(vector: b, transcriptID: tid), to: &p)
        XCTAssertEqual(p.voiceprints.count, 1)
        for _ in 0..<30 { VoiceLibrary.add(Voiceprint(vector: a, transcriptID: UUID()), to: &p) }
        XCTAssertEqual(p.voiceprints.count, VoiceLibrary.maxVoiceprints)
    }

    func testOldSpeakerJSONStillDecodes() throws {
        let json = #"{"id":"spk1","name":"Speaker 1","colorIndex":0}"#
        let s = try JSONDecoder().decode(Speaker.self, from: Data(json.utf8))
        XCTAssertNil(s.voiceprint)
        XCTAssertNil(s.recognition)
    }

    func testJSONExportOmitsVoiceprints() throws {
        let t = transcript([a])
        let json = String(decoding: try Exporter.render(t, as: .json), as: UTF8.self)
        XCTAssertFalse(json.contains("voiceprint"))
    }
}
