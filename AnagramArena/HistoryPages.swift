import Foundation
import SwiftData

@Observable
final class HistoryPages {
    nonisolated struct Page: Sendable {
        var records: [MatchRecord] = []
        var nextOffset: Int?
    }

    private var filter = MatchFilter()
    private var snapshot = ReadSnapshot<Page>()

    func result(for filter: MatchFilter) -> ReadSnapshot<Page> {
        self.filter == filter ? snapshot : ReadSnapshot()
    }

    func load(from store: MatchStore, filter: MatchFilter, next: Bool = false) async {
        let revision = store.resultsRevision
        let previous = result(for: filter)
        if store.historyIsEmpty {
            self.filter = filter
            snapshot = ReadSnapshot(value: Page(), revision: revision)
            return
        }
        let offset: Int
        if next {
            guard previous.revision == revision, let start = previous.value?.nextOffset else { return }
            offset = start
        } else {
            guard previous.revision != revision else { return }
            offset = 0
        }

        do {
            // Replace a stale prefix in one update, without collapsing a scrolled list.
            let minimum = next ? 1 : max(1, previous.value?.records.count ?? 0)
            var page = try await Self.read(container: store.container, owner: store.scope,
                                           filter: filter, offset: offset, minimum: minimum)
            guard !Task.isCancelled, store.resultsRevision == revision else { return }
            if next {
                guard snapshot.value?.nextOffset == offset, self.filter == filter else { return }
                page.records = (previous.value?.records ?? []) + page.records
            }
            self.filter = filter
            snapshot = ReadSnapshot(value: page, revision: revision)
        } catch {
            guard !Task.isCancelled, store.resultsRevision == revision else { return }
            self.filter = filter
            snapshot = previous
            snapshot.failed = true
        }
    }

    @concurrent
    private nonisolated static func read(container: ModelContainer, owner: String, filter: MatchFilter,
                                         offset: Int, minimum: Int) async throws -> Page {
        let context = ModelContext(container)
        var page = Page()
        var start = offset
        repeat {
            try Task.checkCancellation()
            let batch = try MatchStore.records(in: context, owner: owner, active: false,
                                               opponent: filter.opponentID, offset: start, limit: 40)
            page.records += batch.filter { $0.canReview && filter.includes($0) }
            guard batch.count == 40 else { return page }
            start += batch.count
        } while page.records.count < minimum
        page.nextOffset = start
        return page
    }
}
