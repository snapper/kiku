import AppKit
import SwiftUI
import KikuCore

enum ChatScope: Equatable {
    case transcript(UUID)
    case folder(UUID)
    case library
}

struct ChatView: View {
    @EnvironmentObject private var store: TranscriptStore
    @ObservedObject private var preparer = ChatPreparer.shared
    let scope: ChatScope

    @State private var draft = ""
    @State private var isThinking = false
    @State private var status = ""
    /// The answer so far, while it's being written.
    @State private var partial = ""
    @State private var availability = ChatEngine.availability
    @FocusState private var inputFocused: Bool

    private var messages: [ChatMessage] {
        switch scope {
        case .library: return store.libraryChat
        case .folder(let id): return store.folder(id)?.chat ?? []
        case .transcript(let id): return store.transcript(id)?.chat ?? []
        }
    }

    private var scopeTranscripts: [Transcript] {
        switch scope {
        case .library: return store.transcripts
        case .folder(let id): return store.transcripts(inFolder: id)
        case .transcript(let id): return store.transcript(id).map { [$0] } ?? []
        }
    }

    private var suggestions: [String] {
        switch scope {
        case .library, .folder:
            return ["What did we decide across these meetings?", "Which recording talks about the budget?", "List every action item and who owns it"]
        case .transcript:
            return ["Summarize this conversation", "What are the action items and who owns them?", "What were the main disagreements?"]
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty { emptyState }
                        ForEach(messages) { m in
                            MessageBubble(message: m).id(m.id)
                        }
                        if isThinking {
                            if partial.isEmpty {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text(status.isEmpty ? "Thinking…" : status)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .id("thinking")
                                .accessibilityElement(children: .combine)
                            } else {
                                // The answer appears as it's written.
                                MessageBubble(message: ChatMessage(role: .assistant, text: partial))
                                    .id("thinking")
                                    .accessibilityHidden(true)  // announced once complete
                            }
                        }
                    }
                    .padding(14)
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last?.id {
                        withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
                .onChange(of: isThinking) { _, thinking in
                    if thinking { withAnimation { proxy.scrollTo("thinking", anchor: .bottom) } }
                }
                .onChange(of: partial.count / 80) { _, _ in
                    if isThinking { proxy.scrollTo("thinking", anchor: .bottom) }
                }
            }

            Divider()
            inputBar
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { availability = ChatEngine.availability }
    }

    // MARK: - Pieces

    private var header: some View {
        HStack {
            Label(headerTitle, systemImage: "bubble.left.and.text.bubble.right")
                .font(.headline)
            Spacer()
            if case .transcript(let id) = scope, preparer.preparing == id {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(preparer.progress.isEmpty ? "Getting ready…" : "Getting ready: \(preparer.progress)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help("kiku is reading this recording in the background so summaries and other broad questions are quick. You can ask questions now; it pauses while you chat.")
            }
            if !messages.isEmpty {
                Button("Clear") { clear() }
                    .buttonStyle(.borderless)
                    .disabled(isThinking)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .unavailable(let why) = availability {
                Label(why, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if scopeTranscripts.isEmpty {
                Text("Transcribe a recording first, then ask questions about it here.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Ask anything about \(scopeDescription). Answers are generated on-device by Apple Intelligence and cite timestamps.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(suggestions, id: \.self) { s in
                    Button { send(s) } label: {
                        Text(s).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a question…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($inputFocused)
                .accessibilityLabel("Question")
                .onSubmit { send(draft) }
                .disabled(!canChat)
            Button {
                send(draft)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .accessibilityLabel("Send question")
            .buttonStyle(.borderless)
            .disabled(!canChat || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isThinking)
        }
        .padding(12)
    }

    private var headerTitle: String {
        switch scope {
        case .library: return "Ask all recordings"
        case .folder(let id): return "Ask “\(store.folder(id)?.name ?? "folder")”"
        case .transcript: return "Ask this recording"
        }
    }

    private var scopeDescription: String {
        switch scope {
        case .library: return "all \(scopeTranscripts.count) recordings"
        case .folder: return "the \(scopeTranscripts.count) recording\(scopeTranscripts.count == 1 ? "" : "s") in this folder"
        case .transcript: return "this conversation"
        }
    }

    private var canChat: Bool {
        availability == .available && !scopeTranscripts.isEmpty
    }

    // MARK: - Actions

    private func send(_ raw: String) {
        let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isThinking, canChat else { return }

        let history = messages
        draft = ""
        append(ChatMessage(role: .user, text: question))
        isThinking = true
        status = ""
        partial = ""
        ChatPreparer.shared.chatStarted()

        let engine = ChatEngine(transcripts: scopeTranscripts) { s in status = s }
        Task { @MainActor in
            let reply: String
            do {
                reply = try await engine.answer(question: question, history: history) { text in partial = text }
            } catch {
                reply = "⚠️ \(error.localizedDescription)"
            }
            ChatPreparer.shared.chatFinished()
            partial = ""
            append(ChatMessage(role: .assistant, text: reply))
            AccessibilityNotification.Announcement("Answer ready").post()

            // Persist any section notes / summaries computed for this answer so the next
            // broad question is instant.
            for t in engine.transcripts {
                guard let current = store.transcript(t.id),
                      current.sectionNotes != t.sectionNotes || current.summary != t.summary
                else { continue }
                store.update(t.id) {
                    $0.sectionNotes = t.sectionNotes
                    $0.summary = t.summary
                    $0.summaryVersion = t.summaryVersion
                }
                ChatPreparer.shared.enqueue(t.id, store: store)
            }
            isThinking = false
            inputFocused = true
        }
    }

    private func append(_ message: ChatMessage) {
        switch scope {
        case .library: store.libraryChat.append(message)
        case .folder(let id): store.updateFolder(id) { $0.chat.append(message) }
        case .transcript(let id): store.update(id) { $0.chat.append(message) }
        }
    }

    private func clear() {
        switch scope {
        case .library: store.libraryChat = []
        case .folder(let id): store.updateFolder(id) { $0.chat = [] }
        case .transcript(let id): store.update(id) { $0.chat = [] }
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            Text(rendered)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    message.role == .user ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .fixedSize(horizontal: false, vertical: true)
            if message.role == .assistant { Spacer(minLength: 40) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.role == .user ? "You asked" : "Answer")
        .accessibilityValue(message.text)
    }

    private var rendered: AttributedString {
        (try? AttributedString(
            markdown: message.text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(message.text)
    }
}
