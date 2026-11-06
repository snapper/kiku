import Foundation

/// Where the transcript library lives on disk. Shared by the app and the MCP server.
///
///     ~/Library/Application Support/SpeakerScribe/
///         Transcripts/<uuid>.json
///         folders.json
///         library-chat.json
///
/// Set `SPEAKERSCRIBE_LIBRARY` to point both at a different directory (handy for testing).
public enum LibraryPaths {
    public static var root: URL {
        if let override = ProcessInfo.processInfo.environment["SPEAKERSCRIBE_LIBRARY"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SpeakerScribe", isDirectory: true)
    }

    public static var transcriptsDirectory: URL { root.appendingPathComponent("Transcripts", isDirectory: true) }
    public static var foldersFile: URL { root.appendingPathComponent("folders.json") }
    public static var libraryChatFile: URL { root.appendingPathComponent("library-chat.json") }

    public static func transcriptFile(_ id: UUID) -> URL {
        transcriptsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    /// Default location of the human-readable Markdown copies.
    public static var defaultMarkdownDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("SpeakerScribe", isDirectory: true)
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

    public func folder(_ id: UUID?) -> Folder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    public func transcripts(inFolder id: UUID?) -> [Transcript] {
        transcripts.filter { $0.folderID == id }
    }
}
