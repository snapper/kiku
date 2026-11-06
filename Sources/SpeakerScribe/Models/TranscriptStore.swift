import Foundation

/// Persists transcripts as JSON files in ~/Library/Application Support/SpeakerScribe.
@MainActor
final class TranscriptStore: ObservableObject {
    @Published private(set) var transcripts: [Transcript] = []
    @Published var libraryChat: [ChatMessage] = [] {
        didSet { saveLibraryChat() }
    }

    private let directory: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("SpeakerScribe/Transcripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    func transcript(_ id: UUID) -> Transcript? {
        transcripts.first { $0.id == id }
    }

    func upsert(_ transcript: Transcript) {
        if let i = transcripts.firstIndex(where: { $0.id == transcript.id }) {
            transcripts[i] = transcript
        } else {
            transcripts.insert(transcript, at: 0)
        }
        save(transcript)
    }

    func update(_ id: UUID, _ change: (inout Transcript) -> Void) {
        guard var t = transcript(id) else { return }
        change(&t)
        upsert(t)
    }

    func delete(_ id: UUID) {
        transcripts.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: fileURL(id))
    }

    // MARK: - Disk

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private var libraryChatURL: URL {
        directory.deletingLastPathComponent().appendingPathComponent("library-chat.json")
    }

    private func save(_ t: Transcript) {
        do {
            try encoder.encode(t).write(to: fileURL(t.id), options: .atomic)
        } catch {
            NSLog("SpeakerScribe: failed to save transcript: \(error)")
        }
    }

    private func saveLibraryChat() {
        try? encoder.encode(libraryChat).write(to: libraryChatURL, options: .atomic)
    }

    private func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        transcripts = files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Transcript.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
        if let data = try? Data(contentsOf: libraryChatURL),
           let chat = try? decoder.decode([ChatMessage].self, from: data) {
            libraryChat = chat
        }
    }
}
