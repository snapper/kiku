import AVFoundation
import Combine
import SpeakerScribeCore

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

        let player = AVPlayer(url: url)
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
