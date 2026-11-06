import CoreML
import FluidAudio
import Foundation
import SpeakerScribeCore

enum ASRModelChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Parakeet Ultra: 25 European languages, auto language detection.
    case multilingual
    /// Parakeet TDT v2: English only, best recall on English.
    case english

    var id: String { rawValue }

    var label: String {
        switch self {
        case .multilingual: return "Multilingual (25 languages)"
        case .english: return "English only (higher accuracy)"
        }
    }

    var version: AsrModelVersion {
        switch self {
        case .multilingual: return .ultra
        case .english: return .v2
        }
    }

    var modelName: String {
        switch self {
        case .multilingual: return "Parakeet Ultra"
        case .english: return "Parakeet TDT v2"
        }
    }
}

struct DiarizationOptions: Sendable, Equatable {
    /// nil = detect automatically.
    var exactSpeakerCount: Int?
    /// Clustering distance threshold in [0, 2]. Higher merges more aggressively => fewer speakers.
    var clusteringThreshold: Double = 0.6
}

enum PipelineStage: Equatable, Sendable {
    case preparingModels(String, Double?)
    case decodingAudio
    case transcribing(Double?)
    case identifyingSpeakers(Double?)
    case aligning

    var label: String {
        switch self {
        case .preparingModels(let what, _): return what
        case .decodingAudio: return "Decoding audio…"
        case .transcribing: return "Transcribing…"
        case .identifyingSpeakers: return "Identifying speakers…"
        case .aligning: return "Matching words to speakers…"
        }
    }

    var fraction: Double? {
        switch self {
        case .preparingModels(_, let f), .transcribing(let f), .identifyingSpeakers(let f): return f
        default: return nil
        }
    }
}

/// Runs the full on-device pipeline: decode -> ASR (word timings) -> diarization -> alignment.
///
/// Models are downloaded from Hugging Face on first use (~0.5 GB ASR, ~30 MB diarization),
/// cached in ~/Library/Application Support/FluidAudio, and run on the Neural Engine afterwards.
/// Audio never leaves the machine.
final class TranscriptionEngine: @unchecked Sendable {
    private var asr: AsrManager?
    private var loadedChoice: ASRModelChoice?

    typealias ProgressSink = @Sendable (PipelineStage) -> Void

    func transcribe(
        url: URL,
        model: ASRModelChoice,
        diarization: DiarizationOptions,
        progress: @escaping ProgressSink
    ) async throws -> Transcript {
        // 1. Models
        let asr = try await asrManager(for: model, progress: progress)

        progress(.preparingModels("Loading speaker models…", nil))
        var config = OfflineDiarizerConfig(
            clusteringThreshold: diarization.clusteringThreshold,
            exclusiveSegments: true  // one speaker at a time keeps word assignment unambiguous
        )
        if let n = diarization.exactSpeakerCount, n > 0 {
            config = config.withSpeakers(exactly: n)
        }
        let diarizer = OfflineDiarizerManager(config: config)
        // macOS 14 has an Apple BNNS bug that can crash Core ML on the CPU path (fixed in 15).
        // Allowing GPU routing (.all) is the mitigation FluidAudio's issue #878 reports.
        var mlConfig: MLModelConfiguration?
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 14 {
            let c = MLModelConfiguration()
            c.computeUnits = .all
            mlConfig = c
        }
        try await diarizer.prepareModels(configuration: mlConfig)
        try Task.checkCancellation()

        // 2. Audio
        progress(.decodingAudio)
        let samples = try await AudioLoader.loadSamples(from: url)
        let duration = Double(samples.count) / AudioLoader.sampleRate
        try Task.checkCancellation()

        // 3. Speech recognition with token timings
        progress(.transcribing(nil))
        let asrResult = try await runASR(asr, samples: samples, progress: progress)
        let words = buildWordTimings(from: asrResult.tokenTimings ?? []).map {
            Word(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        try Task.checkCancellation()

        // 4. Speaker diarization
        progress(.identifyingSpeakers(nil))
        let diarResult = try await diarizer.process(audio: samples) { done, total in
            progress(.identifyingSpeakers(total > 0 ? Double(done) / Double(total) : nil))
        }
        let spans = diarResult.segments.map {
            SpeakerSpan(
                speaker: $0.speakerId,
                start: Double($0.startTimeSeconds),
                end: Double($0.endTimeSeconds))
        }
        try Task.checkCancellation()

        // 5. Merge
        progress(.aligning)
        var (speakers, utterances) = SpeakerAligner.align(words: words, spans: spans)

        // Fallback: ASR produced text but no timings (shouldn't happen with Parakeet).
        if utterances.isEmpty, !asrResult.text.isEmpty {
            speakers = [Speaker(id: "spk1", name: "Speaker 1", colorIndex: 0)]
            utterances = [
                Utterance(speakerKey: "spk1", start: 0, end: duration, text: asrResult.text, words: [])
            ]
        }

        return Transcript(
            title: url.deletingPathExtension().lastPathComponent,
            sourcePath: url.path,
            createdAt: Date(),
            duration: duration,
            modelName: model.modelName,
            speakers: speakers,
            utterances: utterances
        )
    }

    // MARK: - Private

    private func asrManager(for choice: ASRModelChoice, progress: @escaping ProgressSink) async throws
        -> AsrManager
    {
        if let asr, loadedChoice == choice { return asr }

        progress(.preparingModels("Preparing \(choice.modelName) (first run downloads the model)…", nil))
        let models = try await AsrModels.downloadAndLoad(version: choice.version) { p in
            progress(.preparingModels("Downloading \(choice.modelName)…", p.fractionCompleted))
        }
        let manager = AsrManager()
        try await manager.loadModels(models)
        self.asr = manager
        self.loadedChoice = choice
        return manager
    }

    private func runASR(_ asr: AsrManager, samples: [Float], progress: @escaping ProgressSink)
        async throws -> ASRResult
    {
        // AsrManager only emits progress for audio longer than one model window (~15 s).
        var progressTask: Task<Void, Never>?
        if samples.count > ASRConstants.maxModelSamples {
            let stream = await asr.transcriptionProgressStream
            progressTask = Task {
                do {
                    for try await fraction in stream { progress(.transcribing(fraction)) }
                } catch {}
            }
        }
        defer { progressTask?.cancel() }

        var decoderState = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        return try await asr.transcribe(samples, decoderState: &decoderState)
    }
}
