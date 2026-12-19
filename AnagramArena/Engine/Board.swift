nonisolated enum Scoring {
    static func points(for length: Int) -> Int {
        switch length {
        case 3: 100
        case 4: 400
        case 5: 1_200
        case 6: 2_000
        case 7: 3_000
        case 8: 4_200
        default: 0
        }
    }
}

nonisolated struct WordMask: Sendable {
    private let blocked: Set<String>

    init(_ words: [String]) {
        blocked = Set(words.map { $0.uppercased() })
    }

    func display(_ word: String) -> String {
        guard blocked.contains(word.uppercased()), let first = word.first else { return word }
        return String(first) + String(repeating: "*", count: word.count - 1)
    }
}

nonisolated struct Board: Sendable {
    // Indices in this canonical order are permanent tile IDs, even for repeats.
    let letters: [Character]
    let solutions: Set<String>
    let maximum: Int
    let mask: WordMask
    let points: [Int]

    init(key: String, solutions: Set<String>, mask: WordMask,
         points: [Int] = (0...8).map(Scoring.points)) {
        letters = Array(key)
        self.solutions = solutions
        self.points = points
        maximum = solutions.reduce(0) { $0 + points[$1.utf8.count] }
        self.mask = mask
    }

    var preview: String {
        "\u{2248}\((maximum + 500) / 1_000)k max score"
    }
}

nonisolated struct BoardIndex: Sendable {
    struct Entry: Sendable {
        let score: Int
        let key: String
    }

    let entries: [Entry]

    func threshold(at position: Double) -> Int {
        guard position > 0 else { return 0 }
        let index = Int((min(position, 1) * Double(entries.count - 1)).rounded())
        return entries[index].score
    }

    func eligibleRange(minimum: Int) -> Range<Int> {
        var low = 0
        var high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].score < minimum {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low..<entries.count
    }

    func pick(at position: Double) -> Entry {
        let range = eligibleRange(minimum: threshold(at: position))
        return entries[Int.random(in: range)]
    }

    // The highest rank in a tie belongs to every board with that score.
    func percentile(of score: Int) -> Double {
        let last = eligibleRange(minimum: score + 1).lowerBound - 1
        return entries.count == 1 ? 1 : Double(last) / Double(entries.count - 1)
    }

    func eligible(_ preset: Quality) -> Range<Int> {
        let rank = ((entries.count - 1) * preset.rawValue + 99) / 100
        return eligibleRange(minimum: entries[rank].score)
    }

    func pick(_ preset: Quality, excluding previous: String? = nil) -> Entry {
        let range = eligible(preset)
        let index = Int.random(in: range)
        guard entries[index].key == previous, range.count > 1 else { return entries[index] }
        let other = Int.random(in: range.dropLast())
        return entries[other >= index ? other + 1 : other]
    }
}
