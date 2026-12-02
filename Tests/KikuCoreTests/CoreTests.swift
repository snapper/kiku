import Foundation
import XCTest

@testable import KikuCore

final class SpeakerAlignerTests: XCTestCase {
    private func w(_ text: String, _ start: Double, _ end: Double) -> Word { Word(text: text, start: start, end: end) }

    func testAssignsWordsByOverlapAndOrdersSpeakersByFirstAppearance() {
        let words = [w("Hello", 0.0, 0.4), w("there.", 0.5, 0.9), w("Hi!", 1.2, 1.5), w("How", 1.6, 1.8), w("are", 1.9, 2.0)]
        let spans = [
            SpeakerSpan(speaker: "S7", start: 0.0, end: 1.0),
            SpeakerSpan(speaker: "S2", start: 1.1, end: 2.1),
        ]
        let (speakers, utterances) = SpeakerAligner.align(words: words, spans: spans)

        XCTAssertEqual(speakers.map(\.id), ["spk1", "spk2"])
        XCTAssertEqual(speakers.map(\.name), ["Speaker 1", "Speaker 2"])
        XCTAssertEqual(utterances.count, 2)
        XCTAssertEqual(utterances[0].speakerKey, "spk1")
        XCTAssertEqual(utterances[0].text, "Hello there.")
        XCTAssertEqual(utterances[1].speakerKey, "spk2")
        XCTAssertEqual(utterances[1].text, "Hi! How are")
        XCTAssertEqual(utterances[1].start, 1.2)
        XCTAssertEqual(utterances[1].end, 2.0)
    }

    func testSmoothsSingleWordJitter() {
        let words = [w("a", 0, 0.2), w("b", 0.3, 0.5), w("c", 0.6, 0.8), w("d", 0.9, 1.1), w("e", 1.2, 1.4)]
        let spans = [
            SpeakerSpan(speaker: "A", start: 0, end: 0.55),
            SpeakerSpan(speaker: "B", start: 0.55, end: 0.85),  // only covers "c"
            SpeakerSpan(speaker: "A", start: 0.85, end: 2),
        ]
        let (speakers, utterances) = SpeakerAligner.align(words: words, spans: spans)
        XCTAssertEqual(speakers.count, 1)
        XCTAssertEqual(utterances.count, 1)
        XCTAssertEqual(utterances[0].text, "a b c d e")
    }

    func testWordInGapGoesToNearestSpan() {
        let spans = [SpeakerSpan(speaker: "A", start: 0, end: 1), SpeakerSpan(speaker: "B", start: 5, end: 6)]
        XCTAssertEqual(SpeakerAligner.assign(word: w("x", 1.2, 1.4), spans: spans), "A")
        XCTAssertEqual(SpeakerAligner.assign(word: w("y", 4.6, 4.8), spans: spans), "B")
    }

    func testLongPauseSplitsSameSpeaker() {
        let words = [w("one.", 0, 0.5), w("two.", 3.0, 3.5)]
        let spans = [SpeakerSpan(speaker: "A", start: 0, end: 4)]
        let (_, utterances) = SpeakerAligner.align(words: words, spans: spans)
        XCTAssertEqual(utterances.count, 2)
    }

    func testNoSpansYieldsSingleSpeaker() {
        let (speakers, utterances) = SpeakerAligner.align(words: [w("solo", 0, 1)], spans: [])
        XCTAssertEqual(speakers.count, 1)
        XCTAssertEqual(utterances.first?.text, "solo")
    }
}

final class TranscriptTests: XCTestCase {
    static func sample(folder: UUID? = nil, title: String = "Standup") -> Transcript {
        Transcript(
            title: title, sourcePath: "/tmp/a.m4a", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 20, modelName: "Test",
            speakers: [Speaker(id: "spk1", name: "Speaker 1", colorIndex: 0), Speaker(id: "spk2", name: "Speaker 2", colorIndex: 1)],
            utterances: [
                Utterance(speakerKey: "spk1", start: 0, end: 4, text: "We ship Friday.", words: [Word(text: "We", start: 0, end: 1)]),
                Utterance(speakerKey: "spk2", start: 4.5, end: 8, text: "I'll update the budget.", words: []),
                Utterance(speakerKey: "spk1", start: 8.5, end: 12, text: "Great.", words: []),
            ],
            folderID: folder
        )
    }

