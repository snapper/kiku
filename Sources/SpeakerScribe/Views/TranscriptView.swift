import AppKit
import SwiftUI
import SpeakerScribeCore

enum SpeakerPalette {
    static let colors: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .red, .indigo, .brown, .mint, .cyan, .yellow]
    static func color(_ index: Int) -> Color { colors[((index % colors.count) + colors.count) % colors.count] }
}

struct TranscriptView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = AudioPlayer()
    let transcriptID: UUID

    @State private var showChat = true
    @State private var searchText = ""

    var body: some View {
        if let transcript = store.transcript(transcriptID) {
            HSplitView {
                VStack(spacing: 0) {
                    TranscriptHeader(transcript: transcript, player: player)
                    Divider()
                    UtteranceList(transcript: transcript, player: player, searchText: searchText)
                }
                .frame(minWidth: 420)

                if showChat {
                    ChatView(scope: .transcript(transcriptID))
                        .frame(minWidth: 320, idealWidth: 380)
                }
            }
            .navigationTitle(transcript.title)
            .searchable(text: $searchText, placement: .toolbar, prompt: "Search transcript")
            .toolbar {
                ToolbarItemGroup {
                    Menu {
                        MoveToMenu(transcriptIDs: [transcript.id], current: transcript.folderID)
                    } label: {
                        Label("Move", systemImage: "folder")
                    }
                    .help("Move to a folder")

                    Menu {
                        Button("Copy Transcript") { copy(transcript) }
                        if store.markdownMirrorEnabled {
                            Button("Show Markdown Copy in Finder") { revealMarkdown(transcript) }
                        }
                        Divider()
                        Button("Re-transcribe with Current Settings") { model.retranscribe(transcript.id) }
                            .disabled(!FileManager.default.fileExists(atPath: transcript.sourcePath))
                        Divider()
                        ForEach(ExportFormat.allCases) { format in
                            Button("Export \(format.label)…") { export(transcript, as: format) }
                        }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .help("Copy, reveal or export the transcript")

                    Toggle(isOn: $showChat) {
                        Label("Chat", systemImage: "bubble.right")
                    }
                    .help("Chat with this recording")
                }
            }
            .onAppear { player.load(transcript.sourceURL) }
            .onDisappear { player.stop() }
        }
    }

    private func copy(_ t: Transcript) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t.plainText(), forType: .string)
    }

    private func revealMarkdown(_ t: Transcript) {
        guard let rel = MarkdownMirror.paths(transcripts: store.transcripts, folders: store.folders)[t.id] else { return }
        let url = store.markdownMirrorURL.appendingPathComponent(rel)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(store.markdownMirrorURL)
        }
    }

    private func export(_ t: Transcript, as format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(t.title).\(format.fileExtension)"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Exporter.render(t, as: format).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

// MARK: - Header: speakers, talk time, player

struct TranscriptHeader: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    @ObservedObject var player: AudioPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(transcript.title).font(.title2.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("\(TimeFormat.duration(transcript.duration)) · \(transcript.modelName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let corrections = transcript.vocabularyCorrections {
                    VocabularyBadge(corrections: corrections)
                }
            }

            // Talk-time bar
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(transcript.speakerStats) { item in
                        Rectangle()
                            .fill(SpeakerPalette.color(item.speaker.colorIndex))
                            .frame(width: max(2, (geo.size.width - CGFloat(transcript.speakers.count * 2)) * item.share))
                    }
                }
            }
            .frame(height: 6)
            .clipShape(Capsule())
            .accessibilityElement()
            .accessibilityLabel("Talk time")
            .accessibilityValue(
                transcript.speakerStats
                    .map { "\($0.speaker.name) \(Int(($0.share * 100).rounded())) percent" }
                    .joined(separator: ", ")
            )

            // Speaker chips (click to rename / merge)
            FlowLayout(spacing: 8) {
                ForEach(transcript.speakerStats) { item in
                    SpeakerChip(transcript: transcript, speakerStat: item)
                }
                Button {
                    store.update(transcript.id) { _ = $0.addSpeaker() }
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a speaker (then right-click lines to assign them)")
            }

            PlayerBar(player: player, duration: transcript.duration)
        }
        .padding(16)
    }
}

