import Foundation
import KikuCore

/// Gets long recordings ready for chat in the background: writes the section notes (and a
/// condensed summary) that broad questions like "summarise this" need, so the first one is quick.
///
/// Runs one recording at a time, and waits whenever a chat is answering so it never slows you down.
@MainActor
final class ChatPreparer: ObservableObject {
    static let shared = ChatPreparer()

    /// Settings key; on unless turned off.
    static let enabledKey = "prepareChatNotes"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// The recording being prepared, and how far along ("part 3 of 10").
    @Published private(set) var preparing: UUID?
    @Published private(set) var progress = ""

    private var queue: [UUID] = []
    private var worker: Task<Void, Never>?
    private weak var store: TranscriptStore?
    /// Chats currently answering. Preparation pauses while this is above zero.
    private var busyChats = 0

    /// Whether kiku is using Apple's model right now (so its own GPU use isn't mistaken for
    /// someone else's by streaming-safe mode).
    var isUsingModel: Bool { preparing != nil || busyChats > 0 }

    func chatStarted() { busyChats += 1 }
    func chatFinished() { busyChats = max(0, busyChats - 1) }

    /// Queue a recording (newest requests go first). Does nothing if it's short or already ready.
    func enqueue(_ id: UUID, store: TranscriptStore) {
        guard Self.enabled, ChatEngine.availability == .available else { return }
        guard let t = store.transcript(id), ChatEngine.needsPreparation(t) else { return }
        self.store = store
        queue.removeAll { $0 == id }
        if preparing != id { queue.insert(id, at: 0) }
        guard worker == nil else { return }
        worker = Task(priority: .background) { [weak self] in
            await self?.run()
            self?.worker = nil
        }
    }

    private func run() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard Self.enabled, let store, let t = store.transcript(id), ChatEngine.needsPreparation(t) else { continue }

            preparing = id
            progress = ""
            let started = Date()
            let engine = ChatEngine(transcripts: [t]) { [weak self] s in
                // "Reading “Title” — part 3 of 10…" → "part 3 of 10"
                if let r = s.range(of: "part ") { self?.progress = String(s[r.lowerBound...]).replacingOccurrences(of: "…", with: "") }
            }
            do {
                try await engine.prepare { [weak self] in
                    // Pause while you're chatting; stop if the recording changed or is gone, or if
                    // a chat already wrote the notes meanwhile.
                    while (self?.busyChats ?? 0) > 0 { try await Task.sleep(for: .milliseconds(400)) }
                    // Streaming-safe mode: wait while you're live.
                    if LiveActivityMonitor.shared.shouldHold {
                        self?.progress = "paused while you're live"
                        while LiveActivityMonitor.shared.shouldHold { try await Task.sleep(for: .seconds(3)) }
                        self?.progress = ""
                    }
                    guard let self, ChatPreparer.enabled, let current = self.store?.transcript(id),
                          current.utterances == t.utterances, current.speakers.map(\.name) == t.speakers.map(\.name),
                          ChatEngine.needsPreparation(current)
                    else { throw CancellationError() }
                }
                if let done = engine.transcripts.first, let current = store.transcript(id),
                   current.utterances == t.utterances, current.speakers.map(\.name) == t.speakers.map(\.name) {
                    store.update(id) {
                        $0.sectionNotes = done.sectionNotes
                        if done.summary != nil {
                            $0.summary = done.summary
                            $0.summaryVersion = done.summaryVersion
                        }
                    }
                    AppLog.info("chat", "prepared “\(t.title)” for chat in \(AppLog.seconds(since: started))")
                }
            } catch is CancellationError {
                AppLog.info("chat", "stopped preparing “\(t.title)” (changed, removed or already done)")
            } catch {
                AppLog.warn("chat", "couldn't prepare “\(t.title)” for chat: \(error.localizedDescription)")
            }
            preparing = nil
            progress = ""
        }
    }
}
