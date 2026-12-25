import Foundation
import SwiftData
import SwiftUI

struct Setup {
    let mode: GameMode
    var opponent: Player?
    var config = GameConfig.standard
    var excluding: String?
    var rematchID: String?
}

@Observable
final class Preferences {
    private let defaults: UserDefaults
    private let key: String
    let scope: String
    private(set) var state: PreferenceState
    private(set) var needsUpload: Bool

    var sound: Bool {
        get { state.sound }
        set {
            guard state.sound != newValue else { return }
            state.sound = newValue
            state.soundChanged = max(.now, state.soundChanged.addingTimeInterval(0.001))
            persist()
        }
    }

    var haptics: Bool {
        get { state.haptics }
        set {
            guard state.haptics != newValue else { return }
            state.haptics = newValue
            state.hapticsChanged = max(.now, state.hapticsChanged.addingTimeInterval(0.001))
            persist()
        }
    }

    var solo: GameConfig {
        get { state.solo }
        set {
            guard newValue.valid(for: .solo), state.solo != newValue else { return }
            state.solo = newValue
            state.soloChanged = max(.now, state.soloChanged.addingTimeInterval(0.001))
            persist()
        }
    }

    init(defaults: UserDefaults = .standard, scope: String = Player.guest.id) {
        self.defaults = defaults
        self.scope = scope
        let key = "preferences." + scope
        self.key = key
        var saved = defaults.data(forKey: key).flatMap { try? PropertyListDecoder().decode(PreferenceState.self, from: $0) }
            ?? PreferenceState()
        if scope == Player.guest.id {
            // Retain V1 defaults and the iOS launch argument overrides.
            let standard = GameConfig.standard
            defaults.register(defaults: ["sound": true, "haptics": true, "letters": standard.size,
                                         "seconds": standard.seconds, "pool": standard.pool.rawValue])
            saved.sound = defaults.bool(forKey: "sound")
            saved.haptics = defaults.bool(forKey: "haptics")
            saved.solo = GameConfig(size: defaults.integer(forKey: "letters"),
                                    seconds: defaults.integer(forKey: "seconds"),
                                    pool: BoardPool(rawValue: defaults.integer(forKey: "pool")) ?? standard.pool)
            if defaults.data(forKey: key) == nil {
                let legacy = Date(timeIntervalSince1970: 0)
                if !saved.sound { saved.soundChanged = legacy }
                if !saved.haptics { saved.hapticsChanged = legacy }
                if saved.solo != .standard { saved.soloChanged = legacy }
            }
        }
        saved.migrateSetup()
        if !saved.solo.valid(for: .solo) { saved.solo = .standard }
        state = saved
        needsUpload = defaults.data(forKey: key) == nil || defaults.bool(forKey: key + ".dirty")
    }

    func incorporate(_ server: PreferenceState) {
        let merged = state.merging(server: server)
        if merged != state { state = merged }
        persist(dirty: merged != server)
    }

    func requeueUpload() { persist() }

    private func persist(dirty: Bool = true) {
        needsUpload = dirty
        defaults.set(dirty, forKey: key + ".dirty")
        defaults.set(try? PropertyListEncoder().encode(state), forKey: key)
        if scope == Player.guest.id {
            defaults.set(sound, forKey: "sound")
            defaults.set(haptics, forKey: "haptics")
            defaults.set(solo.size, forKey: "letters")
            defaults.set(solo.seconds, forKey: "seconds")
            defaults.set(solo.pool.rawValue, forKey: "pool")
        }
    }
}

@Observable
final class Arena {
    enum Screen {
        case tutorial(welcome: Bool)
        case menu, setup(Setup), playing(PlaySession), results(SavedMatch, Board)
        case online, turn(String), lobby(LiveRoom)
    }

    enum Tab { case home, friends, career }

    private static let onboardingKey = "onboardingComplete"
    private let localDefaults: UserDefaults
    var screen: Screen
    var tab = Tab.home
    var careerPage = CareerPage.overview
    var historyFilter = MatchFilter()
    var performanceFilter = MatchFilter()
    var friendProfile: Player?
    var issue: String?
    var me = Player.guest
    var store: MatchStore?
    var current: SavedMatch?
    var taps = 0
    var accents = 0
    var preferences = Preferences()
    var cloud = CloudSync()
    private var unsaved: [String: [String: SavedMatch]] = [:]
    let center = ArenaAccount()
    @ObservationIgnored weak var notifications: Notifications?
    var pendingFriendLink: String?
    var pendingFriends = false
    var turns: Turns?
    var live: LiveRoom?
    var activeMatches: [MatchRecord] { store?.activeRows.value ?? [] }
    var finding = false
    var syncing = false
    var networkNote: String?
    var matchNotes: [String: String] = [:]
    var pendingRoute: (owner: String, id: String)?
    var routeNeedsRefresh = false
    var foreground = false
    var badge: Int { activeMatches.count { $0.phase == .ready || $0.phase == .invited } }
    var canSyncArchive: Bool {
        switch screen {
        case .playing, .lobby: false
        default: foreground && store != nil
        }
    }

    init(localDefaults: UserDefaults = .standard) {
        self.localDefaults = localDefaults
        screen = localDefaults.bool(forKey: Self.onboardingKey) ? .menu : .tutorial(welcome: true)
    }

    func completeOnboarding() {
        // This belongs to the installation, not to any synced player profile.
        localDefaults.set(true, forKey: Self.onboardingKey)
    }

    func launch() {
        guard store == nil else { return }
        do {
            center.restoreSession()
            me = center.player ?? .guest
            restore(try MatchStore(container: MatchStore.open(), scope: me.id))
            connect()
        } catch { report(error) }
    }

