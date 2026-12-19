import Foundation

nonisolated private func ratio(_ numerator: Int, _ denominator: Int) -> Double? {
    denominator > 0 ? Double(numerator) / Double(denominator) : nil
}

nonisolated private struct Mean {
    var sum = 0.0
    var count = 0
    var value: Double? { count == 0 ? nil : sum / Double(count) }

    mutating func add(_ value: Double?) {
        if let value {
            sum += value
            count += 1
        }
    }
}

/// Analytics consume only summary rows. A pending opponent doesn't disqualify
/// a finished personal round, but no pending game contributes a win or loss.
nonisolated struct CareerData: Sendable {
    let games: [MatchRecord]
    let lifetime: Lifetime

    init(_ records: [MatchRecord]) {
        var byID: [String: MatchRecord] = [:]
        for record in records where record.local != nil && record.phase != .declined {
            if byID[record.id]?.phase == .completed { continue }
            byID[record.id] = record
        }
        games = byID.values.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        lifetime = Lifetime(games)
    }

    func competition(filter: MatchFilter = MatchFilter()) -> Competition {
        Competition(games.filter(filter.includes))
    }

    func performance(filter: MatchFilter = MatchFilter()) -> PerformanceReport {
        PerformanceReport(games, filter: filter)
    }
}

nonisolated struct Lifetime: Sendable {
    private(set) var games = 0
    private(set) var time = 0.0
    private(set) var points = 0
    private(set) var words = 0
    private(set) var unique = 0
    private(set) var fullBoard = 0
    private(set) var byMode: [GameMode: Int] = [:]
    private(set) var byLength: [Int: Int] = [:]

    init(_ records: [MatchRecord]) {
        var vocabulary = Set<String>()
        for record in records {
            guard let local = record.local else { continue }
            games += 1
            byMode[record.plan.mode, default: 0] += 1
            time += local.elapsed
            points += local.score
            words += local.words.count
            for hit in local.words {
                let length = hit.word.utf8.count
                if vocabulary.insert(hit.word).inserted { byLength[length, default: 0] += 1 }
                if length == record.plan.config.size { fullBoard += 1 }
            }
        }
        unique = vocabulary.count
    }
}

nonisolated struct RecordLine: Equatable, Sendable {
    var wins = 0
    var losses = 0
    var ties = 0
    var games: Int { wins + losses + ties }
    var winRate: Double? { ratio(wins, games) }

    mutating func add(_ result: Outcome) {
        switch result {
        case .win: wins += 1
        case .loss: losses += 1
        case .tie: ties += 1
        }
    }
}

nonisolated struct Competition: Sendable {
    private(set) var record = RecordLine()
    private(set) var byMode: [GameMode: RecordLine] = [:]
    private(set) var lastTen: [Outcome] = []
    private(set) var current = 0
    private(set) var rivalCurrent = 0
    private(set) var longest = 0
    private(set) var rivalLongest = 0
    private(set) var largestWin: Int?
    private(set) var largestLoss: Int?
    private(set) var forfeits = 0
    private var shares = Mean()
    private var differences = Mean()
    private var wordDifferences = Mean()
    private var myWords = Mean()
    private var otherWords = Mean()
    var share: Double? { shares.value }
    var difference: Double? { differences.value }
    var wordDifference: Double? { wordDifferences.value }
    var localAverageWords: Double? { myWords.value }
    var rivalAverageWords: Double? { otherWords.value }

    init(_ games: [MatchRecord]) {
        for game in games {
            guard let outcome = game.outcome, let local = game.local, let other = game.rival else { continue }
            record.add(outcome)
            byMode[game.plan.mode, default: RecordLine()].add(outcome)
            lastTen.append(outcome)
            if lastTen.count > 10 { lastTen.removeFirst() }
            current = outcome == .win ? current + 1 : 0
            rivalCurrent = outcome == .loss ? rivalCurrent + 1 : 0
            longest = max(current, longest)
            rivalLongest = max(rivalCurrent, rivalLongest)
            if local.forfeited { forfeits += 1 }
            if local.qualifies(seconds: game.plan.config.seconds) { myWords.add(Double(local.words.count)) }
            if other.qualifies(seconds: game.plan.config.seconds) { otherWords.add(Double(other.words.count)) }
            guard !game.hasForfeit else { continue }
            let difference = local.score - other.score
            shares.add(ratio(local.score, local.score + other.score))
            differences.add(Double(difference))
            wordDifferences.add(Double(local.words.count - other.words.count))
            if difference > 0 { largestWin = max(largestWin ?? 0, difference) }
            if difference < 0 { largestLoss = max(largestLoss ?? 0, -difference) }
        }
    }
}

nonisolated struct LengthStats: Identifiable, Sendable {
    let id: Int
    var found = 0
    var points = 0
    var possible = 0
    var games = 0
    var totalScore = 0
    var average: Double? { ratio(found, games) }
    var scoreShare: Double? { ratio(points, totalScore) }
    var completion: Double? { ratio(found, possible) }
}

nonisolated enum TrendMetric: String, CaseIterable, Sendable {
    case score = "Score", words = "Words", completion = "Score %"
}

nonisolated struct TrendSample: Identifiable, Sendable {
    let id: String
    let date: Date
    let value: Double
    let rolling: Double?
}

