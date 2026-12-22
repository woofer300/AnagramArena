import Foundation

nonisolated enum GameMode: String, CaseIterable, Codable, Sendable {
    case solo, friend, quick, live

    var title: String {
        switch self {
        case .solo: "Solo Practice"
        case .friend: "Friend Challenge"
        case .quick: "Play Online"
        case .live: "Live Friend Match"
        }
    }

    var isFriend: Bool { self == .friend || self == .live }
    var isAsync: Bool { self == .friend || self == .quick }
}

nonisolated enum Quality: Int, Codable, Sendable {
    // V1 encoded whole percentiles. Tag V2 per-mille values so even Any
    // identifies the scale, and older clients cannot misread a new plan.
    case oldSparse = 0, oldStandard = 50, oldRich = 85, oldExceptional = 97, oldElite = 99
    case sparse = 1000, standard = 1900, rich = 1970, exceptional = 1990, elite = 1999

    static let presets: [Self] = [.sparse, .standard, .rich, .exceptional, .elite]
    static let legacy: [Self] = [.oldSparse, .oldStandard, .oldRich, .oldExceptional, .oldElite]

    var isLegacy: Bool { rawValue < 1000 }
    var perMille: Int { isLegacy ? rawValue * 10 : rawValue - 1000 }
    var threshold: Double { Double(perMille) / 1000 }

    func grade(at percentile: Double) -> Self {
        let scale = isLegacy ? Self.legacy : Self.presets
        return scale.last { percentile >= $0.threshold } ?? scale[0]
    }

    // Preferences, unlike match records, must land on a current slider stop.
    var preference: Self {
        Self.presets.first { $0.perMille >= perMille } ?? .elite
    }

    var category: Self {
        switch self {
        case .oldSparse: .sparse
        case .oldStandard: .standard
        case .oldRich: .rich
        case .oldExceptional: .exceptional
        case .oldElite: .elite
        default: self
        }
    }

    var title: String { String(describing: category).capitalized }

    var preset: String {
        if category == .sparse { return "Any" }
        return category == .elite ? title : title + "+"
    }

    var range: String { self == .elite ? "Top 0.1%" : "Top \((1000 - perMille) / 10)%" }
}

nonisolated struct GameConfig: Equatable, Codable, Sendable {
    var size = 7
    var seconds = 60
    var minimum = Quality.rich

    static let standard = GameConfig()
    static let sizes = 6...7
    var duration: String { seconds == 0 ? "Untimed" : "\(seconds)s" }
    var timeLimit: Int? { seconds > 0 ? seconds : nil }
    var summary: String { "\(size) letters \u{00b7} \(seconds) seconds \u{00b7} \(minimum.preset) (\(minimum.range))" }

    func valid(for mode: GameMode) -> Bool {
        Self.sizes.contains(size) && validForArchive(mode)
    }

    fileprivate func validForArchive(_ mode: GameMode) -> Bool {
        (6...8).contains(size) && (seconds > 0 || (mode == .solo && seconds == 0))
            && seconds <= Int.max / 1_000
            && (mode != .quick || self == .standard || self == GameConfig(minimum: .oldExceptional))
    }
}

nonisolated struct Player: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    static let guest = Player(id: "guest", name: "You")
}

nonisolated struct Versions: Codable, Equatable, Sendable {
    var format = 1
    var dictionary = 1
    var scoring = 1
    var replay = 1
    static let current = Versions()
}

nonisolated enum MatchError: LocalizedError {
    case invalid, incompatible, alreadyPlayed, unavailable, tooLarge

    var errorDescription: String? {
        switch self {
        case .invalid: "The match data could not be verified."
        case .incompatible: "This match needs a different version of Anagram Arena."
        case .alreadyPlayed: "This round has already started."
        case .unavailable: "This match is unavailable. Try refreshing your matches."
        case .tooLarge: "The result exceeds Game Center's data limit. It is saved on this device."
        }
    }
}

nonisolated struct MatchPlan: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let mode: GameMode
    let created: Date
    let config: GameConfig
    let key: String
    let homes: [Int]
    let percentile: Double
    let maximum: Int
    let possible: [Int]
    let points: [Int]
    var versions = Versions.current

    var gameCenterID: String? { mode.isAsync ? id : nil }
    var quality: Quality { config.minimum.grade(at: percentile) }
    var total: Int { possible.reduce(0, +) }
    var preview: String { "\u{2248}\((maximum + 500) / 1_000)k max" }

    init(id: String = UUID().uuidString, mode: GameMode, created: Date = .now,
         config: GameConfig, board: Board, percentile: Double) {
        self.id = id
        self.mode = mode
        self.created = created
        self.config = config
        self.percentile = percentile
        key = String(board.letters)
        homes = board.letters.indices.shuffled()
        maximum = board.maximum
        points = board.points
        var counts = Array(repeating: 0, count: 9)
        for word in board.solutions { counts[word.utf8.count] += 1 }
        possible = counts
    }

    func checkShape() throws {
        guard versions.format == Versions.current.format else { throw MatchError.incompatible }
        guard config.validForArchive(mode), !id.isEmpty, id.utf8.count < 256,
              (Date.distantPast...Date.distantFuture).contains(created),
              key.utf8.count == config.size, key.utf8.allSatisfy({ (65...90).contains($0) }),
              homes.sorted() == Array(0..<config.size), (0...1).contains(percentile),
              percentile >= config.minimum.threshold,
              (1...10_000_000).contains(maximum), points.count == 9, possible.count == 9,
              points.allSatisfy({ (0...100_000).contains($0) }),
              possible.allSatisfy({ (0...100_000).contains($0) }), possible[config.size] > 0
        else { throw MatchError.invalid }
    }
}

