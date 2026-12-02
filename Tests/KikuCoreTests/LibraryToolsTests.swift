import Foundation
import XCTest

@testable import KikuCore

final class LibraryToolsTests: XCTestCase {
    private func makeLibrary() -> (LibrarySnapshot, Folder, Transcript, Transcript) {
        let folder = Folder(name: "Client ACME")
        var a = TranscriptTests.sample(folder: folder.id, title: "ACME kickoff")
        a.renameSpeaker("spk1", to: "Dana")
        let b = TranscriptTests.sample(title: "Weekly standup")
        return (LibrarySnapshot(transcripts: [a, b], folders: [folder]), folder, a, b)
    }

    func testResolveByIdTitleAndPartial() throws {
        let (lib, folder, a, _) = makeLibrary()
        let tools = LibraryTools(library: lib)
        XCTAssertEqual(try tools.resolveRecording(a.id.uuidString).id, a.id)
        XCTAssertEqual(try tools.resolveRecording("acme KICKOFF").id, a.id)
        XCTAssertEqual(try tools.resolveRecording("standup").title, "Weekly standup")
        XCTAssertEqual(try tools.resolveFolder("acme")?.id, folder.id)
        XCTAssertNil(try tools.resolveFolder("unfiled"))
        XCTAssertThrowsError(try tools.resolveRecording("nope"))
    }

    func testScopeAndListing() throws {
        let (lib, _, _, _) = makeLibrary()
        let tools = LibraryTools(library: lib)
        XCTAssertEqual(try tools.scope(folder: "Client ACME").map(\.title), ["ACME kickoff"])
        XCTAssertEqual(try tools.scope(folder: "unfiled").map(\.title), ["Weekly standup"])
        let listing = try tools.listRecordings(folder: nil, query: "dana", limit: 10)
        XCTAssertTrue(listing.contains("ACME kickoff"))
        XCTAssertFalse(listing.contains("Weekly standup"))
        XCTAssertTrue(tools.listFolders().contains("Client ACME"))
    }

    func testTranscriptPagination() throws {
        let (lib, _, a, _) = makeLibrary()
        let tools = LibraryTools(library: lib)
        let full = try tools.transcriptText(a.id.uuidString, start: nil, end: nil, offset: 0, maxChars: 40_000)
        XCTAssertTrue(full.contains("[0:00] Dana: We ship Friday."))
        XCTAssertFalse(full.contains("truncated"))

        let page = try tools.transcriptText(a.id.uuidString, start: nil, end: nil, offset: 0, maxChars: 20)
        XCTAssertTrue(page.contains("truncated"))
        let window = try tools.transcriptText(a.id.uuidString, start: 4.6, end: 7, offset: 0, maxChars: 1000)
        XCTAssertTrue(window.contains("budget"))
        XCTAssertFalse(window.contains("Friday"))
    }

    func testSearchFindsPassage() throws {
        let (lib, _, _, _) = makeLibrary()
        let result = try LibraryTools(library: lib).search("budget", folder: nil, limit: 1)
        XCTAssertTrue(result.contains("budget"))
        XCTAssertThrowsError(try LibraryTools(library: lib).search("  ", folder: nil, limit: 1))
    }

    func testInsightsReport() throws {
        let (lib, _, a, _) = makeLibrary()
        let md = try LibraryTools(library: lib).insightsReport(a.id.uuidString, myName: "Dana", toneScorer: { _ in 0 })
        XCTAssertTrue(md.hasPrefix("# Insights: ACME kickoff"))
        XCTAssertTrue(md.contains("you: Dana"))
    }

    func testTrendsReport() throws {
        let (lib, _, _, _) = makeLibrary()
        let md = try LibraryTools(library: lib).trendsReport(folder: "acme", myName: "Dana", toneScorer: { _ in 0 })
        XCTAssertTrue(md.hasPrefix("# Trends: Client ACME"))
    }
}