nonisolated struct PerformanceReport: Sendable {
    private(set) var count = 0
    private(set) var highestScore: Int?
    private(set) var mostWords: Int?
    private(set) var highestCompletion: Double?
    private(set) var lengths: [LengthStats] = []
    private(set) var progression: [Double] = []
    private(set) var trends: [TrendMetric: [TrendSample]] = [:]
    private var previous: [TrendMetric: Mean] = [:]
    private var scores = Mean(), words = Mean(), maximum = Mean()
    private var completions = Mean(), discovery = Mean(), first = Mean(), intervals = Mean(), firstFull = Mean()
    private var letters = 0, fullBoards = 0, accepted = 0, repeats = 0, invalid = 0, taps = 0
    private var seconds = 0.0

    var averageScore: Double? { scores.value }
    var averageWords: Double? { words.value }
    var averageCompletion: Double? { completions.value }
    var wordCompletion: Double? { discovery.value }
    var averageLength: Double? { ratio(letters, accepted) }
    var pointsPerWord: Double? { accepted > 0 ? scores.sum / Double(accepted) : nil }
    var fullBoardSuccess: Double? { ratio(fullBoards, count) }
    var averageMaximum: Double? { maximum.value }
    var timeToFirst: Double? { first.value }
    var timeBetween: Double? { intervals.value }
    var accuracy: Double? { ratio(accepted, accepted + repeats + invalid) }
    var averageInvalid: Double? { ratio(invalid, count) }
    var averageRepeated: Double? { ratio(repeats, count) }
    var timeToFull: Double? { firstFull.value }
    var tapsPerSecond: Double? { seconds > 0 ? Double(taps) / seconds : nil }

    func change(_ metric: TrendMetric) -> Double? {
        guard let prior = previous[metric]?.value else { return nil }
        let current: Double?
        switch metric {
        case .score: current = averageScore
        case .words: current = averageWords
        case .completion: current = averageCompletion
        }
        return current.map { $0 - prior }
    }

    init(_ games: [MatchRecord], filter: MatchFilter) {
        var prior = filter
        if let interval = filter.interval {
            prior.interval = DateInterval(start: interval.start.addingTimeInterval(-interval.duration), end: interval.start)
        }
        var byLength = (0...8).map { LengthStats(id: $0) }
        var bins = Array(repeating: 0, count: 101)
        var rolling: [TrendMetric: Double] = [:]
        let chronological = games.sorted { lhs, rhs in
            let a = lhs.local?.finish ?? lhs.date, b = rhs.local?.finish ?? rhs.date
            return a == b ? lhs.id < rhs.id : a < b
        }
        for game in chronological {
            let plan = game.plan
            guard let local = game.local, local.qualifies(seconds: plan.config.seconds) else { continue }
            let included = filter.includes(game)
            guard included || (filter.interval != nil && prior.includes(game)) else { continue }
            let score = local.score
            let values: [TrendMetric: Double] = [.score: Double(score), .words: Double(local.words.count),
                                                 .completion: Double(score) / Double(plan.maximum)]
            if !included {
                for (metric, value) in values { previous[metric, default: Mean()].add(value) }
                continue
            }
            for (metric, value) in values {
                rolling[metric, default: 0] += value
                if count >= 10, let outgoing = trends[metric]?[count - 10] {
                    rolling[metric, default: 0] -= outgoing.value
                }
                let sample = TrendSample(id: game.id, date: local.finish, value: value,
                                         rolling: count >= 9 ? rolling[metric, default: 0] / 10 : nil)
                trends[metric, default: []].append(sample)
            }
            count += 1
            scores.add(Double(score))
            words.add(Double(local.words.count))
            maximum.add(Double(plan.maximum))
            completions.add(values[.completion])
            discovery.add(ratio(local.words.count, plan.total))
            highestScore = max(score, highestScore ?? 0)
            mostWords = max(local.words.count, mostWords ?? 0)
            highestCompletion = max(values[.completion] ?? 0, highestCompletion ?? 0)
            seconds += local.elapsed
            accepted += local.words.count
            invalid += local.invalid
            repeats += local.repeated
            taps += local.taps
            if let hit = local.words.first { first.add(Double(hit.ms) / 1_000) }
            if let hit = local.words.first(where: { $0.word.utf8.count == plan.config.size }) {
                fullBoards += 1
                firstFull.add(Double(hit.ms) / 1_000)
            }
            for length in 3...plan.config.size {
                byLength[length].possible += plan.possible[length]
                byLength[length].games += 1
            }
            let lengthMS = plan.config.seconds == 0 ? max(local.elapsedMS, 1) : plan.config.seconds * 1_000
            var last: Int?
            for hit in local.words {
                if let last { intervals.add(Double(hit.ms - last) / 1_000) }
                last = hit.ms
                let length = hit.word.utf8.count
                letters += length
                byLength[length].found += 1
                byLength[length].points += hit.points
                // Prefix-sum into one hundred equal fractions of each round.
                let bin = min(100, Int((Double(hit.ms) * 100 / Double(lengthMS)).rounded(.up)))
                bins[bin] += hit.points
            }
        }
        if count > 0 {
            var running = 0
            progression = bins.map { running += $0; return Double(running) / Double(count) }
            lengths = byLength.filter { $0.games > 0 }.map {
                var item = $0
                item.totalScore = Int(scores.sum)
                return item
            }
        }
    }
}
