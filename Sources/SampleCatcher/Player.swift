import AVFoundation
import Observation

/// Plays one sample at a time.
@MainActor @Observable
final class Player {
    /// The one that is playing.
    private(set) var sample: UUID?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var end: Task<Void, Never>?

    /// 0…1
    var progress: Double {
        guard let player, player.duration > 0 else { return 0 }
        return player.currentTime / player.duration
    }

    func toggle(_ id: UUID, _ url: URL) {
        let wasPlaying = sample == id
        stop()
        guard !wasPlaying, let player = try? AVAudioPlayer(contentsOf: url), player.play() else { return }
        self.player = player
        sample = id
        end = Task { [weak self] in
            try? await Task.sleep(for: .seconds(player.duration))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        end?.cancel()
        player?.stop()
        player = nil
        sample = nil
    }
}
