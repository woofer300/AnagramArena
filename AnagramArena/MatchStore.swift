import Foundation
import SwiftData

@Model
nonisolated final class MatchEntry {
    #Index<MatchEntry>([\.scope, \.active, \.date], [\.scope, \.dirty], [\.scope, \.opponent])
    @Attribute(.unique) var key: String
    var scope: String
    var date: Date
    var active: Bool
    var opponent: String?
    var dirty: Bool
    var summary: Data

    init(key: String, scope: String, record: MatchRecord, summary: Data) {
        self.key = key
        self.scope = scope
        date = record.date
        active = !record.archived
        opponent = record.opponent?.id
        dirty = true
        self.summary = summary
    }

    func read() throws -> MatchRecord {
        let record = try PropertyListDecoder().decode(MatchRecord.self, from: summary)
        try record.plan.checkShape()
        return record
    }
}

@Model
final class MatchPayload {
    @Attribute(.unique) var key: String
    @Attribute(.externalStorage) var data: Data

    init(key: String, data: Data) {
        self.key = key
        self.data = data
    }
}

@Observable
final class MatchStore {
    let container: ModelContainer
    let scope: String
    private let context: ModelContext
    private(set) var revision = 0
    private(set) var cachedCareer: CareerData?

    static func open(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema([MatchEntry.self, MatchPayload.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    init(container: ModelContainer, scope: String) {
        self.container = container
        self.scope = scope
        context = ModelContext(container)
        context.autosaveEnabled = false

        // A single ID is enough to rule out an empty profile without decoding history.
        var query = FetchDescriptor<MatchEntry>(predicate: #Predicate { $0.scope == scope })
        query.fetchLimit = 1
        if (try? context.fetchIdentifiers(query).isEmpty) == true {
            cachedCareer = CareerData([])
        }
    }

    private func entry(_ id: String) throws -> MatchEntry? {
        let key = "\(scope):\(id)"
        return try context.fetch(FetchDescriptor<MatchEntry>(predicate: #Predicate { $0.key == key })).first
    }

    private func payload(_ id: String) throws -> MatchPayload? {
        let key = "\(scope):\(id)"
        return try context.fetch(FetchDescriptor<MatchPayload>(predicate: #Predicate { $0.key == key })).first
    }

    func load(_ id: String) throws -> SavedMatch? {
        guard let row = try entry(id) else { return nil }
        guard let data = try payload(id)?.data else { throw MatchError.invalid }
        return try SavedMatch(record: row.read(), detail: PropertyListDecoder().decode(MatchDetail.self, from: data))
    }

    func summary(_ id: String) throws -> MatchRecord? { try entry(id)?.read() }

    func records(active: Bool, opponent: String? = nil, offset: Int = 0, limit: Int = 0) throws -> [MatchRecord] {
        let owner = scope
        var query = FetchDescriptor<MatchEntry>(
            predicate: #Predicate { $0.scope == owner && $0.active == active
                && (opponent == nil || $0.opponent == opponent) },
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.key)])
        query.fetchOffset = offset
        if limit > 0 { query.fetchLimit = limit }
        return try context.fetch(query).map { try $0.read() }
    }

    func recent(limit: Int = 5) throws -> [MatchRecord] {
        var games: [MatchRecord] = []
        var offset = 0
        // A closed invitation has no round. It mustn't displace an actual game.
        while games.count < limit {
            let page = try records(active: false, offset: offset, limit: limit)
            games += page.filter(\.canReview)
            guard page.count == limit else { break }
            offset += page.count
        }
        return Array(games.prefix(limit))
    }

    func career(opponent: String? = nil) async throws -> CareerData {
        if let cachedCareer, opponent == nil || cachedCareer.games.isEmpty { return cachedCareer }
        let requestedRevision = revision
        let data = try await Self.readCareer(container: container, scope: scope, opponent: opponent)
        if opponent == nil, revision == requestedRevision, !Task.isCancelled { cachedCareer = data }
        return data
    }

    private nonisolated static func enumerate(_ container: ModelContainer, scope: String, opponent: String? = nil,
                                               visit: (MatchRecord) -> Void) throws {
        let context = ModelContext(container)
        let query = FetchDescriptor<MatchEntry>(predicate: #Predicate {
            $0.scope == scope && (opponent == nil || $0.opponent == opponent)
        })
        try context.enumerate(query, batchSize: 128) { entry in
            try Task.checkCancellation()
            visit(try entry.read())
        }
    }

    @concurrent
    private nonisolated static func readCareer(container: ModelContainer, scope: String, opponent: String?) async throws -> CareerData {
        var rows: [MatchRecord] = []
        try enumerate(container, scope: scope, opponent: opponent) { rows.append($0) }
        return CareerData(rows)
    }

    @concurrent
    nonisolated static func filterOptions(container: ModelContainer, scope: String) async throws
        -> (players: [String: String], durations: Set<Int>) {
        var players: [String: String] = [:]
        var durations = Set<Int>()
        try enumerate(container, scope: scope) { match in
            guard match.canReview else { return }
            durations.insert(match.plan.config.seconds)
            if let opponent = match.opponent { players[opponent.id] = opponent.name }
        }
        return (players, durations)
    }

    private func commit(changing record: MatchRecord? = nil) throws {
        do {
            try context.save()
            if let record {
                // Invitations and start receipts don't change personal statistics.
                if record.canReview { cachedCareer = nil }
                revision += 1
            }
        } catch {
            context.rollback()
            throw error
        }
    }

    /// A start receipt, final round or network outbox entry must reach disk
    /// atomically with its corresponding dictionary snapshot and tape.
    func save(_ match: SavedMatch, fromCloud: Bool = false) throws {
        var record = match.record
        try record.plan.checkShape()
        let old = try entry(record.id)
        if let previous = try old?.read() {
            guard previous.plan == record.plan, previous.me.id == record.me.id,
                  previous.local == nil || previous.local == record.local,
                  previous.started == nil || previous.started == record.started,
                  previous.phase != .declined || record.phase == .declined,
                  previous.phase != .completed || (record.phase == .completed && previous.rival == record.rival)
            else { throw MatchError.invalid }
            if previous.bookmarkDate > record.bookmarkDate {
                record.bookmark = previous.bookmark
                record.bookmarkDate = previous.bookmarkDate
            }
        }
        let encoder = PropertyListEncoder()
        let bytes = try encoder.encode(match.detail)
        let summary = try encoder.encode(record)
        let detail = try payload(record.id)
        let key = "\(scope):\(record.id)"
        let row = old ?? MatchEntry(key: key, scope: scope, record: record, summary: summary)
        if old == nil { context.insert(row) }
        row.summary = summary
        row.active = !record.archived
        row.date = record.date
        row.opponent = record.opponent?.id
        row.dirty = !fromCloud && record.readyForCloud
        if let detail {
            detail.data = bytes
        } else {
            context.insert(MatchPayload(key: key, data: bytes))
        }
        try commit(changing: record)
    }

    @discardableResult
    func toggleBookmark(_ id: String, at date: Date = .now) throws -> MatchRecord {
        guard let row = try entry(id) else { throw MatchError.unavailable }
        var record = try row.read()
        record.bookmark.toggle()
        record.bookmarkDate = max(date, record.bookmarkDate.addingTimeInterval(0.001))
        row.summary = try PropertyListEncoder().encode(record)
        row.dirty = record.readyForCloud
        try commit(changing: record)
        return record
    }

    func recoverUnfinished(excluding unsaved: Set<String> = []) throws {
        for record in try records(active: true) where !unsaved.contains(record.id) &&
            (record.phase == .playing || (record.plan.mode == .live && record.phase == .submitting)) {
            guard var match = try load(record.id), let start = record.started else { continue }
            if record.local == nil { try match.record.finish(Performance(start: start, forfeited: true)) }
            if record.plan.mode == .live { match.record.phase = .interrupted }
            try save(match)
        }
    }

    func pendingCloud(limit: Int = 12) throws -> [SavedMatch] {
        let owner = scope
        var query = FetchDescriptor<MatchEntry>(predicate: #Predicate { $0.scope == owner && $0.dirty },
                                                sortBy: [SortDescriptor(\.date), SortDescriptor(\.key)])
        query.fetchLimit = limit
        return try context.fetch(query).map { row in
            let record = try row.read()
            guard record.readyForCloud, let match = try load(record.id) else { throw MatchError.invalid }
            return match
        }
    }

    func requeueArchive() throws {
        let owner = scope
        let query = FetchDescriptor<MatchEntry>(predicate: #Predicate { $0.scope == owner && !$0.dirty })
        do {
            try context.enumerate(query, batchSize: 128, allowEscapingMutations: true) { row in
                row.dirty = try row.read().readyForCloud
            }
            try commit()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Also used for upload acknowledgments. Read again now, since the
    /// bookmark or Game Center outcome might have changed during the request.
    func incorporate(_ server: SavedMatch) throws -> MatchRecord? {
        let id = server.record.id
        let local = try load(id)
        let merged = try local?.merging(server: server) ?? server
        if merged != local {
            try save(merged, fromCloud: merged == server)
            return merged.record
        }
        if let row = try entry(id), row.dirty != (merged != server) {
            row.dirty = merged != server
            try commit()
        }
        return nil
    }
}
