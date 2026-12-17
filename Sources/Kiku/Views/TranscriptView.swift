import AppKit
import SwiftUI
import KikuCore

/// Speaker identity colours: a validated categorical palette (colour-blind-safe adjacent pairs,
/// checked against light and dark surfaces), always assigned in this fixed order, never cycled.
/// Speakers past the eighth get a neutral colour and are identified by name.
enum SpeakerPalette {
    private static let light: [UInt32] = [0x257DE0, 0xF47230, 0x00B894, 0xF2A600, 0xEE7FAC, 0x008A17, 0x6A4CE2, 0xEC4647]
    private static let dark: [UInt32] = [0x338CED, 0xE76624, 0x00A888, 0xD28E05, 0xE24D8B, 0x0AAC23, 0x9887EF, 0xEB6263]

    static var count: Int { light.count }

    static func color(_ index: Int) -> Color {
        guard index >= 0, index < light.count else { return Color(nsColor: .systemGray) }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark[index] : light[index])
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

struct TranscriptView: View {
    @EnvironmentObject private var store: TranscriptStore
    @AppStorage(DemoCopy.replacementsKey) private var demoReplacementsText = ""
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = AudioPlayer()
    let transcriptID: UUID

    @State private var showChat = true
    @State private var searchText = ""
    @State private var mode: Mode = .transcript

    enum Mode: String, CaseIterable, Identifiable {
        case transcript = "Transcript", insights = "Insights"
        var id: String { rawValue }
    }

