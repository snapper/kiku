import Foundation

/// Decides which files in a watched folder are ready to transcribe. Pure logic, so it's testable;
/// the app does the file system work.
public enum WatchFolderRules {
    /// Finished files are moved here, inside the watched folder.
    public static let doneFolderName = "Transcribed"

    /// A file as seen in one scan.
    public struct Entry: Sendable, Hashable {
        public var name: String
        public var size: Int64
        public var modified: Date

        public init(name: String, size: Int64, modified: Date) {
            self.name = name
            self.size = size
            self.modified = modified
        }
    }

    /// Partial downloads and temporary files that other apps write before the real file appears.
    static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "icloud", "opdownload"]

    /// Whether a file name could be a recording to transcribe.
    public static func isCandidate(_ name: String, extensions: Set<String>) -> Bool {
        guard !name.hasPrefix("."), !name.hasPrefix("~") else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return extensions.contains(ext) && !partialExtensions.contains(ext)
    }

    /// Files ready to take: candidates whose size is unchanged since the previous scan, not empty,
    /// and not modified for `quietPeriod` seconds (so files still being recorded or downloaded
    /// are left alone).
    public static func ready(
        previous: [String: Int64], current: [Entry], extensions: Set<String>,
        now: Date = Date(), quietPeriod: TimeInterval = 8
    ) -> [String] {
        current
            .filter { e in
                isCandidate(e.name, extensions: extensions)
                    && e.size > 0
                    && previous[e.name] == e.size
                    && now.timeIntervalSince(e.modified) >= quietPeriod
            }
            .sorted { $0.modified < $1.modified }
            .map(\.name)
    }

    /// A name that doesn't clash with `existing`: "Call.m4a" → "Call 2.m4a" → "Call 3.m4a".
    public static func uniqueName(_ name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !existing.contains(candidate) { return candidate }
            n += 1
        }
    }
}
