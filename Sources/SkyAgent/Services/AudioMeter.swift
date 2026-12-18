import AVFoundation
import Foundation

/// Thread-safe holder so the audio tap can always read the latest buffer
/// consumer, even when it is attached after the engine started.
private final class AudioBufferRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((AVAudioPCMBuffer) -> Void)?

    func set(_ newHandler: ((AVAudioPCMBuffer) -> Void)?) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    func emit(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = handler
        lock.unlock()
        current?(buffer)
    }
}

/// Measures microphone speech envelope for the Blossom voice orb.
/// Mirrors SkyAgent's MicrophoneMeter / SpeechEnvelope attack + release behavior.
@MainActor
final class AudioMeter: ObservableObject {
    @Published private(set) var level: Double = 0
    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var lastError: String?

    private let engine = AVAudioEngine()
    private var running = false
    private var smoothedLevel: Double = 0
    private let bufferRelay = AudioBufferRelay()

    /// Optional consumer for raw microphone buffers (continuous speech
    /// recognition). Invoked on the audio tap thread.
    var bufferHandler: ((AVAudioPCMBuffer) -> Void)? {
        didSet { bufferRelay.set(bufferHandler) }
    }

    func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "SkyAgent.AudioMeter", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No microphone input is available."
            ])
        }

        input.removeTap(onBus: 0)
        let relay = bufferRelay
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            relay.emit(buffer)
            let measured = Self.speechLevel(from: buffer)
            DispatchQueue.main.async {
                self?.consume(measured)
            }
        }

        engine.prepare()
        try engine.start()
        running = true
        lastError = nil
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        smoothedLevel = 0
        level = 0
        isSpeaking = false
    }

    private func consume(_ measured: Double) {
        // Attack is fast, release is softer, matching Blossom's meter timing.
        let alpha = measured > smoothedLevel ? 0.55 : 0.16
        smoothedLevel += (measured - smoothedLevel) * alpha
        level = smoothedLevel
        isSpeaking = smoothedLevel > 0.17
    }

    nonisolated private static func speechLevel(from buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }

        var sum: Float = 0
        for i in 0..<count {
            let sample = channel[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        let db = 20 * log10(max(rms, 0.0000001))
        // Map roughly -52 dB … -12 dB into 0 … 1.
        return Double(max(0, min(1, (db + 52) / 40)))
    }
}
