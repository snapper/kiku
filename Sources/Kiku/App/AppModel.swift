import Foundation
import KikuCore
import SwiftUI

enum SidebarSelection: Hashable {
    case library
    case people
    case folder(UUID)
    case transcript(UUID)
    case job(UUID)
}

/// A file waiting for, or going through, the transcription pipeline.
struct Job: Identifiable, Equatable {
    enum State: Equatable {
        case queued
        case running(PipelineStage)
        case failed(String)
    }

    let id = UUID()
    let url: URL
    /// Folder the finished transcript is filed into (nil = Unfiled).
    var folderID: UUID?
    /// When set, the result replaces this existing transcript (Re-transcribe).
    var replacing: UUID?
    /// Queued by the watch folder rather than by you: waits while streaming-safe mode holds work.
    var automatic = false
    var state: State = .queued
    var title: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var jobs: [Job] = [] {
        // Progress updates change jobs many times a second; only save when the queue itself changes.
        didSet {
            if oldValue.map({ "\($0.id)\($0.automatic)" }) != jobs.map({ "\($0.id)\($0.automatic)" }) { saveQueue() }
        }
    }
    @Published var selection: SidebarSelection?
    /// The recording whose title is being edited in the transcript header.
    @Published var renamingRecordingID: UUID?
    /// Folder whose rename prompt is showing (driven from several places in the UI).
    @Published var folderBeingRenamed: UUID?

    @AppStorage("asrModel") var asrModel: ASRModelChoice = .multilingual
    @AppStorage("speakerCount") var speakerCount: Int = 0  // 0 = auto
    @AppStorage("clusteringThreshold") var clusteringThreshold: Double = 0.6
    /// Global custom vocabulary, one term per line (see `Vocabulary.parse`).
    @AppStorage("globalVocabulary") var globalVocabulary: String = ""
    /// Also boost the names you've given speakers anywhere in your library.
    @AppStorage("vocabularyIncludesSpeakerNames") var vocabularyIncludesSpeakerNames = true
    /// Your name, used to recognise you in recordings ("This is me") for personal coaching.
    @AppStorage("myName") var myName: String = ""

    let store: TranscriptStore
    private let engine = TranscriptionEngine()
    private var worker: Task<Void, Never>?

    static let supportedExtensions: Set<String> = [
        "wav", "mp3", "m4a", "aac", "aif", "aiff", "caf", "flac", "mp4", "mov", "m4v",
    ]

    init(store: TranscriptStore) {
        self.store = store
        // Know whether you're live before any restored watch-folder job starts.
        LiveActivityMonitor.shared.start()
        restoreQueue()
    }

    // MARK: - Saved queue

    /// Put back anything that was waiting when kiku last quit (files that still exist).
    private func restoreQueue() {
        let saved = PendingJob.load()
        guard !saved.isEmpty else { return }
        let restored: [Job] = saved.compactMap { p in
            guard FileManager.default.fileExists(atPath: p.path) else { return nil }
            var job = Job(url: URL(fileURLWithPath: p.path), folderID: p.folderID)
            job.replacing = p.replacing.flatMap { store.transcript($0) != nil ? $0 : nil }
            job.automatic = p.automatic
            return job
        }
        AppLog.info("queue", "restored \(restored.count) of \(saved.count) queued file(s) from last time")
        jobs = restored
        if !restored.isEmpty { startWorkerIfNeeded() }
    }

    private func saveQueue() {
        // Failed jobs are kept too, so they can be retried after a restart.
        PendingJob.save(jobs.map {
            PendingJob(path: $0.url.path, folderID: $0.folderID, replacing: $0.replacing, automatic: $0.automatic)
        })
    }

    /// Queue files for transcription, filed into the folder implied by the current selection.
    func enqueue(_ urls: [URL]) {
        enqueue(urls, filingInto: currentFolder)
    }

    /// Queue files for transcription, filed into `folder` (nil = Unfiled). `select` shows the
    /// first job (off for the watch folder, so the screen doesn't jump while you're working).
    func enqueue(_ urls: [URL], filingInto folder: UUID?, select: Bool = true, automatic: Bool = false) {
        let accepted = urls.filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
        guard !accepted.isEmpty else { return }
        let newJobs = accepted.map { url -> Job in
            var job = Job(url: url, folderID: folder)
            job.automatic = automatic
            return job
        }
        jobs.append(contentsOf: newJobs)
        if select, selection == nil || selection == .library, let first = newJobs.first {
            selection = .job(first.id)
        }
        startWorkerIfNeeded()
    }

    /// The folder implied by the current sidebar selection.
    var currentFolder: UUID? {
        switch selection {
        case .folder(let id): return id
        case .transcript(let id): return store.transcript(id)?.folderID
        default: return nil
        }
    }