    var body: some View {
        if let transcript = store.transcript(transcriptID) {
            let sessionType = transcript.effectiveSessionType(folder: transcript.folderID.flatMap { store.folder($0) })
            let meKey = transcript.resolvedMeKey(myName: model.myName, mePersonID: store.people.first(where: \.isMe)?.id)
            HSplitView {
                VStack(spacing: 0) {
                    TranscriptHeader(transcript: transcript, player: player, sessionType: sessionType, meKey: meKey)
                    Divider()
                    switch mode {
                    case .transcript:
                        UtteranceList(transcript: transcript, player: player, searchText: searchText)
                    case .insights:
                        InsightsView(
                            transcript: transcript, sessionType: sessionType, meKey: meKey, player: player,
                            onFind: { phrase in
                                searchText = phrase
                                mode = .transcript
                            })
                    }
                }
                .frame(minWidth: 340)

                if showChat {
                    ChatView(scope: .transcript(transcriptID))
                        .frame(minWidth: 280, idealWidth: 380)
                }
            }
            .navigationTitle(transcript.title)
            .searchable(text: $searchText, placement: .toolbar, prompt: "Search transcript")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .help("Switch between the transcript and its insights")
                }
                ToolbarItemGroup {
                    Menu {
                        MoveToMenu(transcriptIDs: [transcript.id], current: transcript.folderID)
                    } label: {
                        Label("Move", systemImage: "folder")
                    }
                    .help("Move to a folder")

                    Menu {
                        Button("Rename Recording…") { model.renamingRecordingID = transcript.id }
                        Button("Copy Transcript") { copy(transcript) }
                        if store.markdownMirrorEnabled {
                            Button("Show Markdown Copy in Finder") { revealMarkdown(transcript) }
                        }
                        Divider()
                        Button("Re-transcribe with Current Settings") { model.retranscribe(transcript.id) }
                            .disabled(!FileManager.default.fileExists(atPath: transcript.sourcePath))
                        Button("Make Demo Copy") {
                            if let id = store.makeDemoCopy(of: transcript.id) { model.selection = .transcript(id) }
                        }
                        .disabled(DemoCopy.parse(demoReplacementsText).isEmpty)
                        .help("Duplicate this recording with the word replacements from Settings → Demo copies")
                        Divider()
                        ForEach(ExportFormat.allCases) { format in
                            Button("Export \(format.label)…") { export(transcript, as: format) }
                        }
                        Button("Export Insights Report (.md)…") {
                            exportInsights(transcript, sessionType: sessionType, meKey: meKey)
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
            .onAppear {
                player.load(transcript.sourceURL)
                AICoach.prewarm()  // so the first chat question or AI coaching isn't slow
            }
            .onDisappear { player.stop() }
            // Older recordings get ready for chat when you open them.
            .task(id: transcript.id) { ChatPreparer.shared.enqueue(transcript.id, store: store) }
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

    private func exportInsights(_ t: Transcript, sessionType: SessionType, meKey: String?) {
        let corpus = store.transcripts
        let filter = TopicFilter.forRecording(
            t, hiddenText: UserDefaults.standard.string(forKey: TopicFilter.hiddenKey) ?? "",
            renamesText: UserDefaults.standard.string(forKey: TopicFilter.renamesKey) ?? "")
        Task {
            let insights = await Task.detached(priority: .userInitiated) {
                InsightsEngine.analyze(t, sessionType: sessionType, meKey: meKey, corpus: corpus, topicFilter: filter)
            }.value
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(t.title) insights.md"
            panel.allowedContentTypes = [ExportFormat.markdown.contentType]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try Data(InsightsReport.markdown(t, insights).utf8).write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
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
    @EnvironmentObject private var model: AppModel
    @State private var draftTitle = ""
    @FocusState private var titleFocused: Bool
    let transcript: Transcript
    @ObservedObject var player: AudioPlayer
    let sessionType: SessionType
    let meKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                if model.renamingRecordingID == transcript.id {
                    TextField("Recording name", text: $draftTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3)
                        .frame(maxWidth: 420)
                        .focused($titleFocused)
                        .onSubmit(saveTitle)
                        .onExitCommand { model.renamingRecordingID = nil }
                        .onAppear {
                            draftTitle = transcript.title
                            titleFocused = true
                        }
                    Button("Cancel") { model.renamingRecordingID = nil }
                    Button("Rename", action: saveTitle).keyboardShortcut(.defaultAction)
                } else {
                    Text(transcript.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                        .onTapGesture(count: 2) { model.renamingRecordingID = transcript.id }
                        .help("Double-click to rename")
                        .accessibilityAction(named: "Rename") { model.renamingRecordingID = transcript.id }
                }
                Spacer()
                SessionTypeMenu(transcript: transcript, effective: sessionType)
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
                    SpeakerChip(transcript: transcript, speakerStat: item, isMe: item.speaker.id == meKey)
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
        // Leaving a recording mid-rename cancels it (but not when the sidebar's Rename… just opened this one).
        .onChange(of: transcript.id) { _, new in
            if model.renamingRecordingID != new { model.renamingRecordingID = nil }
        }
    }

    private func saveTitle() {
        store.renameRecording(transcript.id, to: draftTitle)
        model.renamingRecordingID = nil
    }
}

struct SpeakerChip: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    let transcript: Transcript
    let speakerStat: Transcript.SpeakerStat
    let isMe: Bool
    @State private var editing = false
    @State private var draft = ""

    private var lines: Int { transcript.lineCount(for: speakerStat.speaker.id) }
    private var others: [Speaker] { transcript.speakers.filter { $0.id != speakerStat.speaker.id } }
    private var canRemove: Bool { !others.isEmpty }

    private var sharePercent: Int { Int((speakerStat.share * 100).rounded()) }

    private var accessibilityDescription: String {
        let name = speakerStat.speaker.name
        let time = TimeFormat.spoken(speakerStat.talkTime)
        return "\(name)\(isMe ? " (you)" : ""), \(sharePercent) percent of talk time, \(time)"
    }

    private var recognition: Recognition? { speakerStat.speaker.recognition }
    private var isVoiceMatch: Bool { recognition == .automatic || recognition == .suggested }

    /// Mark or unmark this speaker as the app's user. Marking also fills in your name: the
    /// speaker gets your saved name if they still have a default one, and a real name you've
    /// given them becomes your saved name if you haven't set one. With a voiceprint, kiku then
    /// recognises your voice in future recordings.
    private func toggleMe() {
        let key = speakerStat.speaker.id
        let currentName = speakerStat.speaker.name
        let myName = model.myName.trimmingCharacters(in: .whitespacesAndNewlines)
        if isMe {
            store.setMe(transcript.id, speaker: key, isMe: false)
            return
        }
        if !myName.isEmpty, Vocabulary.isDefaultSpeakerName(currentName) {
            store.nameSpeaker(transcript.id, speaker: key, as: myName)
        }
        store.setMe(transcript.id, speaker: key, isMe: true)
        if myName.isEmpty, !Vocabulary.isDefaultSpeakerName(currentName) {
            model.myName = currentName
        }
    }

    // The body is split into pieces: as one expression it was too much for the Swift
    // type-checker (Xcode 27 gave up on it).
    private var isAutomatic: Bool { recognition == .automatic }
    private var isSuggested: Bool { recognition == .suggested }

    var body: some View {
        accessible(chip)
            .popover(isPresented: $editing) { editor }
            .contextMenu { menu }
    }

    private var helpText: String {
        let time: String = TimeFormat.duration(speakerStat.talkTime)
        let words: Int = speakerStat.wordCount
        return "Click to rename · " + time + " talk time, " + String(words) + " words"
    }

    private var meActionName: Text { Text(isMe ? "This is not me" : "This is me") }

    private var chip: some View {
        Button(action: startEditing) { chipLabel }
            .buttonStyle(.plain)
            .help(Text(helpText))
    }

    /// VoiceOver label and actions, applied in a separate step to keep each expression small.
    private func accessible<V: View>(_ view: V) -> some View {
        view
            .accessibilityLabel(Text(accessibilityDescription))
            .accessibilityHint(Text("Rename this speaker. More actions in the context menu."))
            .accessibilityAction(named: Text("Rename")) { startEditing() }
            .accessibilityAction(named: Text("Remove")) { removeIfEmpty() }
            .accessibilityAction(named: meActionName) { toggleMe() }
            .accessibilityAction(named: Text("Confirm voice match")) { confirmVoice() }
    }

    private func removeIfEmpty() {
        if lines == 0 { remove(reassigningTo: nil) }
    }

    private func confirmVoice() {
        if isVoiceMatch { store.confirmSpeaker(transcript.id, speaker: speakerStat.speaker.id) }
    }

    private func startEditing() {
        draft = speakerStat.speaker.name
        editing = true
    }

    private var displayName: String { speakerStat.speaker.name + (isSuggested ? "?" : "") }

    private var chipLabel: some View {
        HStack(spacing: 6) {
            Circle().fill(SpeakerPalette.color(speakerStat.speaker.colorIndex)).frame(width: 9, height: 9)
            Text(displayName).fontWeight(.medium)
            if isAutomatic {
                Image(systemName: "waveform")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Recognised by voice")
            }
            if isMe {
                Text("you")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
            }
            Text("\(sharePercent)%").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .overlay {
            if isSuggested {
                Capsule().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isVoiceMatch {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        isSuggested
                            ? "Sounds like \(speakerStat.speaker.name). Is it?"
                            : "Recognised as \(speakerStat.speaker.name) by voice.",
                        systemImage: "waveform")
                        .font(.callout)
                    HStack {
                        Button("Yes, it's \(speakerStat.speaker.name)") {
                            store.confirmSpeaker(transcript.id, speaker: speakerStat.speaker.id)
                            editing = false
                        }
                        Button("No") {
                            store.rejectSpeaker(transcript.id, speaker: speakerStat.speaker.id)
                            editing = false
                        }
                    }
                }
                Divider()
            }
            Text("Rename speaker").font(.headline)
            TextField("Name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .onSubmit(commit)
            Toggle("This is me", isOn: Binding(get: { isMe }, set: { _ in toggleMe() }))
                .help("Personal coaching in Insights is based on this speaker")
            HStack {
                Spacer()
                Button("Cancel") { editing = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .keyboardShortcut(.defaultAction)
            }
            if canRemove {
                Divider()
                removeControl
            }
        }
        .padding()
        .frame(width: 292)
    }

    @ViewBuilder
    private var menu: some View {
        Button("Rename…", action: startEditing)
        Button(isMe ? "This Is Not Me" : "This Is Me") { toggleMe() }
        if isVoiceMatch {
            Button("Yes, This Is \(speakerStat.speaker.name)") {
                store.confirmSpeaker(transcript.id, speaker: speakerStat.speaker.id)
            }
            Button("Not \(speakerStat.speaker.name)") {
                store.rejectSpeaker(transcript.id, speaker: speakerStat.speaker.id)
            }
        }
        Divider()
        Menu("Merge Into") {
            ForEach(others) { other in
                Button(other.name) { remove(reassigningTo: other.id) }
            }
        }
        .disabled(!canRemove)
        if lines == 0 {
            Button("Remove Speaker", role: .destructive) { remove(reassigningTo: nil) }
                .disabled(!canRemove)
        }
    }

    /// Less prominent actions under the divider in the popover. An empty speaker (e.g. one just
    /// added with +) can simply be removed; a speaker with lines is merged into someone else, so
    /// no lines are ever lost.
    @ViewBuilder
    private var removeControl: some View {
        if lines == 0 {
            Button("Remove Speaker", role: .destructive) { remove(reassigningTo: nil) }
                .buttonStyle(.link)
                .help("This speaker has no lines")
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Menu {
                    ForEach(others) { other in
                        Button(other.name) { remove(reassigningTo: other.id) }
                    }
                } label: {
                    Text("Merge into another speaker")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Text("Moves \(lines) line\(lines == 1 ? "" : "s") to the speaker you choose. Use it when one person was split in two.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func remove(reassigningTo target: String?) {
        editing = false
        store.update(transcript.id) { _ = $0.removeSpeaker(speakerStat.speaker.id, reassigningTo: target) }
    }

    private func commit() {
        // Renaming also teaches kiku this voice (if the speaker has a voiceprint).
        store.nameSpeaker(transcript.id, speaker: speakerStat.speaker.id, as: draft)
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
                        onPlay: { player.jump(to: u.start) }
                    )
                    .contextMenu {
                        Button("Play From Here") { player.jump(to: u.start) }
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
                    Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(speaker?.name ?? utterance.speakerKey)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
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


/// Header control showing the session type in effect, with the folder default noted.
struct SessionTypeMenu: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    let effective: SessionType

    private var folder: Folder? { transcript.folderID.flatMap { store.folder($0) } }

    var body: some View {
        Menu {
            ForEach(SessionType.allCases) { type in
                Button {
                    store.update(transcript.id) { $0.sessionType = type }
                } label: {
                    if transcript.sessionType == type { Label(type.label, systemImage: "checkmark") } else { Text(type.label) }
                }
            }
            Divider()
            Button {
                store.update(transcript.id) { $0.sessionType = nil }
            } label: {
                let inherited = folder?.sessionType ?? .general
                let text = folder != nil ? "Use Folder Default (\(inherited.label))" : "Use Default (General)"
                if transcript.sessionType == nil { Label(text, systemImage: "checkmark") } else { Text(text) }
            }
        } label: {
            Label(effective.label, systemImage: "rectangle.3.group.bubble")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Session type: decides who gets coached in Insights and which benchmarks apply")
        .accessibilityLabel("Session type, \(effective.label)")
    }
}