    func testMergeSpeakerCoalescesUtterances() {
        var t = Self.sample()
        t.sectionNotes = ["cached"]
        t.mergeSpeaker("spk2", into: "spk1")
        XCTAssertEqual(t.speakers.map(\.id), ["spk1"])
        XCTAssertEqual(t.utterances.count, 1)
        XCTAssertEqual(t.utterances[0].text, "We ship Friday. I'll update the budget. Great.")
        XCTAssertNil(t.sectionNotes, "editing speakers must invalidate LLM caches")
    }

    func testRemoveAddedEmptySpeaker() {
        var t = Self.sample()
        let key = t.addSpeaker()
        XCTAssertEqual(t.speakers.count, 3)
        XCTAssertTrue(t.removeSpeaker(key))
        XCTAssertEqual(t.speakers.map(\.id), ["spk1", "spk2"])
        XCTAssertEqual(t.utterances.count, 3, "removing an empty speaker must not touch lines")
    }

    func testRemoveSpeakerWithLinesNeedsTarget() {
        var t = Self.sample()
        XCTAssertFalse(t.removeSpeaker("spk2"), "lines would be orphaned")
        XCTAssertEqual(t.speakers.count, 2)
        XCTAssertTrue(t.removeSpeaker("spk2", reassigningTo: "spk1"))
        XCTAssertEqual(t.speakers.map(\.id), ["spk1"])
        XCTAssertTrue(t.utterances.allSatisfy { $0.speakerKey == "spk1" })
    }

    func testCannotRemoveLastSpeaker() {
        var t = Self.sample()
        t.mergeSpeaker("spk2", into: "spk1")
        XCTAssertFalse(t.removeSpeaker("spk1"))
        XCTAssertEqual(t.speakers.count, 1)
    }

    func testRenameAndStats() {
        var t = Self.sample()
        t.renameSpeaker("spk2", to: "  Jason ")
        XCTAssertEqual(t.speakerName("spk2"), "Jason")
        let stats = t.speakerStats
        XCTAssertEqual(stats.first { $0.id == "spk1" }!.talkTime, 7.5, accuracy: 0.001)
        XCTAssertEqual(stats.map(\.share).reduce(0, +), 1, accuracy: 0.001)
    }

    func testPlainTextWindow() {
        let t = Self.sample()
        XCTAssertEqual(t.plainText(from: 4.6, to: 7), "[0:04] Speaker 2: I'll update the budget.")
    }

    func testDecodesLegacyFileWithoutFolderOrChat() throws {
        let json = """
            {"id":"\(UUID().uuidString)","title":"Old","sourcePath":"/x.wav","createdAt":"2026-01-01T10:00:00Z",
             "duration":3,"modelName":"m","speakers":[],"utterances":[]}
            """
        let t = try LibraryCoding.decoder().decode(Transcript.self, from: Data(json.utf8))
        XCTAssertNil(t.folderID)
        XCTAssertEqual(t.chat, [])
    }

    func testRoundTrip() throws {
        let t = Self.sample(folder: UUID())
        let data = try LibraryCoding.encoder().encode(t)
        let back = try LibraryCoding.decoder().decode(Transcript.self, from: data)
        XCTAssertEqual(back, t)
    }
}

final class FormatTests: XCTestCase {
    func testTimeFormats() {
        XCTAssertEqual(TimeFormat.clock(75.9), "1:15")
        XCTAssertEqual(TimeFormat.clock(3725), "1:02:05")
        XCTAssertEqual(TimeFormat.subtitle(75.2, separator: ","), "00:01:15,200")
        XCTAssertEqual(TimeFormat.spoken(61), "1 minute 1 second")
    }

    func testSRTExport() throws {
        let t = TranscriptTests.sample()
        let srt = String(decoding: try Exporter.render(t, as: .srt), as: UTF8.self)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:01,000\nSpeaker 1: We\n"), srt)
    }

    func testMarkdownFrontMatter() {
        let md = Exporter.markdown(TranscriptTests.sample(), folderName: "Team \"A\"")
        XCTAssertTrue(md.hasPrefix("---\ntitle: \"Standup\"\n"))
        XCTAssertTrue(md.contains("folder: \"Team \\\"A\\\"\""))
        XCTAssertTrue(md.contains("**Speaker 2** `0:04`"))
    }
}

