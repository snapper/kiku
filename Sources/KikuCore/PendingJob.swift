import Foundation

/// A queued transcription as saved to disk, so quitting kiku doesn't lose the queue.
public struct PendingJob: Codable, Sendable, Hashable {
    public var path: String
    public var folderID: UUID?
    /// Re-transcribe: the transcript this replaces.
    public var replacing: UUID?
    /// Added by the watch folder (waits while streaming-safe mode holds work).
    public var automatic: Bool

    public init(path: String, folderID: UUID?, replacing: UUID?, automatic: Bool) {
        self.path = path
        self.folderID = folderID
        self.replacing = replacing
        self.automatic = automatic
    }

    public static func load(from url: URL = LibraryPaths.queueFile) -> [PendingJob] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PendingJob].self, from: data)) ?? []
    }

    public static func save(_ jobs: [PendingJob], to url: URL = LibraryPaths.queueFile) {
        let fm = FileManager.default
        if jobs.isEmpty {
            try? fm.removeItem(at: url)
            return
        }
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(jobs) { try? data.write(to: url, options: .atomic) }
    }
}
