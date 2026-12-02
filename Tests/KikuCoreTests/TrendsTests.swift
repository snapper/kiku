import Foundation
import XCTest

@testable import KikuCore

final class TrendsTests: XCTestCase {
    private func comps(_ d: Date?) -> [Int] {
        guard let d else { return [] }
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return [c.year!, c.month!, c.day!, c.hour!, c.minute!]
    }

    func testRecordingDateFromFileName() {
        XCTAssertEqual(comps(RecordingDate.fromFileName("2026-11-03 10_15_23.mp3")), [2026, 11, 3, 10, 15])
        XCTAssertEqual(comps(RecordingDate.fromFileName("Audio Hijack 20261103-0905.mp3")), [2026, 11, 3, 9, 5])
        XCTAssertEqual(comps(RecordingDate.fromFileName("Workshop_2026_02_28.m4a")), [2026, 2, 28, 12, 0])
        XCTAssertNil(RecordingDate.fromFileName("Standup notes.m4a"))
        XCTAssertNil(RecordingDate.fromFileName("take 2026-13-40.wav"), "invalid month/day")
    }

    func testRecordingDateFallsBackToEarliestFileDate() {
        let created = Date(timeIntervalSince1970: 2_000), modified = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(RecordingDate.guess(fileName: "notes.mp3", created: created, modified: modified), modified)
        XCTAssertNil(RecordingDate.guess(fileName: "notes.mp3", created: nil, modified: nil))
    }

    /// A workshop where "you" (spk1, Jason) talk a bit less each time; Sam goes quiet at the end.
    private func session(_ n: Int, jasonSeconds: Double, samSeconds: Double) -> Transcript {
        let speakers = [
            Speaker(id: "spk1", name: "Jason", colorIndex: 0),
            Speaker(id: "spk2", name: "Ana", colorIndex: 1),
            Speaker(id: "spk3", name: "Sam", colorIndex: 2),
        ]
        let jasonText = Array(repeating: "here is how the exercise works", count: Int(jasonSeconds / 2)).joined(separator: " ") + "."
        let utterances = [
            Utterance(speakerKey: "spk1", start: 0, end: jasonSeconds, text: jasonText, words: []),
            Utterance(speakerKey: "spk2", start: jasonSeconds + 1, end: jasonSeconds + 121, text: "I think the second option works better for our team.", words: []),
            Utterance(speakerKey: "spk3", start: jasonSeconds + 122, end: jasonSeconds + 122 + samSeconds, text: "Agreed, and we could test it next week.", words: []),
        ]
        var t = Transcript(title: "Session \(n)", sourcePath: "/tmp/\(n).mp3", createdAt: Date(),
                           duration: jasonSeconds + 130 + samSeconds, modelName: "m", speakers: speakers, utterances: utterances)
        t.recordedAt = Date(timeIntervalSince1970: Double(n) * 86_400)
        t.meSpeakerKey = "spk1"
        return t
    }

    func testMyTalkShareImprovesAndSamGoesQuiet() {
        let sessions = [
            session(1, jasonSeconds: 600, samSeconds: 120),
            session(2, jasonSeconds: 500, samSeconds: 120),
            session(3, jasonSeconds: 400, samSeconds: 120),
            session(4, jasonSeconds: 150, samSeconds: 10),
            session(5, jasonSeconds: 100, samSeconds: 10),
        ]
        let folder = Folder(name: "Workshops", sessionType: .workshop)
        // Pass them out of order: trends must sort by recording date.
        let trends = TrendsEngine.compute(sessions.reversed(), folder: folder, myName: nil, mePersonID: nil, toneScorer: { _ in 0 })

        XCTAssertEqual(trends.sessions.map(\.title), (1...5).map { "Session \($0)" })
        XCTAssertEqual(trends.mainSessionType, .workshop)

        let share = trends.mySeries.first { $0.metric == .talkShare }!
        XCTAssertEqual(share.points.count, 5)
        XCTAssertEqual(share.direction, .improving)
        XCTAssertEqual(share.target, 0...0.40)
        XCTAssertTrue(share.summary.contains("aim ≤ 40%"), share.summary)

        let sam = trends.people.first { $0.name == "Sam" }!
        XCTAssertEqual(sam.direction, .worsening)
        XCTAssertTrue(trends.highlights.contains { $0.contains("Sam has been quieter lately") }, "\(trends.highlights)")
        XCTAssertTrue(trends.people.first?.isMe ?? false, "you are listed first")
    }

    func testNotEnoughDataAndMissingMe() {
        var a = session(1, jasonSeconds: 300, samSeconds: 60)
        let b = session(2, jasonSeconds: 300, samSeconds: 60)
        a.meSpeakerKey = nil
        let trends = TrendsEngine.compute([a, b], folder: Folder(name: "F", sessionType: .workshop),
                                          myName: nil, mePersonID: nil, toneScorer: { _ in 0 })
        XCTAssertEqual(trends.mySeries.first { $0.metric == .talkShare }?.direction, .notEnoughData)
        XCTAssertTrue(trends.highlights.contains { $0.contains("weren't identified in 1 of 2") })
    }

    func testPaceInRangeDirection() {
        let target = 120.0...160.0
        XCTAssertEqual(TrendsEngine.trend([200, 195, 190, 150, 140, 145], metric: .pace, target: target), .improving)
        XCTAssertEqual(TrendsEngine.trend([140, 150, 145, 190, 200, 195], metric: .pace, target: target), .worsening)
        XCTAssertEqual(TrendsEngine.trend([140, 150, 145, 130, 150, 155], metric: .pace, target: target), .steady)
    }

    func testPeopleFollowedByVoiceLinkOverName() {
        let pid = UUID()
        var a = session(1, jasonSeconds: 300, samSeconds: 60)
        var b = session(2, jasonSeconds: 300, samSeconds: 60)
        a.speakers[1].personID = pid; a.speakers[1].recognition = .confirmed
        b.speakers[1].personID = pid; b.speakers[1].recognition = .automatic
        b.speakers[1].name = "Ana Lee"  // renamed later, same voice
        let trends = TrendsEngine.compute([a, b], folder: nil, myName: nil, mePersonID: nil, toneScorer: { _ in 0 })
        let ana = trends.people.first { $0.key == pid.uuidString }
        XCTAssertEqual(ana?.shares.count, 2)
        XCTAssertEqual(ana?.name, "Ana Lee")
    }

    func testReport() {
        let trends = TrendsEngine.compute([session(1, jasonSeconds: 300, samSeconds: 60)], folder: nil,
                                          myName: nil, mePersonID: nil, toneScorer: { _ in 0 })
        let md = TrendsReport.markdown(folderName: "Workshops", trends)
        XCTAssertTrue(md.hasPrefix("# Trends: Workshops"))
        XCTAssertTrue(md.contains("## Participation"))
    }
}
