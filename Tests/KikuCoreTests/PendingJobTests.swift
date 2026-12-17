import Foundation
import XCTest

@testable import KikuCore

final class PendingJobTests: XCTestCase {
    func testRoundTripAndEmptyRemovesFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = dir.appendingPathComponent("queue.json")
        let jobs = [
            PendingJob(path: "/tmp/a.mp3", folderID: UUID(), replacing: nil, automatic: true),
            PendingJob(path: "/tmp/b.m4a", folderID: nil, replacing: UUID(), automatic: false),
        ]
        PendingJob.save(jobs, to: url)
        XCTAssertEqual(PendingJob.load(from: url), jobs)
        PendingJob.save([], to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(PendingJob.load(from: url), [])
    }
}
