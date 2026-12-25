import Foundation
import Testing
@testable import AnagramArena

/// A private database per account, with two records per change page. It can
/// lose the response after committing, like an interrupted network request.
private actor MemoryCloud: CloudTransport {
    private var history: [CloudOwner: [CloudItem]] = [:]
    private var dropReply = false
    private var offline = false
    private var identity: String? = "alice"
    private var resetZone = false

    func accountID() async throws -> String? { identity }
    func switchAccount(_ id: String?) { identity = id }
    func loseNextReply() { dropReply = true }
    func setOffline(_ value: Bool) { offline = value }
    func recreateZoneAndInterruptUpload() { resetZone = true }

    func changes(for owner: CloudOwner, since cursor: Data?) async throws -> CloudPage {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        if resetZone {
            history[owner] = []
            resetZone = false
            offline = true
            return CloudPage(items: [], cursor: Data("0".utf8), recreated: true)
        }
        let items = history[owner, default: []]
        let start = cursor.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let end = min(items.count, start + 2)
        return CloudPage(items: Array(items[start..<end]), cursor: Data("\(end)".utf8), more: end < items.count)
    }

    func save(_ items: [CloudItem], for owner: CloudOwner) async throws -> [CloudItem] {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        var response: [CloudItem] = []
        for item in items {
            let old = history[owner]?.last { $0.key == item.key }
            let value = try old.map { try item.merging(server: $0) } ?? item
            let bytes = try PropertyListEncoder().encode(value)
            let decoded = try PropertyListDecoder().decode(CloudItem.self, from: bytes).checked(owner: owner)
            if old != decoded { history[owner, default: []].append(decoded) }
            response.append(decoded)
        }
        if dropReply {
            dropReply = false
            throw URLError(.networkConnectionLost)
        }
        return response
    }
}

@MainActor
private struct Device {
    let store: MatchStore
    let sync: CloudSync
    let settings: Preferences
    let owner: CloudOwner
    let defaults: UserDefaults

    init(_ cloud: MemoryCloud, player: String = challenger.id) async throws {
        let defaults = try #require(UserDefaults(suiteName: "ArenaTests.\(UUID().uuidString)"))
        self.defaults = defaults
        let sync = CloudSync(transport: cloud, defaults: defaults)
        let id = try await sync.verifyAccount()
        self.sync = sync
        owner = CloudOwner(account: try #require(id), player: player)
        let scope = player
        store = try MatchStore(container: MatchStore.open(inMemory: true), scope: scope)
        settings = Preferences(defaults: defaults, scope: scope)
    }

    func transfer() async throws {
        try await sync.transfer(owner: owner, store: store, preferences: settings)
    }
}

@MainActor
struct CloudTests {
    @Test func boardPoolsRoundTripThroughPreferences() throws {
        let owner = CloudOwner(account: "test", player: challenger.id)
        let defaults = try #require(UserDefaults(suiteName: "ArenaTests.\(UUID().uuidString)"))
        #expect(Preferences(defaults: defaults).solo == .standard)
        for pool in BoardPool.allCases {
            let original = PreferenceState(solo: GameConfig(size: 6, seconds: 90, pool: pool))
            let expected = GameConfig(size: 6, seconds: 90, pool: pool)
            defaults.set(try PropertyListEncoder().encode(original), forKey: "preferences.test")
            #expect(Preferences(defaults: defaults, scope: "test").solo == expected)
            let checked = try CloudItem.settings(original).checked(owner: owner)
            #expect(checked == .settings(PreferenceState(solo: expected)))
        }
    }

    @Test func legacySettingsKeepTimeAndBoardPool() throws {
        let owner = CloudOwner(account: "test", player: challenger.id)
        var state = PreferenceState(sound: false, solo: GameConfig(size: 8, seconds: 44, pool: .top50))
        let migrated = try CloudItem.settings(state).checked(owner: owner)
        state.solo.size = 7
        #expect(migrated == .settings(state))
    }

    @Test func tutorialLeavesSavedGamesAndSharedPreferencesAlone() async throws {
        let cloud = MemoryCloud()
        let device = try await Device(cloud)
        let game = try recordedMatch(mode: .solo)
        let invite = testMatch(phase: .invited)
        try device.store.save(game)
        try device.store.save(invite)
        let bookmarked = try device.store.toggleBookmark(game.record.id)
        device.settings.solo = GameConfig(size: 6, seconds: 0, pool: .top50)
        device.settings.sound = false
        try await device.transfer()
        let revision = device.store.revision
        let settings = device.settings.state

        let arena = Arena(localDefaults: device.defaults)
        arena.me = challenger
        arena.store = device.store
        arena.preferences = device.settings
        arena.reloadRows()
        let tutorial = try await Tutorial(feedback: arena.feedback)
        for column in [1, 3, 5] { tutorial.send(.tap(.bank(column))) }
        tutorial.send(.submit)
        #expect(tutorial.session.round.score == 100 && arena.accents == 1)
        arena.completeOnboarding()

        #expect(arena.current == nil && arena.live == nil && arena.activeMatches == [invite.record])
        #expect(try device.store.load(invite.record.id) == invite)
        #expect(try device.store.pendingCloud().isEmpty && device.store.revision == revision)
        #expect(device.settings.state == settings && !device.settings.needsUpload)
        let career = try await device.store.career()
        #expect(career.games == [bookmarked])
        guard case .menu = Arena(localDefaults: device.defaults).screen else {
            Issue.record("Local onboarding completion did not persist"); return
        }

        try await device.transfer()
        let other = try await Device(cloud)
        try await other.transfer()
        #expect(try other.store.recent() == [bookmarked] && other.settings.state == settings)
        #expect(try other.store.load(bookmarked.id)?.detail == game.detail)
        guard case .tutorial(welcome: true) = Arena(localDefaults: other.defaults).screen else {
            Issue.record("The archive suppressed onboarding on another device"); return
        }
    }

