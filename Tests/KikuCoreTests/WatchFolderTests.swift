import Foundation
import XCTest

@testable import KikuCore

final class WatchFolderTests: XCTestCase {
    private let exts: Set<String> = ["mp3", "m4a", "wav", "mov"]

    func testCandidates() {
        XCTAssertTrue(WatchFolderRules.isCandidate("Call.MP3", extensions: exts))
        XCTAssertFalse(WatchFolderRules.isCandidate(".Call.mp3", extensions: exts), "hidden")
        XCTAssertFalse(WatchFolderRules.isCandidate("notes.txt", extensions: exts))
        XCTAssertFalse(WatchFolderRules.isCandidate("Call.mp3.download", extensions: exts), "still downloading")
        XCTAssertFalse(WatchFolderRules.isCandidate("~$Call.m4a", extensions: exts))
    }

    func testReadyOnlyWhenStableAndQuiet() {
        let now = Date()
        let old = now.addingTimeInterval(-60)
        let current = [
            WatchFolderRules.Entry(name: "a.mp3", size: 100, modified: old),            // stable: ready
            WatchFolderRules.Entry(name: "b.mp3", size: 200, modified: old),            // grew: wait
            WatchFolderRules.Entry(name: "c.mp3", size: 50, modified: now),             // just written: wait
            WatchFolderRules.Entry(name: "d.mp3", size: 70, modified: old),             // first sighting: wait
            WatchFolderRules.Entry(name: "e.mp3", size: 0, modified: old),              // empty: skip
            WatchFolderRules.Entry(name: "f.txt", size: 10, modified: old),             // not audio
        ]
        let previous: [String: Int64] = ["a.mp3": 100, "b.mp3": 150, "c.mp3": 50, "e.mp3": 0, "f.txt": 10]
        XCTAssertEqual(WatchFolderRules.ready(previous: previous, current: current, extensions: exts, now: now), ["a.mp3"])
    }

    func testUniqueName() {
        XCTAssertEqual(WatchFolderRules.uniqueName("Call.m4a", existing: []), "Call.m4a")
        XCTAssertEqual(WatchFolderRules.uniqueName("Call.m4a", existing: ["Call.m4a", "Call 2.m4a"]), "Call 3.m4a")
    }
}
