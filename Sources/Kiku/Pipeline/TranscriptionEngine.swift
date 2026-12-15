import CoreML
import FluidAudio
import Foundation
import KikuCore

enum ASRModelChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Parakeet Ultra: most accurate model available; 25 European languages, auto-detected.
    case multilingual
    /// Phonon-2: fastest; English only; slightly less accurate (macOS 15+).
    /// (Raw value changed from the old "english"/Parakeet v2 option, which wasn't more accurate;
    /// a stored "english" no longer parses, so @AppStorage falls back to `.multilingual`.)
    case fastEnglish

    var id: String { rawValue }

    var label: String {
        switch self {
        case .multilingual: return "Most accurate: Parakeet Ultra (25 languages)"
        case .fastEnglish: return "Fastest: Phonon-2 (English only)"
        }
    }

    var detail: String {
        switch self {
        case .multilingual:
            return "Best accuracy on English and all 25 supported European languages. ~630 MB download."
        case .fastEnglish:
            return "A little faster than Ultra but less accurate, especially on long recordings (about 17% vs 13.5% word error on a 1-hour earnings-call test). ~360 MB download. Requires macOS 15."
        }
    }

    var version: AsrModelVersion {
        switch self {
        case .multilingual: return .ultra
        case .fastEnglish: return .phonon2
        }
    }

    var modelName: String {
        switch self {
        case .multilingual: return "Parakeet Ultra"
        case .fastEnglish: return "Phonon-2"
        }
    }

    var isSupported: Bool {
        switch self {
        case .multilingual: return true
        case .fastEnglish: return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15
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
    case applyingVocabulary
    case identifyingSpeakers(Double?)
    case aligning

    var label: String {
        switch self {
        case .preparingModels(let what, _): return what
        case .decodingAudio: return "Decoding audio…"
        case .transcribing: return "Transcribing…"
        case .applyingVocabulary: return "Applying custom vocabulary…"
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
    private var ctcModels: CtcModels?

    typealias ProgressSink = @Sendable (PipelineStage) -> Void

    func transcribe(
        url: URL,
        model requested: ASRModelChoice,
        diarization: DiarizationOptions,
        vocabulary: [VocabularyTerm] = [],
        progress: @escaping ProgressSink
    ) async throws -> Transcript {
        // 1. Models
        let model = requested.isSupported ? requested : .multilingual
        let started = Date()
        AppLog.info("transcribe", "start (\(url.pathExtension), model \(model.modelName), vocabulary \(vocabulary.count) terms)")
        let asr = try await AppLog.timed("transcribe", "load speech model") { try await asrManager(for: model, progress: progress) }

        progress(.preparingModels("Loading speaker models…", nil))
        var config = OfflineDiarizerConfig(
            clusteringThreshold: diarization.clusteringThreshold,
            exclusiveSegments: true  // one speaker at a time keeps word assignment unambiguous
        )
        if let n = diarization.exactSpeakerCount, n > 0 {
            config = config.withSpeakers(exactly: n)
        }
        // Per-chunk embeddings let us build a clean voiceprint per speaker (voice signatures).
        config.exposeChunkEmbeddings = true
        let diarizer = OfflineDiarizerManager(config: config)
        // macOS 14 has an Apple BNNS bug that can crash Core ML on the CPU path (fixed in 15).
        // Allowing GPU routing (.all) is the mitigation FluidAudio's issue #878 reports.
        var mlConfig: MLModelConfiguration?
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 14 {
            let c = MLModelConfiguration()
            c.computeUnits = .all
            mlConfig = c
        } else if UserDefaults.standard.object(forKey: "keepSpeakerSeparationOffGPU") as? Bool ?? true {
            // Streaming-safe: CPU and Neural Engine only, leaving the GPU to live video apps
            // (speech recognition already runs there). FluidAudio tests this routing on macOS 15+.
            let c = MLModelConfiguration()
            c.computeUnits = .cpuAndNeuralEngine
            mlConfig = c
        }
        try await AppLog.timed("transcribe", "load speaker models") { try await diarizer.prepareModels(configuration: mlConfig) }
        try Task.checkCancellation()

        // 2. Audio
        progress(.decodingAudio)
        let samples = try await AppLog.timed("transcribe", "decode audio") { try await AudioLoader.loadSamples(from: url) }
        let duration = Double(samples.count) / AudioLoader.sampleRate
        try Task.checkCancellation()

        // 3. Speech recognition with token timings
        progress(.transcribing(nil))
        AppLog.info("transcribe", "audio length \(TimeFormat.duration(Double(samples.count) / AudioLoader.sampleRate))")
        let asrResult = try await AppLog.timed("transcribe", "speech recognition") { try await runASR(asr, samples: samples, progress: progress) }
        var words = buildWordTimings(from: asrResult.tokenTimings ?? []).map {
            Word(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        try Task.checkCancellation()

        // 3b. Custom vocabulary: rescore against CTC acoustic evidence, then map the corrected
        // text back onto word timings. Never fatal: on any failure we keep the raw transcript.
        var corrections: [String] = []
        if !vocabulary.isEmpty, !words.isEmpty {
            progress(.applyingVocabulary)
            if let (fixed, applied) = await applyVocabulary(
                vocabulary, result: asrResult, samples: samples, words: words, progress: progress)
            {
                words = fixed
                corrections = applied
            }
            try Task.checkCancellation()
        }

        // 4. Speaker diarization
        progress(.identifyingSpeakers(nil))
        let diarStarted = Date()
        let diarResult = try await diarizer.process(audio: samples) { done, total in
            progress(.identifyingSpeakers(total > 0 ? Double(done) / Double(total) : nil))
        }
        AppLog.info("transcribe", "speaker identification: \(AppLog.seconds(since: diarStarted)), \(diarResult.segments.count) segments")
        let spans = diarResult.segments.map {
            SpeakerSpan(
                speaker: $0.speakerId,
                start: Double($0.startTimeSeconds),
                end: Double($0.endTimeSeconds))
        }
        try Task.checkCancellation()

        // 5. Merge
        progress(.aligning)
        let aligned = SpeakerAligner.alignWithMapping(words: words, spans: spans)
        var speakers = aligned.speakers
        var utterances = aligned.utterances

        // Voiceprints from clean speech only (no crosstalk, no short turns); speakers without
        // enough consistent speech get none and simply won't be recognised by voice.
        let voiceprints = SpeakerUtilities.cleanEmbeddingsBySpeaker(diarResult)
        for (raw, key) in aligned.keyForRaw {
            if let v = voiceprints[raw], let i = speakers.firstIndex(where: { $0.id == key }) {
                speakers[i].voiceprint = v
            }
        }

        // Fallback: ASR produced text but no timings (shouldn't happen with Parakeet).
        if utterances.isEmpty, !asrResult.text.isEmpty {
            speakers = [Speaker(id: "spk1", name: "Speaker 1", colorIndex: 0)]
            utterances = [
                Utterance(speakerKey: "spk1", start: 0, end: duration, text: asrResult.text, words: [])
            ]
        }

        let fileDates = RecordingDate.fileDates(url)
        var transcript = Transcript(
            title: url.deletingPathExtension().lastPathComponent,
            sourcePath: url.path,
            createdAt: Date(),
            duration: duration,
            modelName: model.modelName,
            speakers: speakers,
            utterances: utterances,
            vocabularyCorrections: vocabulary.isEmpty ? nil : corrections
        )
        AppLog.info("transcribe", "done: \(speakers.count) speakers, \(utterances.count) lines, \(voiceprints.count) voiceprints, total \(AppLog.seconds(since: started))")
        transcript.recordedAt = RecordingDate.guess(
            fileName: url.lastPathComponent, created: fileDates.created, modified: fileDates.modified)
        return transcript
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

    private func applyVocabulary(
        _ terms: [VocabularyTerm], result: ASRResult, samples: [Float], words: [Word],
        progress: @escaping ProgressSink
    ) async -> ([Word], [String])? {
        do {
            if ctcModels == nil {
                progress(.preparingModels("Downloading vocabulary model (first use, ~100 MB)…", nil))
                ctcModels = try await CtcModels.downloadAndLoad(variant: .ctc110m)
                progress(.applyingVocabulary)
            }
            guard let ctcModels else { return nil }
            let context = CustomVocabularyContext(
                terms: terms.map {
                    CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases)
                })
            let session = try await VocabularyBoostingSession(vocabulary: context, ctcModels: ctcModels)
            guard
                let output = await session.rescore(
                    text: result.text, tokenTimings: result.tokenTimings ?? [], audioSamples: samples),
                output.wasModified
            else { return (words, []) }

            let applied = output.replacements
                .filter { $0.shouldReplace }
                .compactMap { r in r.replacementWord.map { "\(r.originalWord) → \($0)" } }
            return (WordRealigner.realign(words: words, correctedText: output.text), applied)
        } catch {
            NSLog("kiku: vocabulary boosting skipped: \(error)")
            return nil
        }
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
