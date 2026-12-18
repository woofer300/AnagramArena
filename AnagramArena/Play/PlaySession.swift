import SwiftUI

@Observable
final class PlaySession {
    private(set) var round: Round
    private(set) var motion: PlayMotion
    private(set) var secondsLeft: Int?

    init(board: Board, seconds: Int?, at start: ContinuousClock.Instant = .now) {
        let round = Round(board: board, seconds: seconds, start: start)
        self.round = round
        motion = PlayMotion(round: round, at: start)
        secondsLeft = seconds
    }

    @discardableResult
    func send(_ action: Round.Action, at time: ContinuousClock.Instant = .now) -> Round.Event? {
        guard let event = round.apply(action, at: time) else { return nil }
        motion.update(round: round, event: event, at: time)
        return event
    }

    func handleScene(_ phase: ScenePhase, at time: ContinuousClock.Instant = .now) {
        if phase == .background {
            send(.forfeit, at: time)
        } else if phase == .active {
            refresh(at: time)
        }
    }

    private func refresh(at time: ContinuousClock.Instant = .now) {
        round.checkTime(at: time)
        secondsLeft = round.secondsLeft(at: time)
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