    /// Run an existing recording through the pipeline again with the current settings and
    /// vocabulary. Keeps its id, title, folder and chat; speaker names are carried over by
    /// matching speakers on time overlap.
    func retranscribe(_ transcriptID: UUID) {
        guard let t = store.transcript(transcriptID),
              !jobs.contains(where: { $0.replacing == transcriptID })
        else { return }
        var job = Job(url: t.sourceURL, folderID: t.folderID)
        job.replacing = transcriptID
        jobs.append(job)
        selection = .job(job.id)
        startWorkerIfNeeded()
    }

    /// The vocabulary that applies to a recording filed in `folder`.
    func vocabulary(forFolder folder: UUID?) -> [VocabularyTerm] {
        let folderTerms = folder.flatMap { store.folder($0) }.map { Vocabulary.parse($0.vocabulary) } ?? []
        let names = vocabularyIncludesSpeakerNames ? Vocabulary.speakerNameTerms(from: store.transcripts) : []
        // Folder terms first so their aliases win; cap names to keep the list focused.
        return Vocabulary.merge(folderTerms, Vocabulary.parse(globalVocabulary), Array(names.prefix(200)))
    }

    func cancel(_ jobID: UUID) {
        if case .running = jobs.first(where: { $0.id == jobID })?.state {
            worker?.cancel()
        }
        jobs.removeAll { $0.id == jobID }
    }

    /// Run a held watch-folder job anyway (treat it as one you added yourself).
    func runNow(_ jobID: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[i].automatic = false
        AppLog.info("live", "running a held watch-folder job now, at your request")
        startWorkerIfNeeded()
    }

    func retry(_ jobID: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[i].state = .queued
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        // Streaming-safe mode runs transcription at utility priority, so live audio and video
        // apps always come first.
        let priority: TaskPriority = LiveActivityMonitor.setting(LiveActivityMonitor.enabledKey) ? .utility : .userInitiated
        worker = Task(priority: priority) { [weak self] in
            await self?.drainQueue()
            self?.worker = nil
            // A job may have been retried/enqueued while we were finishing up.
            if self?.jobs.contains(where: { $0.state == .queued }) == true {
                self?.startWorkerIfNeeded()
            }
        }
    }

    private func drainQueue() async {
        while jobs.contains(where: { $0.state == .queued }) {
            // Watch-folder jobs wait while you're live (streaming-safe mode); yours run now.
            let hold = LiveActivityMonitor.shared.shouldHold
            guard let job = jobs.first(where: { $0.state == .queued && !($0.automatic && hold) }) else {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { break }
                continue
            }
            let id = job.id
            setState(id, .running(.decodingAudio))

            let options = DiarizationOptions(
                exactSpeakerCount: speakerCount > 0 ? speakerCount : nil,
                clusteringThreshold: clusteringThreshold
            )
            let model = asrModel
            let engine = self.engine
            let url = job.url
            let terms = self.vocabulary(forFolder: job.folderID)

            do {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }

                // `transcribe` is nonisolated async, so the heavy work runs off the main actor,
                // while staying in this task so Cancel propagates into the pipeline.
                var transcript = try await engine.transcribe(
                    url: url, model: model, diarization: options, vocabulary: terms
                ) { [weak self] stage in
                    Task { @MainActor in self?.setState(id, .running(stage)) }
                }

                if let folder = job.folderID, store.folder(folder) != nil {
                    transcript.folderID = folder
                }
                if let oldID = job.replacing, let old = store.transcript(oldID) {
                    transcript.carryOverSpeakerNames(from: old)
                    transcript.id = old.id
                    transcript.title = old.title
                    transcript.createdAt = old.createdAt
                    transcript.recordedAt = old.recordedAt ?? transcript.recordedAt
                    transcript.folderID = old.folderID
                    transcript.chat = old.chat
                    transcript.sessionType = old.sessionType
                    // Keep "This is me" on whichever new speaker took over that (non-default) name.
                    if let oldMe = old.meSpeakerKey, let name = old.speaker(oldMe)?.name,
                       !Vocabulary.isDefaultSpeakerName(name) {
                        transcript.meSpeakerKey = transcript.speakers.first { $0.name == name }?.id
                    }
                }
                // Voice signatures: learn from carried-over names, then recognise known voices.
                store.applyVoiceSignatures(to: &transcript)
                store.upsert(transcript)
                // Read it for chat in the background, so the first summary question is quick.
                ChatPreparer.shared.enqueue(transcript.id, store: store)
                jobs.removeAll { $0.id == id }
                if selection == .job(id) || selection == nil {
                    selection = .transcript(transcript.id)
                }
            } catch is CancellationError {
                jobs.removeAll { $0.id == id }
            } catch {
                setState(id, .failed(error.localizedDescription))
            }
            if Task.isCancelled { break }
        }
    }

    private func setState(_ id: UUID, _ state: Job.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        // Don't let a late progress update overwrite a terminal state.
        if case .failed = jobs[i].state, case .running = state { return }
        jobs[i].state = state
    }
}
