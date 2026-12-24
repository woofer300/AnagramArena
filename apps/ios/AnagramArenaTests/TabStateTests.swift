import Foundation
import GameKit
import SwiftData
import SwiftUI
import Testing
@testable import AnagramArena

@MainActor
struct TabStateTests {
    @Test func friendsKeepEmptyAndPopulatedResultsDuringRefresh() async {
        let arena = Arena()
        let center = arena.center
        center.updateAccount(challenger, restricted: false)
        await center.loadFriends {
            #expect(center.friends == .unloaded)
            return []
        }
        center.updateAccount(Player(id: challenger.id, name: "New nickname"), restricted: false)
        await center.loadFriends {
            #expect(center.friends == .loaded([]))
            try await render(FriendsView().environment(arena), name: "Friends empty during refresh")
            #expect(center.friends == .loaded([]))
            return [opponent]
        }
        #expect(center.friends == .loaded([opponent]))
        await center.loadFriends {
            #expect(center.friends == .loaded([opponent]))
            try await render(FriendsView().environment(arena), name: "Friends during refresh")
            throw MatchError.unavailable
        }
        #expect(center.friends == .loaded([opponent]))
        await center.loadFriends { [] }
        await center.loadFriends { throw MatchError.unavailable }
        #expect(center.friends == .loaded([]))
    }

    @Test func firstFailureIsRetryableAndRevokedAccessDropsCachedFriends() async {
        let center = GameCenter()
        center.updateAccount(challenger, restricted: false)
        await center.loadFriends { throw MatchError.unavailable }
        #expect(center.friends == .failed(MatchError.unavailable.localizedDescription))
        await center.loadFriends {
            #expect(center.friends == .failed(MatchError.unavailable.localizedDescription))
            return [opponent]
        }
        #expect(center.friends == .loaded([opponent]))
        await center.loadFriends { throw GKError(.friendListDenied) }
        guard case .failed = center.friends else {
            Issue.record("Revoked friends permission left the old list visible"); return
        }
        await center.loadFriends { [] }
        #expect(center.friends == .loaded([]))
    }

    @Test func oldRequestCannotPublishAfterSigningBackIntoSameAccount() async {
        let center = GameCenter()
        center.updateAccount(challenger, restricted: false)
        await center.loadFriends { [opponent] }
        await center.loadFriends {
            center.updateAccount(nil, restricted: false)
            #expect(center.friends == .unloaded)
            center.updateAccount(opponent, restricted: false)
            await center.loadFriends { [challenger] }
            #expect(center.friends == .loaded([challenger]))
            center.updateAccount(challenger, restricted: false)
            #expect(center.friends == .unloaded)
            await center.loadFriends { [] }
            return [opponent]
        }
        #expect(center.friends == .loaded([]))
    }

    @Test func tabSnapshotsFollowResultsAndAccountNotViewLifetime() async throws {
        let arena = Arena()
        let container = try MatchStore.open(inMemory: true)
        arena.restore(MatchStore(container: container, scope: arena.cloud.profiles.scope(Player.guest.id)))
        arena.accountChanged(challenger)
        let store = try #require(arena.store)
        #expect(store.activeRows.value == [] && store.recentRows.value == [] && store.historyIsEmpty)
        let filter = MatchFilter(bookmarked: true)
        let shared = MatchFilter(opponentID: opponent.id)
        _ = try await store.career(opponent: opponent.id)
        let game = try recordedMatch(mode: .solo)
        try store.save(game)
        arena.reloadRows()
        #expect(store.recentRows.value == [game.record] && !store.historyIsEmpty)
        _ = try await store.career()
        #expect(store.careerSnapshot(opponent: opponent.id).value?.games == [])
        _ = try await store.career(opponent: opponent.id)
        await store.refreshOptions()
        await store.refreshPerformance(filter: MatchFilter())
        await store.history.load(from: store, filter: filter)
        await store.sharedHistory.load(from: store, filter: shared)
        #expect(store.history.result(for: filter).value?.records == [])
        #expect(store.history.result(for: MatchFilter()).value == nil)
        #expect(store.sharedHistory.result(for: shared).value?.records == [])
        #expect(store.careerSnapshot(opponent: opponent.id).value?.games == [])
        #expect(store.report(for: MatchFilter()) != nil && store.report(for: .standard) == nil)
        let revision = store.resultsRevision
        try store.save(testMatch(phase: .invited))
        arena.reloadRows()
        #expect(store.resultsRevision == revision && arena.badge == 1)

        let marked = try store.toggleBookmark(game.record.id)
        #expect(store.history.result(for: filter).value?.records == [])
        #expect(store.careerSnapshot(opponent: nil).value?.games == [game.record])
        #expect(store.report(for: MatchFilter()) != nil && store.options.value != nil)
        await store.history.load(from: store, filter: filter)
        #expect(store.history.result(for: filter).value?.records == [marked])
        #expect(try await store.career().games == [marked])

        arena.friendProfile = opponent
        arena.historyFilter = filter
        arena.accountChanged(opponent)
        let other = try #require(arena.store)
        #expect(other !== store && arena.friendProfile == nil && arena.historyFilter == MatchFilter())
        #expect(arena.badge == 0 && other.recentRows.value == [] && other.historyIsEmpty)
        #expect(other.cachedCareer?.games == [] && other.report(for: MatchFilter()) == nil)
        #expect(other.options.value == nil && other.history.result(for: filter).value == nil)
        #expect(other.sharedHistory.result(for: shared).value == nil)
    }

