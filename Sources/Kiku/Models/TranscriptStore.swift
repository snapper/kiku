import Foundation
import KikuCore
import SwiftUI

/// The app's source of truth for transcripts and folders, persisted as JSON in
/// ~/Library/Application Support/kiku (see `LibraryPaths`). The MCP server reads
/// the same files.
@MainActor
final class TranscriptStore: ObservableObject {
    @Published private(set) var transcripts: [Transcript] = []
    @Published private(set) var folders: [Folder] = []
    /// People kiku recognises by voice (voice signatures).
    @Published private(set) var people: [Person] = []
    /// Name known voices automatically in new recordings. Read straight from UserDefaults
    /// (views bind to it with their own @AppStorage) rather than kept as published state here.
    var recogniseVoices: Bool {
        UserDefaults.standard.object(forKey: "recogniseVoices") as? Bool ?? true
    }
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
        people = LibrarySnapshot.loadPeople()
        backfillRecordingDates()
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

    /// Rename a recording (blank names are ignored).
    func renameRecording(_ id: UUID, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        update(id) { $0.title = name }
    }

    /// Demo replacements from Settings ("Rowan = Casey").
    var demoReplacements: [Replacement] {
        DemoCopy.parse(UserDefaults.standard.string(forKey: DemoCopy.replacementsKey) ?? "")
    }

    /// Duplicate a recording with the demo replacements applied. The original is untouched.
    @discardableResult
    func makeDemoCopy(of id: UUID) -> UUID? {
        guard let t = transcript(id) else { return nil }
        let copy = DemoCopy.make(t, rules: demoReplacements)
        upsert(copy)
        ChatPreparer.shared.enqueue(copy.id, store: self)
        AppLog.info("demo", "made demo copy of \(t.id) with \(demoReplacements.count) replacement(s)")
        return copy.id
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

    /// Recordings transcribed before 0.9 have no recording date: work it out from the filename or
    /// the audio file's dates, once.
    private func backfillRecordingDates() {
        for i in transcripts.indices where transcripts[i].recordedAt == nil {
            let url = transcripts[i].sourceURL
            let dates = RecordingDate.fileDates(url)
            guard let when = RecordingDate.guess(fileName: url.lastPathComponent, created: dates.created, modified: dates.modified)
            else { continue }
            transcripts[i].recordedAt = when
            save(transcripts[i])
        }
    }

    // MARK: - People and voice signatures

    /// Run on a freshly transcribed recording: learn from speakers that already carry names you
    /// gave them (re-transcribing), then name remaining speakers whose voice is known.
    func applyVoiceSignatures(to t: inout Transcript) {
        var people = self.people
        VoiceLibrary.enrollNamedSpeakers(&t, people: &people)
        if recogniseVoices { VoiceLibrary.recognise(&t, people: people) }
        setPeople(people)
    }

    /// You named a speaker: rename and teach kiku their voice.
    func nameSpeaker(_ transcriptID: UUID, speaker key: String, as name: String) {
        var people = self.people
        update(transcriptID) { VoiceLibrary.name(&$0, speaker: key, as: name, people: &people) }
        setPeople(people)
    }

    func confirmSpeaker(_ transcriptID: UUID, speaker key: String) {
        var people = self.people
        update(transcriptID) { VoiceLibrary.confirm(&$0, speaker: key, people: &people) }
        setPeople(people)
    }

    func rejectSpeaker(_ transcriptID: UUID, speaker key: String) {
        var people = self.people
        update(transcriptID) { VoiceLibrary.reject(&$0, speaker: key, people: &people) }
        setPeople(people)
    }

    func setMe(_ transcriptID: UUID, speaker key: String, isMe: Bool) {
        var people = self.people
        update(transcriptID) { VoiceLibrary.setMe(&$0, speaker: key, isMe: isMe, people: &people) }
        setPeople(people)
    }

    /// Mark a person as you (only one can be), or clear it.
    func setPersonIsMe(_ id: UUID, _ isMe: Bool) {
        var people = self.people
        for i in people.indices { people[i].isMe = isMe ? (people[i].id == id) : (people[i].isMe && people[i].id != id) }
        setPeople(people)
    }

    func renamePerson(_ id: UUID, to name: String) {
        var people = self.people
        var all = transcripts
        VoiceLibrary.rename(person: id, to: name, people: &people, transcripts: &all)
        saveChanged(all)
        setPeople(people)
    }

    /// Delete a person's voiceprints; their names stay in transcripts.
    func forgetPerson(_ id: UUID) {
        var people = self.people
        var all = transcripts
        VoiceLibrary.forget(person: id, people: &people, transcripts: &all)
        saveChanged(all)
        setPeople(people)
    }

    func forgetAllVoices() {
        for person in people { forgetPerson(person.id) }
    }

    /// Recordings in which this person's voice is linked.
    func recordings(of personID: UUID) -> [Transcript] {
        transcripts.filter { $0.speakers.contains { $0.personID == personID } }
    }

    private func setPeople(_ newValue: [Person]) {
        guard newValue != people else { return }
        people = newValue
        do {
            try encoder.encode(people).write(to: LibraryPaths.peopleFile, options: .atomic)
        } catch {
            NSLog("kiku: failed to save people: \(error)")
        }
    }

    private func saveChanged(_ all: [Transcript]) {
        for t in all where t != transcript(t.id) { upsert(t) }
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
            NSLog("kiku: failed to save transcript: \(error)")
        }
    }

    private func saveFolders() {
        do {
            try encoder.encode(folders).write(to: LibraryPaths.foldersFile, options: .atomic)
        } catch {
            NSLog("kiku: failed to save folders: \(error)")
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
