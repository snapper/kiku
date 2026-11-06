import AVFoundation
import CoreMedia
import FluidAudio
import SpeakerScribeCore

enum AudioLoaderError: LocalizedError {
    case noAudioTrack
    case readerFailed(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: return "The file doesn't contain an audio track."
        case .readerFailed(let msg): return "Couldn't decode audio: \(msg)"
        case .empty: return "The file contains no audio samples."
        }
    }
}

/// Decodes any AVFoundation-readable audio or video file to 16 kHz mono Float32,
/// the format both the ASR and diarization models expect.
enum AudioLoader {
    static let sampleRate: Double = 16_000

    static func loadSamples(from url: URL) async throws -> [Float] {
        // FluidAudio's converter handles WAV/MP3/M4A/FLAC/AIFF/CAF robustly.
        if let samples = try? AudioConverter().resampleAudioFile(url), !samples.isEmpty {
            return samples
        }
        // Fallback for containers AVAudioFile can't open (e.g. .mov/.mp4 video files).
        let samples = try await decodeWithAssetReader(url)
        guard !samples.isEmpty else { throw AudioLoaderError.empty }
        return samples
    }

    private static func decodeWithAssetReader(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw AudioLoaderError.noAudioTrack }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        // The mix output downmixes all audio tracks and resamples for us.
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioLoaderError.readerFailed("unsupported output") }
        reader.add(output)

        guard reader.startReading() else {
            throw AudioLoaderError.readerFailed(reader.error?.localizedDescription ?? "unknown error")
        }

        var samples: [Float] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let floatCount = byteCount / MemoryLayout<Float>.size
            guard floatCount > 0 else { continue }
            var chunk = [Float](repeating: 0, count: floatCount)
            let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: floatCount * MemoryLayout<Float>.size,
                    destination: raw.baseAddress!)
            }
            if status == kCMBlockBufferNoErr { samples.append(contentsOf: chunk) }
        }

        if reader.status == .failed {
            throw AudioLoaderError.readerFailed(reader.error?.localizedDescription ?? "unknown error")
        }
        return samples
    }
}