    @Test func offlineLostReplyAndPagedRestore() async throws {
        let cloud = MemoryCloud()
        let first = try await Device(cloud)
        let game = try recordedMatch()
        try first.store.save(game)
        try first.store.save(recordedMatch(mode: .solo))
        try first.store.toggleBookmark(game.record.id)
        first.settings.sound = false
        first.settings.solo = GameConfig(size: 6, seconds: 44, pool: .top50)
        await cloud.setOffline(true)
        await #expect(throws: URLError.self) { try await first.transfer() }
        #expect(try first.store.pendingCloud().count == 2)
        #expect(try first.store.records(active: false).count == 2)
        await cloud.setOffline(false)
        await cloud.loseNextReply()
        await #expect(throws: URLError.self) { try await first.transfer() }
        #expect(try first.store.pendingCloud().count == 2)
        try await first.transfer()
        #expect(try first.store.pendingCloud().isEmpty)
        #expect(!first.settings.needsUpload)

        let second = try await Device(cloud)
        try await second.transfer()
        let revision = second.store.revision
        try await second.transfer()
        #expect(second.store.revision == revision)
        let restored = try #require(try second.store.load(game.record.id))
        #expect(restored.record.bookmark && restored.record.outcome == .win)
        #expect(restored.detail == game.detail && restored.record.local == game.record.local)
        let career = try await second.store.career()
        #expect(career.lifetime.games == 2 && career.competition().record.games == 1)
        #expect(!second.settings.sound && second.settings.solo == first.settings.solo)
        let reopened = Preferences(defaults: second.defaults, scope: second.store.scope)
        #expect(reopened.state == second.settings.state && !reopened.needsUpload)
    }

    @Test func concurrentBookmarkAndIndependentSettingsConverge() async throws {
        let cloud = MemoryCloud()
        let a = try await Device(cloud)
        let b = try await Device(cloud)
        let game = try recordedMatch()
        try a.store.save(game)
        try await a.transfer()
        try await b.transfer()
        let now = Date.now
        let id = game.record.id
        try a.store.toggleBookmark(id, at: now)
        let snapshot = try #require(try a.store.load(id))
        try a.store.toggleBookmark(id, at: now.addingTimeInterval(5))
        _ = try a.store.incorporate(snapshot)
        #expect(try a.store.pendingCloud().first?.record.bookmark == false)
        try b.store.toggleBookmark(id, at: now.addingTimeInterval(2))
        a.settings.haptics = false
        b.settings.sound = false
        try await b.transfer()
        try await a.transfer()
        try await b.transfer()
        #expect(try a.store.summary(id)?.bookmark == false)
        #expect(try b.store.summary(id)?.bookmark == false)
        #expect(a.settings.state == b.settings.state && !a.settings.sound && !a.settings.haptics)
        #expect(try b.store.pendingCloud().isEmpty)
    }

    @Test func recreatedZoneRetainsPendingPreferencesAndGamesAfterFailure() async throws {
        let cloud = MemoryCloud()
        let a = try await Device(cloud)
        let game = try recordedMatch(mode: .solo)
        try a.store.save(game)
        a.settings.haptics = false
        try await a.transfer()
        await cloud.recreateZoneAndInterruptUpload()
        await #expect(throws: URLError.self) { try await a.transfer() }
        let settings = Preferences(defaults: a.defaults, scope: a.store.scope)
        #expect(settings.needsUpload)
        #expect(try a.store.pendingCloud() == [game])
        await cloud.setOffline(false)
        try await a.sync.transfer(owner: a.owner, store: a.store, preferences: settings)
        let b = try await Device(cloud)
        try await b.transfer()
        #expect(!b.settings.haptics)
        #expect(try b.store.load(game.record.id) == game)
    }

