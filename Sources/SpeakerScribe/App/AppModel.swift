import Foundation
import SpeakerScribeCore
import SwiftUI

enum SidebarSelection: Hashable {
    case library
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
    var state: State = .queued
    var title: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var jobs: [Job] = []
    @Published var selection: SidebarSelection?
    /// Folder whose rename prompt is showing (driven from several places in the UI).
    @Published var folderBeingRenamed: UUID?

    @AppStorage("asrModel") var asrModel: ASRModelChoice = .multilingual
    @AppStorage("speakerCount") var speakerCount: Int = 0  // 0 = auto
    @AppStorage("clusteringThreshold") var clusteringThreshold: Double = 0.6

    let store: TranscriptStore
    private let engine = TranscriptionEngine()
    private var worker: Task<Void, Never>?

    static let supportedExtensions: Set<String> = [
        "wav", "mp3", "m4a", "aac", "aif", "aiff", "caf", "flac", "mp4", "mov", "m4v",
    ]

    init(store: TranscriptStore) {
        self.store = store
    }

    /// Queue files for transcription, filed into the folder implied by the current selection.
    func enqueue(_ urls: [URL]) {
        enqueue(urls, filingInto: currentFolder)
    }

    /// Queue files for transcription, filed into `folder` (nil = Unfiled).
    func enqueue(_ urls: [URL], filingInto folder: UUID?) {
        let accepted = urls.filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
        guard !accepted.isEmpty else { return }
        let newJobs = accepted.map { Job(url: $0, folderID: folder) }
        jobs.append(contentsOf: newJobs)
        if selection == nil || selection == .library, let first = newJobs.first {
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

    func cancel(_ jobID: UUID) {
        if case .running = jobs.first(where: { $0.id == jobID })?.state {
            worker?.cancel()
        }
        jobs.removeAll { $0.id == jobID }
    }

    func retry(_ jobID: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[i].state = .queued
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drainQueue()
            self?.worker = nil
            // A job may have been retried/enqueued while we were finishing up.
            if self?.jobs.contains(where: { $0.state == .queued }) == true {
                self?.startWorkerIfNeeded()
            }
        }
    }

    private func drainQueue() async {
        while let job = jobs.first(where: { $0.state == .queued }) {
            let id = job.id
            setState(id, .running(.decodingAudio))

            let options = DiarizationOptions(
                exactSpeakerCount: speakerCount > 0 ? speakerCount : nil,
                clusteringThreshold: clusteringThreshold
            )
            let model = asrModel
            let engine = self.engine
            let url = job.url

            do {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }

                // `transcribe` is nonisolated async, so the heavy work runs off the main actor,
                // while staying in this task so Cancel propagates into the pipeline.
                var transcript = try await engine.transcribe(url: url, model: model, diarization: options) {
                    stage in
                    Task { @MainActor [weak self] in self?.setState(id, .running(stage)) }
                }

                if let folder = job.folderID, store.folder(folder) != nil {
                    transcript.folderID = folder
                }
                store.upsert(transcript)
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
