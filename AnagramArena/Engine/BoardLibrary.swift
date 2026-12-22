import Foundation

/// Owns the immutable vocabulary and per-size caches away from the main actor.
actor BoardLibrary {
    static let shared = BoardLibrary()

    private var indexes: [Int: BoardIndex] = [:]
    private var vocabulary: Vocabulary?

    enum LoadError: Error {
        case missingResource(String)
        case invalidIndex
        case scoreMismatch
    }

    private nonisolated func text(_ name: String, extension ext: String) throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            throw LoadError.missingResource(name)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func index(for size: Int) throws -> BoardIndex {
        guard GameConfig.sizes.contains(size) else { throw MatchError.incompatible }
        if let index = indexes[size] { return index }

        let csv = try text("boards_\(size)", extension: "csv")
        let entries = try csv.split(separator: "\n").map { row in
            guard let comma = row.firstIndex(of: ","), let score = Int(row[..<comma]) else {
                throw LoadError.invalidIndex
            }
            let key = String(row[row.index(after: comma)...])
            guard key.utf8.count == size else { throw LoadError.invalidIndex }
            return BoardIndex.Entry(score: score, key: key)
        }
        guard !entries.isEmpty else { throw LoadError.invalidIndex }
        let index = BoardIndex(entries: entries)
        indexes[size] = index
        return index
    }

    func board(for entry: BoardIndex.Entry) throws -> Board {
        try Task.checkCancellation()
        let lookup = try loadVocabulary()
        try Task.checkCancellation()
        let board = lookup.board(key: entry.key)
        guard board.maximum == entry.score else { throw LoadError.scoreMismatch }
        return board
    }

    func prepare(_ config: GameConfig, excluding key: String? = nil) throws -> (Board, Double) {
        let index = try index(for: config.size)
        let entry = index.pick(config.minimum, excluding: key)
        return (try board(for: entry), index.percentile(of: entry.score))
    }

    func validate(_ plan: MatchPlan, requireReplay: Bool = true) throws -> Board {
        try plan.checkShape()
        guard plan.versions.dictionary == Versions.current.dictionary,
              plan.versions.scoring == Versions.current.scoring,
              !requireReplay || plan.versions.replay == Versions.current.replay else { throw MatchError.incompatible }
        let index = try index(for: plan.config.size)
        let range = index.eligibleRange(minimum: plan.maximum)
        guard let entry = index.entries[range].prefix(while: { $0.score == plan.maximum })
            .first(where: { $0.key == plan.key }),
            index.percentile(of: entry.score) == plan.percentile else { throw MatchError.invalid }
        let board = try board(for: entry)
        guard plan.points == board.points,
              plan.possible == MatchPlan(mode: plan.mode, config: plan.config, board: board,
                                         percentile: plan.percentile).possible else { throw MatchError.invalid }
        return board
    }

    func historicalBoard(_ saved: SavedMatch) throws -> Board {
        let plan = saved.record.plan
        try plan.checkShape()
        guard saved.detail.solutions.allSatisfy({ (3...plan.config.size).contains($0.utf8.count) })
        else { throw MatchError.invalid }
        let board = try Board(key: plan.key, solutions: saved.detail.solutions,
                              mask: loadVocabulary().mask, points: plan.points)
        guard board.maximum == plan.maximum else { throw MatchError.invalid }
        return board
    }

    nonisolated func loadMask() throws -> WordMask {
        try WordMask(text("slurs", extension: "txt").split(separator: "\n").map(String.init))
    }

    private func loadVocabulary() throws -> Vocabulary {
        if let vocabulary { return vocabulary }
        let lookup = try Vocabulary(
            words: text("anagram_arena_words", extension: "txt"),
            mask: loadMask()
        )
        vocabulary = lookup
        return lookup
    }
}

nonisolated private struct Vocabulary {
    let mask: WordMask
    private let buckets: [String: [String]]

    init(words: String, mask: WordMask) {
        self.mask = mask
        var buckets: [String: [String]] = [:]
        for word in words.utf8.split(separator: 10) {
            let key = String(decoding: word.sorted(), as: UTF8.self)
            buckets[key, default: []].append(String(decoding: word, as: UTF8.self))
        }
        self.buckets = buckets
    }

    func board(key: String) -> Board {
        let letters = Array(key.utf8)
        var subset: [UInt8] = []
        var solutions: Set<String> = []

        func visit(from start: Int) {
            if subset.count >= 3, let words = buckets[String(decoding: subset, as: UTF8.self)] {
                solutions.formUnion(words)
            }
            for i in start..<letters.count {
                // Skip equal siblings, not equal descendants (LL is a valid choice).
                if i > start && letters[i] == letters[i - 1] { continue }
                subset.append(letters[i])
                visit(from: i + 1)
                subset.removeLast()
            }
        }

        visit(from: 0)
        return Board(key: key, solutions: solutions, mask: mask)
    }
}