nonisolated struct WordHit: Codable, Equatable, Sendable {
    let word: String
    let points: Int
    let ms: Int
}

nonisolated struct Performance: Codable, Equatable, Sendable {
    let start: Date
    var elapsedMS = 0
    var words: [WordHit] = []
    var invalid = 0
    var repeated = 0
    var taps = 0
    var forfeited = false

    var score: Int { words.reduce(0) { $0 + $1.points } }
    var elapsed: Double { Double(elapsedMS) / 1_000 }
    var finish: Date { start.addingTimeInterval(elapsed) }
    var found: Set<String> { Set(words.map(\.word)) }

    func qualifies(seconds: Int) -> Bool {
        !forfeited || (seconds > 0 && elapsedMS >= seconds * 250)
    }

    func validate(for plan: MatchPlan, solutions: Set<String>) throws {
        let limit = plan.config.seconds * 1_000
        guard (Date.distantPast...Date.distantFuture).contains(start),
              elapsedMS >= 0, limit == 0 || (forfeited || plan.mode == .solo ? elapsedMS <= limit : elapsedMS == limit),
              [invalid, repeated, taps].allSatisfy({ (0...100_000_000).contains($0) }),
              words.count <= solutions.count, words.count == found.count else { throw MatchError.invalid }
        var previous = 0
        for hit in words {
            guard (3...plan.config.size).contains(hit.word.utf8.count),
                  hit.word.utf8.allSatisfy({ (65...90).contains($0) }),
                  solutions.contains(hit.word), hit.ms >= previous, hit.ms <= elapsedMS,
                  hit.points == plan.points[hit.word.utf8.count] else { throw MatchError.invalid }
            previous = hit.ms
        }
    }
}

nonisolated enum Outcome: String, Codable, CaseIterable, Sendable {
    case win = "Win", loss = "Loss", tie = "Tie"

    static func resolve(_ local: Performance, _ other: Performance) -> Outcome? {
        if local.forfeited && other.forfeited { return nil }
        if local.forfeited { return .loss }
        if other.forfeited { return .win }
        if local.score == other.score { return .tie }
        return local.score > other.score ? .win : .loss
    }
}

nonisolated enum MatchPhase: String, Codable, Sendable {
    case sending, invited, ready, claimedElsewhere, playing, submitting, waiting, completed, declined, interrupted
    case declining
}

/// Always from the device owner's perspective. Never expose the other round to
/// presentation or statistics until both results are committed.
nonisolated struct MatchRecord: Codable, Equatable, Identifiable, Sendable {
    let plan: MatchPlan
    let me: Player
    var opponent: Player?
    var phase: MatchPhase
    var hostID: String?
    var claimID: UUID?
    var challenge: ChallengeTicket?
    var finalizationPending: Bool?
    var opponentPlayed: Bool?
    var deliveryUnconfirmed: Bool?
    private(set) var started: Date?
    private(set) var local: Performance?
    private var remote: Performance?
    private(set) var completed: Date?
    var bookmark = false
    var bookmarkDate = Date.distantPast

    var id: String { plan.id }
    var date: Date { completed ?? local?.finish ?? plan.created }
    var rival: Performance? { phase == .completed && local != nil ? remote : nil }
    var outcome: Outcome? {
        guard let local, let rival else { return nil }
        return .resolve(local, rival)
    }
    var canReview: Bool { local != nil }
    var needsTurnRefresh: Bool {
        plan.mode.isAsync && !archived && (challenge != nil || phase == .sending || phase == .submitting)
    }
    var canDecline: Bool {
        plan.mode == .friend && hostID != me.id && (phase == .invited || phase == .ready) && claimID == nil
    }
    var hasForfeit: Bool { local?.forfeited == true || rival?.forfeited == true }
    var archived: Bool { [.completed, .interrupted, .declined].contains(phase) }

    init(plan: MatchPlan, me: Player, opponent: Player? = nil, phase: MatchPhase = .ready) {
        self.plan = plan
        self.me = me
        self.opponent = opponent
        self.phase = phase
    }

    mutating func respond(accept: Bool) throws {
        guard phase == .invited, plan.mode == .friend else { throw MatchError.invalid }
        phase = accept ? .ready : .declined
    }

    mutating func begin(at date: Date = .now) throws {
        guard plan.config.valid(for: plan.mode) else { throw MatchError.incompatible }
        guard phase == .ready, started == nil, local == nil else { throw MatchError.alreadyPlayed }
        started = date
        phase = .playing
    }

    mutating func finish(_ result: Performance) throws {
        guard phase == .playing, local == nil else { throw MatchError.alreadyPlayed }
        local = result
        phase = plan.mode == .solo ? .completed : .submitting
        if phase == .completed { completed = result.finish }
    }

    mutating func resolve(other: Performance, at date: Date) throws {
        guard local != nil, opponent != nil, plan.mode != .solo, phase != .declined,
              remote == nil || remote == other else { throw MatchError.invalid }
        remote = other
        opponentPlayed = true
        completed = completed ?? date
        phase = .completed
    }
}

/// Separate detail payload; no replay reads for lists or career calculations.
nonisolated struct MatchDetail: Codable, Equatable, Sendable {
    let solutions: Set<String>
    var localTape: Data?
    var rivalTape: Data?
    var startUptime: TimeInterval?
}

nonisolated extension MatchDetail {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        solutions = try fields.decode(Set<String>.self, forKey: .solutions)
        localTape = try? fields.decode(Data.self, forKey: .localTape)
        rivalTape = try? fields.decode(Data.self, forKey: .rivalTape)
        startUptime = try fields.decodeIfPresent(TimeInterval.self, forKey: .startUptime)
    }
}

nonisolated struct SavedMatch: Codable, Equatable, Sendable {
    var record: MatchRecord
    var detail: MatchDetail
}
