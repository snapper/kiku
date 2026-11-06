import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    @State private var showImporter = false
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showImporter = true
                } label: {
                    Label("Add Files", systemImage: "plus")
                }
                .help("Add audio or video files to transcribe")
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio, .movie, .audiovisualContent],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result { model.enqueue(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.enqueue(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.06))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openFiles)) { _ in showImporter = true }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .library:
            ChatView(scope: .library)
        case .transcript(let id):
            if store.transcript(id) != nil {
                TranscriptView(transcriptID: id).id(id)
            } else {
                DropZoneView()
            }
        case .job(let id):
            if let job = model.jobs.first(where: { $0.id == id }) {
                JobView(job: job)
            } else {
                DropZoneView()
            }
        case nil:
            DropZoneView()
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            Section("Ask") {
                Label("All Recordings", systemImage: "bubble.left.and.text.bubble.right")
                    .tag(SidebarSelection.library)
            }

            if !model.jobs.isEmpty {
                Section("Processing") {
                    ForEach(model.jobs) { job in
                        JobRow(job: job).tag(SidebarSelection.job(job.id))
                    }
                }
            }

            Section("Recordings") {
                if store.transcripts.isEmpty {
                    Text("Drop audio files here")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                ForEach(store.transcripts) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).lineLimit(1)
                        Text("\(TimeFormat.duration(t.duration)) · \(t.speakers.count) speaker\(t.speakers.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(SidebarSelection.transcript(t.id))
                    .contextMenu {
                        Button("Show Audio in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([t.sourceURL])
                        }
                        Divider()
                        Button("Delete Transcript", role: .destructive) {
                            if model.selection == .transcript(t.id) { model.selection = nil }
                            store.delete(t.id)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

struct JobRow: View {
    let job: Job

    var body: some View {
        HStack(spacing: 8) {
            switch job.state {
            case .queued:
                Image(systemName: "clock").foregroundStyle(.secondary)
            case .running:
                ProgressView().controlSize(.small)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text(job.title).lineLimit(1)
        }
    }
}

struct JobView: View {
    @EnvironmentObject private var model: AppModel
    let job: Job

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(job.title).font(.title2.weight(.semibold))

            switch job.state {
            case .queued:
                Text("Waiting in queue…").foregroundStyle(.secondary)
            case .running(let stage):
                VStack(spacing: 8) {
                    if let f = stage.fraction {
                        ProgressView(value: f).frame(width: 320)
                    } else {
                        ProgressView().frame(width: 320)
                    }
                    Text(stage.label).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button("Try Again") { model.retry(job.id) }
            }

            Button("Cancel", role: .cancel) { model.cancel(job.id) }
                .buttonStyle(.link)
            Text("Everything runs on this Mac. Audio never leaves your device.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DropZoneView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("Drop audio or video files to transcribe")
                .font(.title3.weight(.semibold))
            Text("WAV, MP3, M4A, FLAC, AIFF, MP4, MOV… Speakers are detected automatically.")
                .foregroundStyle(.secondary)
            Button("Choose Files…") { NotificationCenter.default.post(name: .openFiles, object: nil) }
                .controlSize(.large)
                .padding(.top, 4)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