    @Test func pendingCannotOverwriteCompletionOrRemoveTape() throws {
        let resolved = try recordedMatch()
        var pending = resolved
        pending.record.phase = .waiting
        pending.detail.rivalTape = nil
        pending.record.bookmark = true
        pending.record.bookmarkDate = .now
        let merged = try resolved.merging(server: pending)
        #expect(merged.record.bookmark && merged.record.outcome == .win)
        #expect(merged.detail == resolved.detail)
        #expect(try pending.merging(server: resolved) == merged)
        var missing = resolved
        missing.detail.localTape = nil
        #expect(try resolved.merging(server: missing).detail == resolved.detail)
        #expect(throws: MatchError.self) { try resolved.checkedArchive(playerID: opponent.id) }
        let other = try recordedMatch()
        #expect(throws: MatchError.self) { try resolved.merging(server: other) }
        var damaged = resolved
        damaged.detail.rivalTape = Data([1, 255])
        let recovered = try damaged.checkedArchive(playerID: challenger.id)
        #expect(recovered.detail.rivalTape == nil && recovered.record.rival == resolved.record.rival)
        damaged.detail = MatchDetail(solutions: ["HUG"])
        #expect(throws: MatchError.self) { try damaged.checkedArchive(playerID: challenger.id) }
    }

    @Test func privateSyncKeepsADeclinedChallengeAndConcurrentBookmark() async throws {
        let cloud = MemoryCloud()
        let phone = try await Device(cloud)
        let tablet = try await Device(cloud)
        let round = try recordedMatch()
        let result = try #require(round.record.local)
        let record = MatchRecord(plan: round.record.plan, me: challenger, opponent: opponent)
        var game = SavedMatch(record: record, detail: MatchDetail(solutions: round.detail.solutions,
                                                                 localTape: round.detail.localTape))
        game.record.hostID = challenger.id
        game.record.claimID = UUID()
        try game.record.begin(at: result.start)
        try game.record.finish(result)
        game.record.phase = .waiting
        try phone.store.save(game)
        try await phone.transfer()
        try await tablet.transfer()
        try tablet.store.toggleBookmark(game.record.id)
        game.record.phase = .declined
        try phone.store.save(game)
        try await phone.transfer()
        try await tablet.transfer()
        try await phone.transfer()
        let saved = try #require(try phone.store.load(game.record.id))
        #expect(saved.record.phase == .declined && saved.record.bookmark && saved.record.outcome == nil)
        #expect(saved.detail == game.detail && saved.record.local == result)
        #expect(try tablet.store.load(game.record.id) == saved)
        #expect(try phone.store.pendingCloud().isEmpty && tablet.store.pendingCloud().isEmpty)
    }

    @Test func unreadableRecordingPreservesAnswersAndOtherPlayer() throws {
        let saved = try recordedMatch()
        let fields: [String: Any] = [
            "solutions": Array(saved.detail.solutions),
            "localTape": "unreadable",
            "rivalTape": try #require(saved.detail.rivalTape)
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
        let detail = try PropertyListDecoder().decode(MatchDetail.self, from: data)
        let game = try SavedMatch(record: saved.record, detail: detail).checkedArchive(playerID: challenger.id)
        #expect(game.record.outcome == .win && game.detail.solutions == saved.detail.solutions)
        #expect(game.detail.localTape == nil && game.detail.rivalTape == saved.detail.rivalTape)
    }

    @Test func oversizedTapeStaysLocalAndDoesNotBlockOtherUploads() async throws {
        let cloud = MemoryCloud()
        let phone = try await Device(cloud)
        var game = try recordedMatch()
        let large = Data(repeating: 0, count: 128 * 1024 + 1)
        game.detail.localTape = large
        let solo = try recordedMatch(mode: .solo)
        try phone.store.save(game)
        try phone.store.save(solo)
        try await phone.transfer()
        #expect(try phone.store.pendingCloud().isEmpty)
        #expect(try phone.store.load(game.record.id)?.detail.localTape == large)
        let other = try await Device(cloud)
        try await other.transfer()
        let copy = try #require(try other.store.load(game.record.id))
        #expect(copy.record == game.record && copy.detail.localTape == nil)
        #expect(copy.detail.rivalTape == game.detail.rivalTape)
        #expect(try other.store.load(solo.record.id) == solo)
    }

    @Test func privateProfilesAndAccountChanges() async throws {
        let cloud = MemoryCloud()
        let a = try await Device(cloud)
        let game = try recordedMatch()
        try a.store.save(game)
        a.settings.sound = false
        try await a.transfer()
        let otherPlayer = try await Device(cloud, player: opponent.id)
        try await otherPlayer.transfer()
        #expect(try otherPlayer.store.records(active: false).isEmpty)
        #expect(otherPlayer.settings.sound)
        await cloud.switchAccount("bob")
        try await a.sync.verifyAccount()
        let different = try #require(a.sync.account)
        #expect(different != a.store.scope)
        await #expect(throws: MatchError.self) { try await a.transfer() }
        let secondStore = MatchStore(container: a.store.container, scope: different)
        #expect(try secondStore.records(active: false).isEmpty)
        #expect(Preferences(defaults: a.defaults, scope: different).sound)
        await cloud.switchAccount(nil)
        try await a.sync.verifyAccount()
        #expect(a.sync.account == nil)
        await #expect(throws: MatchError.self) { try await a.transfer() }
        await cloud.switchAccount("alice")
        try await a.sync.verifyAccount()
        try await a.transfer()
        #expect(try a.store.summary(game.record.id)?.outcome == .win)
    }
}
