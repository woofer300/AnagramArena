import Foundation

nonisolated struct LiveProgress: Codable, Equatable, Sendable {
    let sequence: Int
    let score: Int
    let count: Int

    static let zero = LiveProgress(sequence: 0, score: 0, count: 0)

    func follows(_ prior: LiveProgress, plan: MatchPlan) -> Bool {
        guard sequence > prior.sequence, score > prior.score, score <= plan.maximum,
              count > prior.count, count <= plan.total else { return false }
        let added = count - prior.count
        let points = score - prior.score
        if added == 1 {
            return (3...plan.config.size).contains { plan.possible[$0] > 0 && plan.points[$0] == points }
        }
        return points.isMultiple(of: 100) && points >= added * 100 && points <= added * plan.points[plan.config.size]
    }
}

/// Both endpoints use seconds relative to their own ContinuousClock origin.
/// Choose the least delayed round trip rather than assuming identical clocks.
nonisolated struct ClockSamples {
    private(set) var count = 0
    private(set) var offset = 0.0
    private(set) var latency = Double.infinity
    private(set) var sent: Double?

    mutating func probe(at time: Double) { sent = time }

    mutating func receive(echo: Double, peer: Double, now: Double) -> Bool {
        let rtt = now - echo
        guard sent == echo, (0...2).contains(rtt), (0...86_400).contains(peer) else { return false }
        if rtt < latency {
            latency = rtt
            offset = peer - (now + echo) / 2
        }
        count += 1
        sent = nil
        return true
    }

    func start(now: Double) -> (local: Double, peer: Double)? {
        guard count >= 5, latency < 1 else { return nil }
        let deadline = now + 4 + latency * 2
        return (deadline, deadline + offset)
    }
}

nonisolated struct LivePacket: Codable, Sendable {
    enum Message: Codable, Sendable {
        case plan(MatchPlan)
        case loaded, ready, cancel
        case probe(Double), echo(Double, Double)
        case prepare(Double), scheduled, go
        case progress(LiveProgress)
        case result(Data), receipt
    }

    let id: String
    let message: Message

    var limit: Int {
        if case .progress = message { return 1_000 }
        return 64_000
    }

    func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= limit else { throw MatchError.tooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> LivePacket {
        guard data.count <= 64_000 else { throw MatchError.tooLarge }
        let packet = try JSONDecoder().decode(Self.self, from: data)
        guard data.count <= packet.limit else { throw MatchError.invalid }
        return packet
    }

    @concurrent
    static func checkedResult(_ data: Data, plan: MatchPlan, board: Board) async throws -> SharedRound {
        try MatchWire.decode(SharedRound.self, from: data).checked(plan: plan, board: board)
    }

    static func final(id: String, round: SharedRound) throws -> Data {
        if let complete = try? LivePacket(id: id, message: .result(MatchWire.encode(round))).encoded() {
            return complete
        }
        let essential = try MatchWire.encode(SharedRound(result: round.result))
        return try LivePacket(id: id, message: .result(essential)).encoded()
    }
}
