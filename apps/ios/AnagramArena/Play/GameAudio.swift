import AVFAudio
import Foundation
import OSLog

nonisolated enum SoundCue: Hashable, Sendable {
    case select, putBack, shuffle, score(Int), duplicate, invalid, warning, finish

    static let sampleRate = 48_000
    static let all: [Self] = [.select, .putBack, .shuffle, .duplicate, .invalid, .warning, .finish]
        + (3...8).map(Self.score)

    init(_ event: Round.Event) {
        switch event {
        case .selected: self = .select
        case .returned, .cleared: self = .putBack
        case .shuffled: self = .shuffle
        case .submitted(let submission):
            switch submission.verdict {
            case .scored: self = .score(submission.displayWord.count)
            case .duplicate: self = .duplicate
            case .invalid: self = .invalid
            }
        }
    }

    // Original pitched percussion. Times are in milliseconds, pitches in Hz.
    private typealias Note = (start: Int, pitch: Double, length: Int, gain: Double)

    private var notes: [Note] {
        switch self {
        case .select:
            return [(0, 880, 38, 0.14), (0, 490, 46, 0.09)]
        case .putBack:
            return [(0, 660, 42, 0.14), (0, 370, 50, 0.09)]
        case .shuffle:
            return [(0, 523, 46, 0.12), (32, 659, 45, 0.13), (66, 880, 50, 0.12), (98, 784, 56, 0.1)]
        case .score(let length):
            let pitch = [392, 440, 523.25, 587.33, 659.25, 784][length - 3]
            return [(0, pitch, 172, 0.19), (38, pitch * 1.5, 204, 0.14), (58, pitch * 2, 148, 0.04)]
        case .duplicate:
            return [(0, 382, 48, 0.14), (67, 340, 54, 0.12)]
        case .invalid:
            return [(0, 196, 164, 0.16), (0, 392, 128, 0.05)]
        case .warning:
            return [(0, 988, 86, 0.075)]
        case .finish:
            return [(0, 523.25, 240, 0.14), (65, 659.25, 212, 0.14),
                    (130, 784, 238, 0.13), (188, 1046.5, 300, 0.13)]
        }
    }

    func samples() -> [Float] {
        let notes = self.notes
        let framesPerMS = Self.sampleRate / 1_000
        let duration = notes.map { $0.start + $0.length }.max() ?? 0
        var samples = [Float](repeating: 0, count: duration * framesPerMS)
        for note in notes {
            let count = note.length * framesPerMS
            let attack = Double(min(3 * framesPerMS, count / 16))
            for i in 0..<count {
                let phase = Double(i) * 2 * .pi * note.pitch / Double(Self.sampleRate)
                let decay = exp(-5.2 * Double(i) / Double(count))
                let envelope = min(1, Double(i) / attack, Double(count - i - 1) / attack) * decay
                let sample = sin(phase) + 0.20 * decay * sin(phase * 2.01)
                samples[note.start * framesPerMS + i] += Float(note.gain * envelope * sample)
            }
        }
        return samples
    }
}

/// Rendering and audio-session changes never occupy the input thread.
actor GameAudio {
    static let shared = GameAudio()
    private lazy var engine = AVAudioEngine()
    private var buffers: [SoundCue: AVAudioPCMBuffer] = [:]
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoice = 0
    private var enabled = false

    func setActive(_ active: Bool) {
        enabled = active
        if active {
            do {
                try startEngine()
            } catch {
                Logger().error("Game audio unavailable: \(error.localizedDescription)")
            }
        } else if !voices.isEmpty {
            for player in voices { player.stop() }
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false)
        }
    }

    private func preload() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(SoundCue.sampleRate),
                                         channels: 1) else { return }
        for cue in SoundCue.all {
            let samples = cue.samples()
            let length = AVAudioFrameCount(samples.count)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length),
                  let channel = buffer.floatChannelData?[0] else { continue }
            buffer.frameLength = length
            channel.update(from: samples, count: samples.count)
            buffers[cue] = buffer
        }
        for _ in 0..<6 {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            try engine.connectNode(player, to: engine.mainMixerNode, format: format)
            voices.append(player)
        }
    }

    private func startEngine() throws {
        guard !engine.isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.ambient)
        try? session.setPreferredIOBufferDuration(0.005)
        if voices.isEmpty { try preload() }
        try session.setActive(true)
        engine.prepare()
        try engine.start()
        for player in voices { try player.playAudio() }
    }

    func play(_ cue: SoundCue, requestedAt time: ContinuousClock.Instant) {
        guard enabled else { return }
        if !engine.isRunning { try? startEngine() }
        // Don't replay stale contacts after an audio route change or interruption.
        guard engine.isRunning, !voices.isEmpty, let buffer = buffers[cue],
              .now - time < .milliseconds(100) else { return }
        let player = voices[nextVoice]
        nextVoice = (nextVoice + 1) % voices.count
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
    }
}