    @Test func historyRefreshPreservesPagesAndDoesNotDuplicateRows() async throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        for _ in 0..<44 {
            var game = testMatch(.solo)
            try game.record.begin()
            try game.record.finish(Performance(start: .now))
            try store.save(game)
        }
        let filter = MatchFilter()
        let history = store.history
        await history.load(from: store, filter: filter)
        #expect(history.result(for: filter).value?.records.count == 40)
        await history.load(from: store, filter: filter, next: true)
        let rows = try #require(history.result(for: filter).value?.records)
        #expect(rows.count == 44)
        try store.toggleBookmark(rows[42].id)
        #expect(history.result(for: filter).value?.records == rows)
        await history.load(from: store, filter: filter)
        #expect(history.result(for: filter).value?.records == (try store.records(active: false)))
    }

    @Test func declinedInvitationBetweenHistoryPagesDoesNotRepeatTheBoundaryGame() async throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        for i in 0..<41 {
            var game = testMatch(.solo)
            let start = Date(timeIntervalSince1970: Double(i))
            try game.record.begin(at: start)
            try game.record.finish(Performance(start: start, elapsedMS: 60_000))
            try store.save(game)
        }
        let filter = MatchFilter()
        let history = store.history
        await history.load(from: store, filter: filter)
        #expect(history.result(for: filter).value?.records.count == 40)
        try store.save(testMatch(phase: .declined))
        await history.load(from: store, filter: filter)
        await history.load(from: store, filter: filter, next: true)
        let rows = try #require(history.result(for: filter).value?.records)
        #expect(rows.count == 41)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func failedReadIsNotAnEmptyResultAndDoesNotEraseGoodData() async throws {
        let container = try MatchStore.open(inMemory: true)
        let store = MatchStore(container: container, scope: challenger.id)
        let game = try recordedMatch(mode: .solo)
        try store.save(game)
        store.reloadRows()
        _ = try await store.career()
        await store.history.load(from: store, filter: MatchFilter())
        let context = ModelContext(container)
        context.insert(MatchEntry(key: "bad", scope: challenger.id, record: game.record, summary: Data()))
        try context.save()
        try store.toggleBookmark(game.record.id)
        for reader in [store, MatchStore(container: container, scope: challenger.id)] {
            reader.reloadRows()
            await #expect(throws: (any Error).self) { try await reader.career() }
            await reader.history.load(from: reader, filter: MatchFilter())
            let history = reader.history.result(for: MatchFilter())
            let career = reader.careerSnapshot(opponent: nil)
            #expect(reader.recentRows.failed && history.failed && career.failed)
            if reader === store {
                #expect(reader.recentRows.value == [game.record])
                #expect(history.value?.records == [game.record] && career.value?.games == [game.record])
            } else {
                #expect(reader.recentRows.needsRetry && history.needsRetry && career.needsRetry)
                #expect(!reader.historyIsEmpty)
            }
        }
    }
}
