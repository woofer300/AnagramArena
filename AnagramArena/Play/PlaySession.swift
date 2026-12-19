import SwiftUI

@Observable
final class PlaySession {
    private(set) var round: Round
    private(set) var motion: PlayMotion
    private(set) var secondsLeft: Int?
    private(set) var resultsAt: ContinuousClock.Instant?
    let feedback: (SoundCue) -> Void

    init(board: Board, seconds: Int?, at start: ContinuousClock.Instant = .now,
         feedback: @escaping (SoundCue) -> Void = { _ in }) {
        let round = Round(board: board, seconds: seconds, start: start)
        self.round = round
        motion = PlayMotion(round: round, at: start)
        secondsLeft = seconds
        self.feedback = feedback
    }

    @discardableResult
    func send(_ action: Round.Action, at time: ContinuousClock.Instant = .now) -> Round.Event? {
        guard round.end == nil else { return nil }
        let event = round.apply(action, at: time)
        update(event, at: time)
        return event
    }

    private func update(_ event: Round.Event?, at time: ContinuousClock.Instant) {
        if let event {
            motion.update(round: round, event: event, at: time)
            feedback(SoundCue(event))
        }
        if round.end == .timeUp {
            secondsLeft = 0
            // Let the last message and score settle, even if a tap detected expiry.
            resultsAt = max(time + .milliseconds(750), motion.feedbackEnd + .milliseconds(150))
        } else if round.end != nil {
            resultsAt = time
        }
    }

    func handleScene(_ phase: ScenePhase, at time: ContinuousClock.Instant = .now) {
        if phase == .background {
            send(.forfeit, at: time)
            // Leaving during the final feedback should also skip the remaining hold.
            resultsAt = time
        } else if phase == .active {
            refresh(at: time)
        }
    }

    private func refresh(at time: ContinuousClock.Instant = .now) {
        guard round.end == nil else { return }
        let event = round.checkTime(at: time)
        secondsLeft = round.secondsLeft(at: time)
        update(event, at: time)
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