    func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        issue = error.localizedDescription
    }

    func confirm(_ setup: Setup, config: GameConfig, board: Board, rank: Int) {
        guard foreground else { return }
        if case .playing = screen { return }
        if setup.mode != .solo {
            find(setup, config: config, board: board, rank: rank)
            return
        }
        let plan = MatchPlan(mode: .solo, config: config, board: board, rank: rank)
        let match = SavedMatch(record: MatchRecord(plan: plan, me: me), detail: MatchDetail(solutions: board.solutions))
        play(match, board: board)
    }

    func play(_ game: SavedMatch, board: Board, start: ContinuousClock.Instant? = nil) {
        guard let store, game.record.me.id == me.id else {
            issue = "Your history is unavailable. Try opening the app again."
            return
        }
        var match = game
        let origin = start ?? .now
        let offset = (ContinuousClock.now - origin) / .seconds(1)
        let date = Date.now.addingTimeInterval(-offset)
        match.detail.startUptime = Self.uptime - offset
        let session = PlaySession(board: board, seconds: game.record.plan.config.timeLimit, at: origin,
                                  homes: game.record.plan.homes, date: date) { [weak self] in self?.feedback($0) }
        match.detail.localTape = session.recording.data
        do {
            try match.record.begin(at: date)
            try store.save(match)
        } catch { report(error); return }
        if preferences.haptics { accents += 1 }
        present(session, match: match, store: store)
    }

    // Darwin's monotonic clock includes sleep and survives process termination.
    private static var uptime: TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    private func present(_ session: PlaySession, match: SavedMatch, store: MatchStore) {
        cloud.stop()
        current = match
        session.onCheckpoint = { [weak self] tape in
            guard var game = self?.current, game.record.phase == .playing,
                  game.detail.localTape != tape else { return }
            game.detail.localTape = tape
            do {
                try store.save(game)
                self?.current = game
            } catch { self?.report(error) }
        }
        session.onFinish = { [weak self] log in self?.finish(log, store: store) }
        if match.record.plan.mode == .live, let live {
            session.onScore = { [weak live] score, count in
                Task { @MainActor in live?.update(score: score, count: count) }
            }
        }
        screen = .playing(session)
    }

    private func finish(_ log: Recording, store: MatchStore) {
        guard var match = current else { return }
        do {
            try match.record.finish(log.result)
            match.detail.startUptime = nil
            if match.record.plan.mode == .live, live == nil { match.record.phase = .interrupted }
            match.detail.localTape = log.data
            current = match
            try store.save(match)
            if match.record.plan.mode.isAsync { submit(match.record.id) }
            if match.record.plan.mode == .live { live?.finish(match) }
        } catch {
            unsaved[store.scope, default: [:]][match.record.id] = match
            issue = "Couldn't save your round. Keep the app open and try again. \(error.localizedDescription)"
        }
    }

    func retrySaves() {
        guard let store else { launch(); return }
        for (id, match) in unsaved[store.scope, default: [:]] where match.record.me.id == me.id {
            do {
                try store.save(match)
                unsaved[store.scope]?[id] = nil
                if match.record.plan.mode.isAsync { submit(id) }
                if match.record.plan.mode == .live { live?.finish(match) }
            } catch { report(error) }
        }
    }

    func restore(_ store: MatchStore) {
        self.store = store
        preferences = Preferences(scope: store.scope)
        retrySaves()
        do {
            var excluded = Set(unsaved[store.scope, default: [:]].keys)
            for record in try store.records(active: true) where record.phase == .playing && !excluded.contains(record.id) {
                guard let game = try store.load(record.id), let date = record.started,
                      let uptime = game.detail.startUptime, let tape = game.detail.localTape else { continue }
                let plan = record.plan
                let board = try Board(key: plan.key, solutions: game.detail.solutions,
                                      mask: BoardLibrary.shared.loadMask(), points: plan.points)
                let elapsed = max(0, Self.uptime - uptime, Date.now.timeIntervalSince(date))
                let start = ContinuousClock.now - .seconds(elapsed)
                let session = PlaySession(board: board, seconds: plan.config.timeLimit, at: start,
                                          homes: plan.homes, date: date) { [weak self] in self?.feedback($0) }
                try session.restore(tape: tape, start: start)
                present(session, match: game, store: store)
                session.handleScene(.active)
                excluded.insert(record.id)
                break
            }
            try store.recoverUnfinished(excluding: excluded)
        } catch { report(error) }
        reloadRows()
    }

    func review(_ record: MatchRecord) async {
        do {
            guard let store, let match = try store.load(record.id), match.record.canReview else { throw MatchError.unavailable }
            let board = try await BoardLibrary.shared.historicalBoard(match)
            guard self.store === store, me.id == record.me.id, case .menu = screen else { return }
            screen = .results(match, board)
        } catch { report(error) }
    }

    func home() {
        current = nil
        screen = .menu
        accountChanged(center.player)
        if routeNeedsRefresh, let route = pendingRoute, route.owner == me.id { submit(route.id) }
        routeIfPossible()
    }

    func resolveLive(_ match: SavedMatch, store: MatchStore) {
        do {
            if match.record.phase == .interrupted, try store.summary(match.record.id)?.phase == .completed { return }
            try store.save(match)
            unsaved[store.scope]?[match.record.id] = nil
            if self.store === store { try applyUpdate(match.record) }
        } catch {
            unsaved[store.scope, default: [:]][match.record.id] = match
            report(error)
        }
    }

    func feedback(_ cue: SoundCue) {
        if preferences.sound {
            let now = ContinuousClock.now
            Task { await GameAudio.shared.play(cue, requestedAt: now) }
        }
        if preferences.haptics {
            switch cue {
            case .score, .finish, .shuffle: accents += 1
            case .warning: break
            default: taps += 1
            }
        }
    }
}