final class RetrieverTests: XCTestCase {
    func testSplitRespectsMax() {
        let text = Array(repeating: "word", count: 100).joined(separator: " ")
        let pieces = Retriever.split(text, maxChars: 50)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 50 })
        XCTAssertEqual(pieces.joined(separator: " "), text)
    }

    func testRankPrefersKeywordMatch() {
        let t = TranscriptTests.sample()
        let passages = Retriever.passages(for: t, targetChars: 40)
        XCTAssertGreaterThan(passages.count, 1)
        let ranked = Retriever.rank(passages, query: "budget")
        XCTAssertTrue(ranked.first!.text.contains("budget"))
    }
}

final class MarkdownMirrorTests: XCTestCase {
    func testPlanUsesFoldersAndResolvesCollisions() {
        let folder = Folder(name: "Clients/ACME")
        var a = TranscriptTests.sample(folder: folder.id, title: "Kickoff")
        var b = TranscriptTests.sample(folder: folder.id, title: "Kickoff")
        b.createdAt = a.createdAt.addingTimeInterval(60)
        a.title = "Kickoff"
        let c = TranscriptTests.sample(title: "Loose")
        let plan = MarkdownMirror.plan(transcripts: [b, a, c], folders: [folder])

        XCTAssertNotNil(plan["Clients-ACME/Kickoff.md"])
        XCTAssertNotNil(plan["Clients-ACME/Kickoff (\(b.id.uuidString.prefix(8))).md"])
        XCTAssertNotNil(plan["Loose.md"])
    }

    func testSyncRemovesOnlyOwnFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let userFile = dir.appendingPathComponent("my-notes.md")
        try Data("mine".utf8).write(to: userFile)

        let folder = Folder(name: "Team")
        var t = TranscriptTests.sample(folder: folder.id)
        try MarkdownMirror.sync(transcripts: [t], folders: [folder], to: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Team/Standup.md").path))

        // Move out of the folder: old file and emptied folder disappear, user file stays.
        t.folderID = nil
        try MarkdownMirror.sync(transcripts: [t], folders: [folder], to: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Team").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Standup.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))
    }

    func testSanitize() {
        XCTAssertEqual(MarkdownMirror.sanitize("../a/b:c"), "-a-b-c")
        XCTAssertEqual(MarkdownMirror.sanitize("   "), "Untitled")
    }
}

final class LibraryMigrationTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func write(_ rel: String, in dir: URL) throws {
        let url = dir.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    func testMovesWhenDestinationMissing() throws {
        let old = base.appendingPathComponent("SpeakerScribe"), new = base.appendingPathComponent("Kiku")
        try write("Transcripts/a.json", in: old)
        XCTAssertTrue(try LibraryMigration.moveDirectoryIfNeeded(from: old, to: new))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.appendingPathComponent("Transcripts/a.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    func testReplacesEmptyDestination() throws {
        let old = base.appendingPathComponent("SpeakerScribe"), new = base.appendingPathComponent("Kiku")
        try write("Transcripts/a.json", in: old)
        try FileManager.default.createDirectory(at: new.appendingPathComponent("Transcripts"), withIntermediateDirectories: true)
        XCTAssertTrue(try LibraryMigration.moveDirectoryIfNeeded(from: old, to: new))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.appendingPathComponent("Transcripts/a.json").path))
    }

    func testNeverOverwritesExistingData() throws {
        let old = base.appendingPathComponent("SpeakerScribe"), new = base.appendingPathComponent("Kiku")
        try write("Transcripts/a.json", in: old)
        try write("Transcripts/b.json", in: new)
        XCTAssertFalse(try LibraryMigration.moveDirectoryIfNeeded(from: old, to: new))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("Transcripts/a.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.appendingPathComponent("Transcripts/b.json").path))
    }

    func testNothingToMove() throws {
        XCTAssertFalse(try LibraryMigration.moveDirectoryIfNeeded(
            from: base.appendingPathComponent("missing"), to: base.appendingPathComponent("Kiku")))
    }

    func testMirrorAdoptsLegacyManifest() throws {
        let dir = base.appendingPathComponent("Mirror")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // A file written by the old app, recorded in the old manifest.
        try write("Gone.md", in: dir)
        try JSONEncoder().encode(["Gone.md"]).write(to: dir.appendingPathComponent(".speakerscribe-manifest.json"))
        try MarkdownMirror.sync(transcripts: [TranscriptTests.sample()], folders: [], to: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Gone.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(MarkdownMirror.manifestName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".speakerscribe-manifest.json").path))
    }
}
