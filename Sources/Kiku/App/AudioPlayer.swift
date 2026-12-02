import AVFoundation
import Combine
import KikuCore

/// Plays the source recording so you can click any utterance to hear it.
@MainActor
final class AudioPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isAvailable = false

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var loadedURL: URL?

    func load(_ url: URL) {
        guard url != loadedURL else { return }
        stop()
        loadedURL = url
        isAvailable = FileManager.default.fileExists(atPath: url.path)
        guard isAvailable else { return }

        // Precise timing: without it, AVFoundation estimates seek positions in compressed audio
        // (notably VBR MP3), so jumping to a transcript line lands early or late, and the error
        // grows the further into the file you go.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                self.isPlaying = (self.player?.rate ?? 0) != 0
            }
        }
        self.player = player
    }

    func togglePlay() {
        guard let player else { return }
        if player.rate == 0 { player.play() } else { player.pause() }
        isPlaying = player.rate != 0
    }

    func play(from seconds: Double) {
        guard let player else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        isPlaying = true
    }

    /// Seconds of audio played before a jump target, so the first word isn't clipped
    /// (word timings mark where a word starts, so starting exactly there often cuts its onset).
    static let leadIn: Double = 0.3

    /// Jump to a moment in the transcript (a line, coaching point or topic) with a short lead-in.
    func jump(to seconds: Double) {
        play(from: max(0, seconds - Self.leadIn))
    }

    func skip(_ delta: Double) {
        play(from: max(0, currentTime + delta))
    }

    func stop() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        player?.pause()
        player = nil
        timeObserver = nil
        loadedURL = nil
        isPlaying = false
        currentTime = 0
    }
}
