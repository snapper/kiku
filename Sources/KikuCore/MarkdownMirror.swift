import Foundation

/// Keeps a human-readable Markdown copy of every transcript on disk, mirroring the folder
/// structure, so transcripts are available to Spotlight, Finder, Obsidian, grep, etc.
///
///     <directory>/<Folder name>/<Recording title>.md
///     <directory>/<Recording title>.md            (unfiled)
///
/// Only files listed in the hidden manifest (i.e. written by us) are ever deleted, so
/// anything else the user keeps in that directory is left alone.
public enum MarkdownMirror {
    public static let manifestName = ".kiku-manifest.json"
    /// Manifest name used before the rename from SpeakerScribe; read once, then replaced.
    static let legacyManifestName = ".speakerscribe-manifest.json"

    /// Relative Markdown path for each transcript, e.g. "Clients/Kickoff.md".
    public static func paths(transcripts: [Transcript], folders: [Folder]) -> [UUID: String] {
        let folderNames = Dictionary(folders.map { ($0.id, sanitize($0.name)) }, uniquingKeysWith: { a, _ in a })
        var result: [UUID: String] = [:]
        var taken: Set<String> = []

        // Oldest first so the earliest recording keeps the plain filename on title collisions.
        for t in transcripts.sorted(by: { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }) {
            let dir = t.folderID.flatMap { folderNames[$0] }
            let base = sanitize(t.title)
            var rel = dir.map { "\($0)/\(base).md" } ?? "\(base).md"
            if taken.contains(rel.lowercased()) {
                let name = "\(base) (\(t.id.uuidString.prefix(8))).md"
                rel = dir.map { "\($0)/\(name)" } ?? name
            }
            taken.insert(rel.lowercased())
            result[t.id] = rel
        }
        return result
    }

    /// Desired relative path -> file contents.
    public static func plan(transcripts: [Transcript], folders: [Folder]) -> [String: String] {
        let relPaths = Self.paths(transcripts: transcripts, folders: folders)
        var result: [String: String] = [:]
        for t in transcripts {
            guard let rel = relPaths[t.id] else { continue }
            let folderName = t.folderID.flatMap { id in folders.first { $0.id == id }?.name }
            result[rel] = Exporter.markdown(t, folderName: folderName)
        }
        return result
    }

    /// Writes changed files, removes files we previously wrote that are no longer wanted.
    public static func sync(transcripts: [Transcript], folders: [Folder], to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let manifestURL = directory.appendingPathComponent(manifestName)
        let legacyManifestURL = directory.appendingPathComponent(legacyManifestName)
        let previous: [String] =
            (try? JSONDecoder().decode([String].self, from: Data(contentsOf: manifestURL)))
            ?? (try? JSONDecoder().decode([String].self, from: Data(contentsOf: legacyManifestURL)))
            ?? []

        let desired = plan(transcripts: transcripts, folders: folders)

        for (rel, content) in desired {
            let url = directory.appendingPathComponent(rel)
            let data = Data(content.utf8)
            if let existing = try? Data(contentsOf: url), existing == data { continue }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }

        for rel in previous where desired[rel] == nil {
            let url = directory.appendingPathComponent(rel)
            try? fm.removeItem(at: url)
            // Remove the folder too if we emptied it (never the root).
            let parent = url.deletingLastPathComponent()
            if parent.standardizedFileURL != directory.standardizedFileURL,
               let contents = try? fm.contentsOfDirectory(atPath: parent.path),
               contents.filter({ $0 != ".DS_Store" }).isEmpty {
                try? fm.removeItem(at: parent)
            }
        }

        let manifest = try JSONEncoder().encode(desired.keys.sorted())
        try manifest.write(to: manifestURL, options: .atomic)
        try? fm.removeItem(at: legacyManifestURL)
    }

    /// Makes a string safe as a single path component on macOS.
    public static func sanitize(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { s = "Untitled" }
        return String(s.prefix(120))
    }
}
