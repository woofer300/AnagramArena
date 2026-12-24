import Foundation
import Observation

struct ReplayFrame {
    private(set) var round: Round
    private(set) var motion: PlayMotion
    private(set) var index = 0
    private(set) var ms = 0

    init(round: Round, origin: ContinuousClock.Instant) {
        self.round = round
        motion = PlayMotion(round: round, at: origin)
    }

    mutating func apply(_ step: Step, origin: ContinuousClock.Instant) throws -> SoundCue? {
        index += 1
        ms = step.ms
        guard let event = try round.replay(step.move) else { return .finish }
        motion.update(round: round, event: event, at: origin + .milliseconds(ms))
        return SoundCue(event)
    }
}

/// Checkpoint both logical state and motion curves. Seeking never needs to
/// retarget SwiftUI animations or mutate a PlaySession.
final class ReplayTrack {
    let origin = ContinuousClock.now
    let result: Performance
    let player: Player
    let steps: [Step]
    let cues: [SoundCue?]
    let animationEnd: Double
    private let checkpoints: [ReplayFrame]
    private var cached: ReplayFrame

    init(plan: MatchPlan, board: Board, player: Player, result: Performance, tape: Data) throws {
        self.result = result
        self.player = player
        try result.validate(for: plan, solutions: board.solutions)
        steps = try Recording.validatedSteps(tape, result: result, plan: plan, board: board)
        var frame = ReplayFrame(round: Round(board: board, seconds: nil, homes: plan.homes), origin: origin)
        cached = frame
        var frames = [frame]
        var sounds: [SoundCue?] = []
        for step in steps {
            sounds.append(try frame.apply(step, origin: origin))
            if frame.index.isMultiple(of: 32) { frames.append(frame) }
        }
        checkpoints = frames
        cues = sounds
        animationEnd = (max(frame.motion.tilesEnd, frame.motion.feedbackEnd) - origin) / .seconds(1)
    }

    func upperIndex(at ms: Int) -> Int {
        var low = 0, high = steps.count
        while low < high {
            let mid = (low + high) / 2
            if steps[mid].ms <= ms { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func frame(at ms: Int) -> ReplayFrame {
        let target = upperIndex(at: ms)
        if target < cached.index || target - cached.index >= 32 { cached = checkpoints[target / 32] }
        while cached.index < target {
            // Initialization has applied and validated every step from these
            // same states. No unvalidated commands reach the renderer.
            let step = steps[cached.index]
            _ = try? cached.apply(step, origin: origin)
        }
        return cached
    }

    func sound(from previous: Int, through current: Int) -> SoundCue? {
        guard current > previous else { return nil }
        let end = upperIndex(at: current)
        guard end > upperIndex(at: previous) else { return nil }
        return cues[end - 1]
    }
}

@Observable
final class Playback {
    let tracks: [ReplayTrack]
    let duration: Double
    private let end: Double
    var playing = false
    var muted = true
    var speed = 1.0
    private(set) var position = 0.0
    private var last = ContinuousClock.now
    private var resumeAfterScrub: Bool?
    var ms: Int { Int((position * 1_000).rounded()) }
    var playhead: Double {
        get { min(position, duration) }
        set { seek(newValue) }
    }

    init(_ match: SavedMatch, board: Board) throws {
        let record = match.record
        guard let local = record.local else { throw MatchError.unavailable }
        var tracks: [ReplayTrack] = []
        if let tape = match.detail.localTape,
           let track = try? ReplayTrack(plan: record.plan, board: board, player: record.me, result: local, tape: tape) {
            tracks.append(track)
        }
        if let rival = record.rival, let other = record.opponent, let remote = match.detail.rivalTape,
           let track = try? ReplayTrack(plan: record.plan, board: board, player: other, result: rival, tape: remote) {
            tracks.append(track)
        }
        guard !tracks.isEmpty else { throw MatchError.unavailable }
        self.tracks = tracks
        duration = max(0.001, local.elapsed, record.rival?.elapsed ?? 0)
        end = max(duration, tracks.map(\.animationEnd).max() ?? 0)
    }

    func scrubbing(_ editing: Bool) {
        if editing {
            if resumeAfterScrub == nil { resumeAfterScrub = playing }
            playing = false
        } else {
            if resumeAfterScrub == true && position < duration && !playing { toggle() }
            resumeAfterScrub = nil
        }
    }

    func pause() {
        resumeAfterScrub = nil
        playing = false
    }

    func seek(_ seconds: Double, at time: ContinuousClock.Instant = .now) {
        last = time
        position = min(max(seconds, 0), duration)
        if position >= duration { playing = false }
    }

    func toggle(at time: ContinuousClock.Instant = .now) {
        last = time
        if !playing && position >= duration { position = 0 }
        playing.toggle()
    }

    func tick(at time: ContinuousClock.Instant) -> SoundCue? {
        guard playing else { return nil }
        let previous = ms
        let next = position + max(0, (time - last) / .seconds(1)) * speed
        last = time
        // Allow an automatic last submission's feedback to settle on the
        // playback clock while the actual round timer stays at zero.
        position = min(end, next)
        if position >= end { playing = false }
        return muted ? nil : tracks.first?.sound(from: previous, through: ms)
    }
}
