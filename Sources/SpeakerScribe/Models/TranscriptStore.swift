import Foundation
import SpeakerScribeCore
import SwiftUI

/// The app's source of truth for transcripts and folders, persisted as JSON in
/// ~/Library/Application Support/SpeakerScribe (see `LibraryPaths`). The MCP server reads
/// the same files.
@MainActor
final class TranscriptStore: ObservableObject {
    @Published private(set) var transcripts: [Transcript] = []
    @Published private(set) var folders: [Folder] = []
    @Published var libraryChat: [ChatMessage] = [] {
        didSet { if isLoaded { saveLibraryChat() } }
    }

    @AppStorage("markdownMirrorEnabled") var markdownMirrorEnabled = true {
        didSet { scheduleMirrorSync() }
    }
    @AppStorage("markdownMirrorPath") var markdownMirrorPath = LibraryPaths.defaultMarkdownDirectory.path {
        didSet { scheduleMirrorSync() }
    }
    @Published private(set) var mirrorError: String?

    private let encoder = LibraryCoding.encoder()
    private var isLoaded = false
    private var mirrorTask: Task<Void, Never>?

    init() {
        try? FileManager.default.createDirectory(at: LibraryPaths.transcriptsDirectory, withIntermediateDirectories: true)
        let snapshot = LibrarySnapshot.load()
        transcripts = snapshot.transcripts
        folders = snapshot.folders
        if let data = try? Data(contentsOf: LibraryPaths.libraryChatFile),
           let chat = try? LibraryCoding.decoder().decode([ChatMessage].self, from: data) {
            libraryChat = chat
        }
        isLoaded = true
        scheduleMirrorSync()
    }

    var markdownMirrorURL: URL { URL(fileURLWithPath: markdownMirrorPath, isDirectory: true) }

    // MARK: - Transcripts

    func transcript(_ id: UUID) -> Transcript? {
        transcripts.first { $0.id == id }
    }

    func transcripts(inFolder id: UUID?) -> [Transcript] {
        transcripts.filter { $0.folderID == id }
    }

    func upsert(_ transcript: Transcript) {
        if let i = transcripts.firstIndex(where: { $0.id == transcript.id }) {
            transcripts[i] = transcript
        } else {
            transcripts.insert(transcript, at: 0)
        }
        save(transcript)
        scheduleMirrorSync()
    }

    func update(_ id: UUID, _ change: (inout Transcript) -> Void) {
        guard var t = transcript(id) else { return }
        change(&t)
        upsert(t)
    }

    func delete(_ id: UUID) {
        transcripts.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: LibraryPaths.transcriptFile(id))
        scheduleMirrorSync()
    }

    /// Move recordings into a folder (nil = Unfiled).
    func move(_ ids: [UUID], to folderID: UUID?) {
        guard folderID == nil || folder(folderID!) != nil else { return }
        for id in ids {
            update(id) { $0.folderID = folderID }
        }
    }

    // MARK: - Folders

    func folder(_ id: UUID) -> Folder? {
        folders.first { $0.id == id }
    }

    @discardableResult
    func createFolder(named name: String) -> Folder {
        let folder = Folder(name: uniqueFolderName(name))
        folders.append(folder)
        sortFolders()
        saveFolders()
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = uniqueFolderName(trimmed, excluding: id)
        sortFolders()
        saveFolders()
        scheduleMirrorSync()
    }

    /// Deletes the folder only; its recordings become Unfiled.
    func deleteFolder(_ id: UUID) {
        move(transcripts(inFolder: id).map(\.id), to: nil)
        folders.removeAll { $0.id == id }
        saveFolders()
        scheduleMirrorSync()
    }

    func updateFolder(_ id: UUID, _ change: (inout Folder) -> Void) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        change(&folders[i])
        saveFolders()
    }

    private func uniqueFolderName(_ base: String, excluding id: UUID? = nil) -> String {
        let existing = Set(folders.filter { $0.id != id }.map { $0.name.lowercased() })
        let clean = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Folder" : base
        var name = clean
        var n = 2
        while existing.contains(name.lowercased()) {
            name = "\(clean) \(n)"
            n += 1
        }
        return name
    }

    private func sortFolders() {
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Disk

    private func save(_ t: Transcript) {
        do {
            try encoder.encode(t).write(to: LibraryPaths.transcriptFile(t.id), options: .atomic)
        } catch {
            NSLog("SpeakerScribe: failed to save transcript: \(error)")
        }
    }

    private func saveFolders() {
        do {
            try encoder.encode(folders).write(to: LibraryPaths.foldersFile, options: .atomic)
        } catch {
            NSLog("SpeakerScribe: failed to save folders: \(error)")
        }
    }

    private func saveLibraryChat() {
        try? encoder.encode(libraryChat).write(to: LibraryPaths.libraryChatFile, options: .atomic)
    }

    // MARK: - Markdown mirror

    /// Debounced so a burst of edits (e.g. moving 20 files) results in one sync.
    func scheduleMirrorSync() {
        guard isLoaded else { return }
        mirrorTask?.cancel()
        guard markdownMirrorEnabled else { return }
        let transcripts = self.transcripts
        let folders = self.folders
        let directory = markdownMirrorURL
        mirrorTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            let error: String? = await Task.detached(priority: .utility) {
                do {
                    try MarkdownMirror.sync(transcripts: transcripts, folders: folders, to: directory)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            self?.mirrorError = error
        }
    }
}