struct SpeakerChip: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    let speakerStat: Transcript.SpeakerStat
    @State private var editing = false
    @State private var draft = ""

    private var lines: Int { transcript.lineCount(for: speakerStat.speaker.id) }
    private var others: [Speaker] { transcript.speakers.filter { $0.id != speakerStat.speaker.id } }
    private var canRemove: Bool { !others.isEmpty }

    private var sharePercent: Int { Int((speakerStat.share * 100).rounded()) }

    private var accessibilityDescription: String {
        let name = speakerStat.speaker.name
        let time = TimeFormat.spoken(speakerStat.talkTime)
        return "\(name), \(sharePercent) percent of talk time, \(time)"
    }

    var body: some View {
        Button {
            draft = speakerStat.speaker.name
            editing = true
        } label: {
            HStack(spacing: 6) {
                Circle().fill(SpeakerPalette.color(speakerStat.speaker.colorIndex)).frame(width: 9, height: 9)
                Text(speakerStat.speaker.name).fontWeight(.medium)
                Text("\(Int((speakerStat.share * 100).rounded()))%").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Click to rename · \(TimeFormat.duration(speakerStat.talkTime)) talk time, \(speakerStat.wordCount) words")
        .accessibilityLabel(accessibilityDescription)
        .accessibilityHint("Rename this speaker. More actions in the context menu.")
        .accessibilityAction(named: "Rename") {
            draft = speakerStat.speaker.name
            editing = true
        }
        .accessibilityAction(named: "Remove") {
            if lines == 0 { remove(reassigningTo: nil) }
        }
        .popover(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Rename speaker").font(.headline)
                TextField("Name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit(commit)
                HStack {
                    removeControl
                    Spacer()
                    Button("Cancel") { editing = false }
                    Button("Save", action: commit).keyboardShortcut(.defaultAction)
                }
            }
            .padding()
        }
        .contextMenu {
            Button("Rename…") {
                draft = speakerStat.speaker.name
                editing = true
            }
            Menu("Merge Into") {
                ForEach(others) { other in
                    Button(other.name) { remove(reassigningTo: other.id) }
                }
            }
            .disabled(!canRemove)
            Divider()
            removeControl
        }
    }

    /// An empty speaker (e.g. one just added with +) is removed outright. A speaker with lines
    /// can only be removed by choosing who takes over those lines, so nothing is ever lost.
    @ViewBuilder
    private var removeControl: some View {
        if lines == 0 {
            Button("Remove Speaker", role: .destructive) { remove(reassigningTo: nil) }
                .disabled(!canRemove)
                .help(canRemove ? "This speaker has no lines" : "A transcript needs at least one speaker")
        } else {
            Menu("Remove, Moving \(lines) Line\(lines == 1 ? "" : "s") To") {
                ForEach(others) { other in
                    Button(other.name) { remove(reassigningTo: other.id) }
                }
            }
            .disabled(!canRemove)
            .fixedSize()
        }
    }

    private func remove(reassigningTo target: String?) {
        editing = false
        store.update(transcript.id) { _ = $0.removeSpeaker(speakerStat.speaker.id, reassigningTo: target) }
    }

    private func commit() {
        store.update(transcript.id) { $0.renameSpeaker(speakerStat.speaker.id, to: draft) }
        editing = false
    }
}

struct PlayerBar: View {
    @ObservedObject var player: AudioPlayer
    let duration: Double

    var body: some View {
        if player.isAvailable {
            HStack(spacing: 12) {
                Button { player.skip(-10) } label: { Image(systemName: "gobackward.10") }
                    .accessibilityLabel("Back 10 seconds")
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.skip(10) } label: { Image(systemName: "goforward.10") }
                    .accessibilityLabel("Forward 10 seconds")

                Slider(
                    value: Binding(get: { min(player.currentTime, duration) }, set: { player.play(from: $0) }),
                    in: 0...max(duration, 1)
                )
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(TimeFormat.spoken(player.currentTime)) of \(TimeFormat.spoken(duration))")
                Text("\(TimeFormat.clock(player.currentTime)) / \(TimeFormat.clock(duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .buttonStyle(.borderless)
        } else {
            Label("Original audio file not found — playback unavailable.", systemImage: "speaker.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Utterances

struct UtteranceList: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    @ObservedObject var player: AudioPlayer
    let searchText: String

    private var visible: [Utterance] {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return transcript.utterances }
        return transcript.utterances.filter {
            $0.text.localizedCaseInsensitiveContains(q)
                || transcript.speakerName($0.speakerKey).localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(visible) { u in
                    UtteranceRow(
                        utterance: u,
                        speaker: transcript.speaker(u.speakerKey),
                        isActive: player.isPlaying && player.currentTime >= u.start && player.currentTime < u.end,
                        onPlay: { player.play(from: u.start) }
                    )
                    .contextMenu {
                        Button("Play From Here") { player.play(from: u.start) }
                        Button("Copy Text") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(u.text, forType: .string)
                        }
                        Menu("Change Speaker") {
                            ForEach(transcript.speakers) { s in
                                Button(s.name) {
                                    store.update(transcript.id) { $0.reassign(utterance: u.id, to: s.id) }
                                }
                                .disabled(s.id == u.speakerKey)
                            }
                        }
                    }
                }
                if visible.isEmpty {
                    Text(searchText.isEmpty ? "No speech was detected in this file." : "No matches.")
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .padding(12)
        }
    }
}

struct UtteranceRow: View {
    let utterance: Utterance
    let speaker: Speaker?
    let isActive: Bool
    let onPlay: () -> Void

    var body: some View {
        let color = SpeakerPalette.color(speaker?.colorIndex ?? 0)
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(speaker?.name ?? utterance.speakerKey)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color)
                    Button(action: onPlay) {
                        Text(TimeFormat.clock(utterance.start)).font(.caption.monospacedDigit())
                    }
                    .buttonStyle(.link)
                    .help("Play from here")
                }
                Text(utterance.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isActive ? color.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(speaker?.name ?? utterance.speakerKey), at \(TimeFormat.spoken(utterance.start))")
        .accessibilityValue(utterance.text)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .accessibilityAction(named: "Play from here", onPlay)
    }
}

/// Simple wrapping layout for speaker chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}


/// Shows what custom vocabulary changed in this transcript.
struct VocabularyBadge: View {
    let corrections: [String]
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Label("\(corrections.count)", systemImage: "character.book.closed")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        .help("Custom vocabulary corrections")
        .accessibilityLabel("\(corrections.count) custom vocabulary correction\(corrections.count == 1 ? "" : "s")")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Custom vocabulary").font(.headline)
                if corrections.isEmpty {
                    Text("Vocabulary was applied; nothing needed correcting.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(corrections, id: \.self) { Text($0).font(.callout.monospaced()) }
                }
            }
            .padding()
            .frame(minWidth: 240, alignment: .leading)
        }
    }
}
