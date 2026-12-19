import CoreGraphics
import Foundation

private extension Round.Slot {
    var point: CGPoint {
        switch self {
        case .bank(let i): CGPoint(x: i, y: 1)
        case .word(let i): CGPoint(x: i, y: 0)
        }
    }
}

struct TileFlight {
    static let duration: Duration = .milliseconds(220)
    let origin: CGPoint
    let destination: CGPoint
    let start: ContinuousClock.Instant

    func position(at time: ContinuousClock.Instant) -> CGPoint {
        let elapsed = time - start
        guard elapsed < Self.duration else { return destination }
        // Multiplying each frame's remaining fraction is equivalent to sampling
        // this curve at elapsed time, even across dropped frames or a retarget.
        let progress = 1 - pow(0.6, max(0, elapsed / .seconds(1)) * 60)
        return CGPoint(x: origin.x + (destination.x - origin.x) * progress,
                       y: origin.y + (destination.y - origin.y) * progress)
    }
}

struct ScoreMotion {
    let origin: Double
    let target: Int
    let start: ContinuousClock.Instant

    var end: ContinuousClock.Instant {
        let difference = Double(target) - origin
        guard difference > 0.5 else { return start }
        return start + .seconds(log(0.5 / difference) / (60 * log(0.9)))
    }

    func value(at time: ContinuousClock.Instant) -> Double {
        let seconds = max(0, (time - start) / .seconds(1))
        let remaining = (Double(target) - origin) * pow(0.9, seconds * 60)
        return remaining <= 0.5 ? Double(target) : Double(target) - remaining
    }
}

struct FloatingMessage: Identifiable {
    let id: Int
    let submission: Submission
    let start: ContinuousClock.Instant
    var nextWordStart: ContinuousClock.Instant?

    func progress(at time: ContinuousClock.Instant) -> Double {
        min(1, max(0, (time - start) / .seconds(1)))
    }

    func rise(at time: ContinuousClock.Instant) -> Double {
        let age = progress(at: time)
        // Clear the slots as the next word arrives, without shortening the fade.
        let clearance = nextWordStart.map { (time - $0) / .milliseconds(100) } ?? 0
        let t = min(1, max(age, clearance))
        return t * (2 - t)
    }
}

/// Only the visual layer uses interpolated positions. Input always uses Round.
struct PlayMotion {
    private(set) var flights: [TileFlight]
    private(set) var score: ScoreMotion
    private(set) var messages: [FloatingMessage] = []
    private(set) var tilesEnd: ContinuousClock.Instant
    private(set) var feedbackEnd: ContinuousClock.Instant
    private var nextID = 0

    init(round: Round, at now: ContinuousClock.Instant) {
        flights = round.board.letters.indices.map { tile in
            let point = round.slot(for: tile).point
            return TileFlight(origin: point, destination: point, start: now)
        }
        score = ScoreMotion(origin: 0, target: round.score, start: now)
        tilesEnd = now
        feedbackEnd = now
    }

    mutating func update(round: Round, event: Round.Event, at now: ContinuousClock.Instant) {
        for id in flights.indices {
            let target = round.slot(for: id).point
            let previous = flights[id]
            guard previous.destination != target else { continue }
            flights[id] = TileFlight(origin: previous.position(at: now), destination: target, start: now)
        }
        tilesEnd = now + TileFlight.duration
        if !round.selection.isEmpty, let latest = messages.first,
           latest.nextWordStart == nil, latest.progress(at: now) < 1 {
            messages[0].nextWordStart = now
        }
        if case .submitted(let submission) = event {
            messages.removeAll { $0.progress(at: now) >= 1 }
            messages.insert(FloatingMessage(id: nextID, submission: submission, start: now), at: 0)
            nextID += 1
            if score.target != round.score {
                score = ScoreMotion(origin: score.value(at: now), target: round.score, start: now)
            }
            feedbackEnd = max(now + .seconds(1), score.end)
        }
    }
}
