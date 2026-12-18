import AVFoundation
import Foundation

/// Plays SkyAgent's bundled voice toggle cues (start.caf / end.caf).
@MainActor
final class VoiceCuePlayer {
    private var current: AVAudioPlayer?

    func playStart() {
        play(name: "start")
    }

    func playEnd() {
        play(name: "end")
    }

    private func play(name: String) {
        guard let url = SkyResources.url(name, "caf", subdirectory: "VoiceSounds") else {
            return
        }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.volume = 0.9
            current?.stop()
            current = player
            player.play()
        } catch {
            // A missing or unreadable cue must never block voice control.
        }
    }
}
