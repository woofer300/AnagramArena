import SwiftUI

@Observable
final class PlaySession {
    private(set) var round: Round
    private(set) var motion: PlayMotion
    private(set) var secondsLeft: Int?
    private(set) var resultsAt: ContinuousClock.Instant?
    @ObservationIgnored private(set) var recording: Recording
    @ObservationIgnored var onFinish: ((Recording) -> Void)?
    @ObservationIgnored var onCheckpoint: ((Data) -> Void)?
    @ObservationIgnored var onScore: ((Int, Int) -> Void)?
    let feedback: (SoundCue) -> Void

    init(board: Board, seconds: Int?, at start: ContinuousClock.Instant = .now,
         homes: [Int]? = nil, date: Date = .now,
         feedback: @escaping (SoundCue) -> Void = { _ in }) {
        let round = Round(board: board, seconds: seconds, start: start, homes: homes)
        recording = Recording(start: start, date: date)
        self.round = round
        motion = PlayMotion(round: round, at: start)
        secondsLeft = seconds
        self.feedback = feedback
    }

    func restore(tape: Data, start: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) throws {
        for step in try Recording.steps(tape, size: round.board.letters.count) {
            let time = start + .milliseconds(step.ms)
            guard time <= now, round.deadline.map({ time < $0 }) ?? true else { throw MatchError.invalid }
            let previous = round.selection
            let event = try round.replay(step.move, at: time)
            guard round.end == nil else { throw MatchError.invalid }
            recording.observe(event, previous: previous, round: round, at: time)
        }
        motion = PlayMotion(round: round, at: start)
        secondsLeft = round.secondsLeft(at: now)
    }

    @discardableResult
    func send(_ action: Round.Action, at time: ContinuousClock.Instant = .now) -> Round.Event? {
        guard round.end == nil else { return nil }
        let previous = round.selection
        let event = round.apply(action, at: time)
        update(event, previous: previous, at: time)
        return event
    }

    private func update(_ event: Round.Event?, previous: [Int], at time: ContinuousClock.Instant) {
        recording.observe(event, previous: previous, round: round, at: time)
        if let event {
            motion.update(round: round, event: event, at: time)
            feedback(SoundCue(event))
            if case .submitted(let submission) = event, case .scored = submission.verdict {
                onScore?(round.score, round.found.count)
            }
        }
        if round.end == .timeUp {
            secondsLeft = 0
            // Let the last message and score settle, even if a tap detected expiry.
            resultsAt = max(time + .milliseconds(750), motion.feedbackEnd + .milliseconds(150))
        } else if round.end != nil {
            resultsAt = time
        }
        if round.end != nil { onFinish?(recording) }
    }

    func handleScene(_ phase: ScenePhase, at time: ContinuousClock.Instant = .now) {
        refresh(at: time)
        if phase != .active, round.end == nil { onCheckpoint?(recording.data) }
        if phase == .background, round.end != nil { resultsAt = time }
    }

    private func refresh(at time: ContinuousClock.Instant = .now) {
        guard round.end == nil else { return }
        let previous = round.selection
        let event = round.checkTime(at: time)
        secondsLeft = round.secondsLeft(at: time)
        update(event, previous: previous, at: time)
    }

    func countDown() async {
        guard let deadline = round.deadline else { return }
        while !Task.isCancelled {
            refresh()
            guard let secondsLeft, secondsLeft > 0, round.end == nil else { return }
            let next = deadline - .seconds(secondsLeft - 1)
            do {
                try await Task.sleep(until: next, tolerance: .milliseconds(4), clock: .continuous)
            } catch { return }
        }
    }
}
