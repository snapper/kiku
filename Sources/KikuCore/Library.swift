import Foundation

/// Where the transcript library lives on disk. Shared by the app and the MCP server.
///
///     ~/Library/Application Support/kiku/
///         Transcripts/<uuid>.json
///         folders.json
///         library-chat.json
///
/// Set `KIKU_LIBRARY` to point both at a different directory (handy for testing).
public enum LibraryPaths {
    /// Explicit library location from the environment, if any. (`SPEAKERSCRIBE_LIBRARY` is the
    /// pre-rename name, still honoured.)
    public static var overrideRoot: URL? {
        let env = ProcessInfo.processInfo.environment
        guard let value = [env["KIKU_LIBRARY"], env["SPEAKERSCRIBE_LIBRARY"]].compactMap({ $0 }).first(where: { !$0.isEmpty })
        else { return nil }
        return URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
    }

    public static var root: URL {
        overrideRoot ?? applicationSupport.appendingPathComponent("kiku", isDirectory: true)
    }

    public static var transcriptsDirectory: URL { root.appendingPathComponent("Transcripts", isDirectory: true) }
    public static var foldersFile: URL { root.appendingPathComponent("folders.json") }
    public static var libraryChatFile: URL { root.appendingPathComponent("library-chat.json") }
    /// People kiku recognises by voice, with their voiceprints. Stays on this Mac.
    public static var peopleFile: URL { root.appendingPathComponent("people.json") }
    /// Files waiting to be transcribed, so the queue survives quitting.
    public static var queueFile: URL { root.appendingPathComponent("queue.json") }

    public static func transcriptFile(_ id: UUID) -> URL {
        transcriptsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    /// Default location of the human-readable Markdown copies.
    public static var defaultMarkdownDirectory: URL {
        documents.appendingPathComponent("kiku", isDirectory: true)
    }

    // MARK: Locations used before the app was renamed from SpeakerScribe (for migration)

    public static var legacyRoot: URL { applicationSupport.appendingPathComponent("SpeakerScribe", isDirectory: true) }
    public static var legacyMarkdownDirectory: URL { documents.appendingPathComponent("SpeakerScribe", isDirectory: true) }

    private static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
}

/// Moves data from the pre-rename (SpeakerScribe) locations to kiku's.
public enum LibraryMigration {
    /// Moves the directory at `source` to `destination` when `source` exists and `destination`
    /// is missing or holds nothing worth keeping (no files other than `.DS_Store`, ignoring
    /// empty subfolders). Never merges or overwrites real data.
    /// - Returns: whether anything was moved.
    @discardableResult
    public static func moveDirectoryIfNeeded(from source: URL, to destination: URL) throws -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else { return false }
        if fm.fileExists(atPath: destination.path) {
            guard isEffectivelyEmpty(destination) else { return false }
            try fm.removeItem(at: destination)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: source, to: destination)
        return true
    }

    static func isEffectivelyEmpty(_ url: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return true
        }
        for case let item as URL in walker {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir && item.lastPathComponent != ".DS_Store" { return false }
        }
        return true
    }
}

public enum LibraryCoding {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Read-only snapshot of the library, loaded fresh from disk.
public struct LibrarySnapshot: Sendable {
    public var transcripts: [Transcript]
    public var folders: [Folder]

    public init(transcripts: [Transcript], folders: [Folder]) {
        self.transcripts = transcripts
        self.folders = folders
    }

    public static func load() -> LibrarySnapshot {
        LibrarySnapshot(transcripts: loadTranscripts(), folders: loadFolders())
    }

    public static func loadTranscripts() -> [Transcript] {
        let decoder = LibraryCoding.decoder()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: LibraryPaths.transcriptsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Transcript.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public static func loadFolders() -> [Folder] {
        guard let data = try? Data(contentsOf: LibraryPaths.foldersFile),
              let folders = try? LibraryCoding.decoder().decode([Folder].self, from: data)
        else { return [] }
        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func loadPeople() -> [Person] {
        guard let data = try? Data(contentsOf: LibraryPaths.peopleFile),
              let people = try? LibraryCoding.decoder().decode([Person].self, from: data)
        else { return [] }
        return people
    }

    public func folder(_ id: UUID?) -> Folder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    public func transcripts(inFolder id: UUID?) -> [Transcript] {
        transcripts.filter { $0.folderID == id }
    }
}
