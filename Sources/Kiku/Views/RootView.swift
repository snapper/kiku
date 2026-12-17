import AppKit
import KikuCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    @State private var showImporter = false
    @State private var isDropTargeted = false
    @State private var folderNameDraft = ""

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 260)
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
                    .accessibilityHidden(true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openFiles)) { _ in showImporter = true }
        .onChange(of: model.selection) { _, new in
            AppLog.info("ui", "selected \(Self.describe(new))")
        }
        .onChange(of: model.folderBeingRenamed) { _, id in
            folderNameDraft = id.flatMap { store.folder($0)?.name } ?? ""
        }
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { model.folderBeingRenamed != nil },
                set: { if !$0 { model.folderBeingRenamed = nil } }
            )
        ) {
            TextField("Folder name", text: $folderNameDraft)
            Button("Save") {
                if let id = model.folderBeingRenamed { store.renameFolder(id, to: folderNameDraft) }
                model.folderBeingRenamed = nil
            }
            Button("Cancel", role: .cancel) { model.folderBeingRenamed = nil }
        }
    }

    /// For the log: what is selected, without names.
    static func describe(_ s: SidebarSelection?) -> String {
        switch s {
        case .library: return "Ask All Recordings"
        case .people: return "People"
        case .folder: return "a folder"
        case .transcript: return "a recording"
        case .job: return "a job"
        case nil: return "nothing"
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .library:
            ChatView(scope: .library)
        case .people:
            PeopleView()
        case .folder(let id):
            if store.folder(id) != nil {
                FolderView(folderID: id).id(id)
            } else {
                DropZoneView()
            }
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

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        let unfiled = store.transcripts(inFolder: nil)
        List(selection: $model.selection) {
            Section {
                Label("Ask All Recordings", systemImage: "bubble.left.and.text.bubble.right")
                    .tag(SidebarSelection.library)
                    .help("Chat with everything you've recorded")
                // No .badge here: selecting a badged sidebar row blanked the whole window
                // (sidebar included) on macOS 27. The count is shown on the People screen instead.
                Label("People", systemImage: "person.2")
                    .tag(SidebarSelection.people)
                    .help("People kiku recognises by voice")
            }

            if !model.jobs.isEmpty {
                Section("Processing") {
                    ForEach(model.jobs) { job in
                        JobRow(job: job).tag(SidebarSelection.job(job.id))
                    }
                }
            }

            if !store.folders.isEmpty {
                Section("Folders") {
                    ForEach(store.folders) { folder in
                        folderRow(folder)
                        if !collapsed.contains(folder.id) {
                            ForEach(store.transcripts(inFolder: folder.id)) { t in
                                RecordingRow(transcript: t)
                                    .padding(.leading, 18)
                                    .tag(SidebarSelection.transcript(t.id))
                            }
                        }
                    }
                }
            }

            if !unfiled.isEmpty {
                Section {
                    ForEach(unfiled) { t in
                        RecordingRow(transcript: t)
                            .tag(SidebarSelection.transcript(t.id))
                            .dropDestination(for: String.self) { items, _ in
                                handleDrop(items, into: nil)
                            }
                    }
                } header: {
                    Text(store.folders.isEmpty ? "Recordings" : "Not in a Folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .dropDestination(for: String.self) { items, _ in
                            handleDrop(items, into: nil)
                        }
                        .help(store.folders.isEmpty ? "" : "Drop recordings here to take them out of their folder")
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button {
                        newFolder()
                    } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Create a folder to group recordings, set their session type and chat with them together")
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(.bar)
        }
    }

    private func folderRow(_ folder: Folder) -> some View {
        let count = store.transcripts(inFolder: folder.id).count
        let isOpen = !collapsed.contains(folder.id)
        return HStack(spacing: 6) {
            Button {
                if isOpen { collapsed.insert(folder.id) } else { collapsed.remove(folder.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(isOpen ? "Collapse \(folder.name)" : "Expand \(folder.name)")

            Label(folder.name, systemImage: "folder")
            Spacer()
            Text("\(count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .tag(SidebarSelection.folder(folder.id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(folder.name) folder, \(count) recording\(count == 1 ? "" : "s")")
        .dropDestination(for: String.self) { items, _ in
            collapsed.remove(folder.id)
            return handleDrop(items, into: folder.id)
        }
        .contextMenu {
            Button("Rename…") { model.folderBeingRenamed = folder.id }
            Button("Show Markdown Copies in Finder") {
                let url = store.markdownMirrorURL.appendingPathComponent(MarkdownMirror.sanitize(folder.name))
                NSWorkspace.shared.open(FileManager.default.fileExists(atPath: url.path) ? url : store.markdownMirrorURL)
            }
            Divider()
            Button("Delete Folder (Keeps Recordings)", role: .destructive) {
                if model.selection == .folder(folder.id) { model.selection = nil }
                store.deleteFolder(folder.id)
            }
        }
    }

    private func newFolder() {
        let folder = store.createFolder(named: "New Folder")
        model.selection = .folder(folder.id)
        model.folderBeingRenamed = folder.id
    }

    /// Accepts dragged recordings (their UUID string) and files dragged in from Finder.
    private func handleDrop(_ items: [String], into folder: UUID?) -> Bool {
        var moved: [UUID] = []
        var files: [URL] = []
        for item in items {
            if let id = UUID(uuidString: item), store.transcript(id) != nil {
                moved.append(id)
            } else if let url = URL(string: item), url.isFileURL {
                files.append(url)
            } else if item.hasPrefix("/") {
                files.append(URL(fileURLWithPath: item))
            }
        }
        if !moved.isEmpty { store.move(moved, to: folder) }
        if !files.isEmpty { model.enqueue(files, filingInto: folder) }
        return !moved.isEmpty || !files.isEmpty
    }
}

struct RecordingRow: View {
    @EnvironmentObject private var store: TranscriptStore
    @AppStorage(DemoCopy.replacementsKey) private var demoReplacementsText = ""
    @EnvironmentObject private var model: AppModel
    let transcript: Transcript

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(transcript.title).lineLimit(1)
            Text("\(TimeFormat.duration(transcript.duration)) · \(transcript.speakers.count) speaker\(transcript.speakers.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .draggable(transcript.id.uuidString)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(transcript.title), \(TimeFormat.spoken(transcript.duration)), \(transcript.speakers.count) speaker\(transcript.speakers.count == 1 ? "" : "s")"
        )
        .contextMenu {
            Button("Rename…") {
                model.selection = .transcript(transcript.id)
                model.renamingRecordingID = transcript.id
            }
            MoveToMenu(transcriptIDs: [transcript.id], current: transcript.folderID)
            Button("Show Audio in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([transcript.sourceURL])
            }
            Button("Make Demo Copy") {
                if let id = store.makeDemoCopy(of: transcript.id) { model.selection = .transcript(id) }
            }
            .disabled(DemoCopy.parse(demoReplacementsText).isEmpty)
            Divider()
            Button("Delete Transcript", role: .destructive) {
                if model.selection == .transcript(transcript.id) { model.selection = nil }
                store.delete(transcript.id)
            }
        }
    }
}

/// "Move to ▸" menu used in the sidebar, the transcript toolbar and the folder view.
struct MoveToMenu: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    let transcriptIDs: [UUID]
    let current: UUID?

    var body: some View {
        Menu("Move to") {
            Button("Unfiled") { store.move(transcriptIDs, to: nil) }
                .disabled(current == nil)
            if !store.folders.isEmpty { Divider() }
            ForEach(store.folders) { folder in
                Button(folder.name) { store.move(transcriptIDs, to: folder.id) }
                    .disabled(current == folder.id)
            }
            Divider()
            Button("New Folder…") {
                let folder = store.createFolder(named: "New Folder")
                store.move(transcriptIDs, to: folder.id)
                model.folderBeingRenamed = folder.id
            }
        }
    }
}

// MARK: - Folder detail

struct FolderView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    let folderID: UUID
    @State private var editingVocabulary = false
    @State private var mode: Mode = .recordings

    enum Mode: String, CaseIterable, Identifiable {
        case recordings = "Recordings", trends = "Trends"
        var id: String { rawValue }
    }

    var body: some View {
        if let folder = store.folder(folderID) {
            let recordings = store.transcripts(inFolder: folderID)
                .sorted { TrendsEngine.date(of: $0) > TrendsEngine.date(of: $1) }
            HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(folder.name, systemImage: "folder")
                                .font(.title2.weight(.semibold))
                            Spacer()
                            Button("Vocabulary…") { editingVocabulary = true }
                                .help("Names and terms to recognise correctly in this folder")
                            Button("Rename…") { model.folderBeingRenamed = folderID }
                        }
                        Text("\(recordings.count) recording\(recordings.count == 1 ? "" : "s") · \(TimeFormat.duration(recordings.reduce(0) { $0 + $1.duration })) total")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Picker("Session type", selection: Binding(
                                get: { folder.sessionType ?? .general },
                                set: { newValue in store.updateFolder(folderID) { $0.sessionType = newValue } }
                            )) {
                                ForEach(SessionType.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .fixedSize()
                            .help("Default for recordings in this folder; each recording can override it")
                        }
                        .padding(.top, 6)
                        Text((folder.sessionType ?? .general).summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    if !recordings.isEmpty {
                        Picker("View", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        .help("See the recordings, or how things are changing across them")
                    }
                    Divider()

                    if !recordings.isEmpty, mode == .trends {
                        TrendsView(folder: folder, recordings: recordings)
                    } else if recordings.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                            Text("Drag recordings onto this folder in the sidebar, or drop audio files here while the folder is selected.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: 320)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(recordings) { t in
                            Button {
                                model.selection = .transcript(t.id)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.title).fontWeight(.medium)
                                        Text(t.speakers.map(\.name).joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(TrendsEngine.date(of: t), style: .date).font(.caption).foregroundStyle(.secondary)
                                    Text(TimeFormat.duration(t.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .draggable(t.id.uuidString)
                            .accessibilityHint("Opens the transcript")
                            .contextMenu {
                                MoveToMenu(transcriptIDs: [t.id], current: t.folderID)
                            }
                        }
                    }
                }
                .frame(minWidth: 300)

                ChatView(scope: .folder(folderID))
                    .frame(minWidth: 280, idealWidth: 400)
            }
            .navigationTitle(folder.name)
            .sheet(isPresented: $editingVocabulary) {
                FolderVocabularySheet(folderID: folderID)
            }
        }
    }
}

struct FolderVocabularySheet: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let folderID: UUID
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Vocabulary for “\(store.folder(folderID)?.name ?? "")”").font(.headline)
            Text("Used together with your global vocabulary for recordings in this folder, e.g. client names, products, project codenames. One term per line; optionally add what it gets misheard as after “=”.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 180)
                .border(Color.secondary.opacity(0.3))
                .accessibilityLabel("Folder vocabulary terms")
            let short = Vocabulary.tooShort(Vocabulary.parse(text))
            if !short.isEmpty {
                Label("Ignored (too short): \(short.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("Save & Re-transcribe Folder") {
                    save()
                    for t in store.transcripts(inFolder: folderID) { model.retranscribe(t.id) }
                    dismiss()
                }
                .disabled(store.transcripts(inFolder: folderID).isEmpty)
                .help("Run every recording in this folder again with the new vocabulary")
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    save()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { text = store.folder(folderID)?.vocabulary ?? "" }
    }

    private func save() {
        store.updateFolder(folderID) { $0.vocabulary = text }
    }
}

// MARK: - Jobs & empty state

struct JobRow: View {
    @ObservedObject private var live = LiveActivityMonitor.shared
    let job: Job

    /// Watch-folder jobs held by streaming-safe mode.
    private var held: Bool { job.state == .queued && job.automatic && live.shouldHold }

    var body: some View {
        HStack(spacing: 8) {
            switch job.state {
            case .queued where held:
                Image(systemName: "pause.circle").foregroundStyle(.secondary)
                    .help("Waiting until you're done: \(live.summary)")
            case .queued:
                Image(systemName: "clock").foregroundStyle(.secondary)
            case .running:
                ProgressView().controlSize(.small)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text(job.title).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(job.title), \(stateDescription)")
    }

    private var stateDescription: String {
        switch job.state {
        case .queued: return held ? "waiting: \(live.summary)" : "queued"
        case .running(let stage): return stage.label
        case .failed(let message): return "failed: \(message)"
        }
    }
}

struct JobView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: TranscriptStore
    @ObservedObject private var live = LiveActivityMonitor.shared
    let job: Job

    /// Jobs that will run before this one.
    private var ahead: Int {
        guard let i = model.jobs.firstIndex(where: { $0.id == job.id }) else { return 0 }
        let hold = live.shouldHold
        return model.jobs[..<i].filter {
            if case .running = $0.state { return true }
            return $0.state == .queued && !($0.automatic && hold)
        }.count
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(job.title).font(.title2.weight(.semibold))
            if job.replacing != nil {
                Label("Re-transcribing. Speaker names you set will be kept where possible.", systemImage: "arrow.clockwise")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let folder = job.folderID.flatMap({ store.folder($0) }) {
                Label("Will be filed in “\(folder.name)”", systemImage: "folder")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            switch job.state {
            case .queued where job.automatic && live.shouldHold:
                VStack(spacing: 8) {
                    Label("Waiting until you're done: \(live.summary)", systemImage: "pause.circle")
                        .foregroundStyle(.secondary)
                    Text("Streaming-safe mode holds watch-folder files while you're live. Change what counts in Settings → Streaming-safe mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button("Transcribe Now") { model.runNow(job.id) }
                }
            case .queued:
                Text(ahead == 0 ? "Starting…" : "Waiting for \(ahead) recording\(ahead == 1 ? "" : "s") ahead…")
                    .foregroundStyle(.secondary)
            case .running(let stage):
                VStack(spacing: 8) {
                    if let f = stage.fraction {
                        ProgressView(value: f).frame(width: 320)
                            .accessibilityLabel(stage.label)
                            .accessibilityValue("\(Int(f * 100)) percent")
                    } else {
                        ProgressView().frame(width: 320)
                            .accessibilityLabel(stage.label)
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
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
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
