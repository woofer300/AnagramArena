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
    var sound: Bool { didSet { defaults.set(sound, forKey: "sound") } }
    var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }
    var solo: GameConfig {
        didSet {
            defaults.set(solo.size, forKey: "letters")
            defaults.set(solo.seconds, forKey: "seconds")
            defaults.set(solo.minimum.rawValue, forKey: "minimum")
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["sound": true, "haptics": true, "letters": 7, "seconds": 60, "minimum": 97])
        sound = defaults.bool(forKey: "sound")
        haptics = defaults.bool(forKey: "haptics")
        let config = GameConfig(size: defaults.integer(forKey: "letters"),
                                seconds: defaults.integer(forKey: "seconds"),
                                minimum: Quality(rawValue: defaults.integer(forKey: "minimum")) ?? .exceptional)
        solo = config.valid(for: .solo) ? config : .standard
    }
}

@Observable
final class Arena {
    enum Screen {
        case menu, setup(Setup), playing(PlaySession), results(SavedMatch, Board)
        case online, turn(String), lobby(LiveRoom)
    }

    enum Tab { case home, friends, career }

    var screen = Screen.menu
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
    let preferences = Preferences()
    private var unsaved: [String: SavedMatch] = [:]
    let center = GameCenter()
    var turns: Turns?
    var live: LiveRoom?
    var activeMatches: [MatchRecord] = []
    var finding = false
    var syncing = false
    var networkNote: String?
    var pendingRoute: String?
    var foreground = false
    var badge: Int { activeMatches.count { $0.phase == .ready || $0.phase == .invited } }

    func launch() {
        guard store == nil else { return }
        do {
            store = try MatchStore(container: MatchStore.open(), scope: me.id)
            try store?.recoverUnfinished()
            connect()
        } catch { report(error) }
    }

    func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        issue = error.localizedDescription
    }

    func confirm(_ setup: Setup, config: GameConfig, board: Board, percentile: Double) {
        guard foreground else { return }
        if setup.mode.isAsync {
            find(setup, config: config, board: board, percentile: percentile)
            return
        }
        if setup.mode == .live, let friend = setup.opponent {
            let plan = MatchPlan(mode: .live, config: config, board: board, percentile: percentile)
            openLive(friend, plan: plan, board: board)
            return
        }
        guard setup.mode == .solo else { return }
        let plan = MatchPlan(mode: .solo, config: config, board: board, percentile: percentile)
        let match = SavedMatch(record: MatchRecord(plan: plan, me: me), detail: MatchDetail(solutions: board.solutions))
        play(match, board: board)
    }

    func play(_ game: SavedMatch, board: Board, start: ContinuousClock.Instant? = nil) {
        guard let store, game.record.me.id == me.id else {
            issue = "Your history is unavailable. Try opening the app again."
            return
        }
        var match = game
        let date = Date.now
        do {
            try match.record.begin(at: date)
            try store.save(match)
        } catch { report(error); return }
        let plan = game.record.plan
        current = match
        if preferences.haptics { accents += 1 }
        let session = PlaySession(board: board, seconds: plan.config.timeLimit, at: start ?? .now,
                                  homes: plan.homes, date: date) { [weak self] in self?.feedback($0) }
        session.onFinish = { [weak self] log in self?.finish(log, store: store) }
        if plan.mode == .live, let live {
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
            match.detail.localTape = log.data
            current = match
            try store.save(match)
            if match.record.plan.mode.isAsync { submit(match.record.id) }
            if match.record.plan.mode == .live { live?.finish(match) }
        } catch {
            unsaved[match.record.id] = match
            issue = "Couldn't save your round. Keep the app open and try again. \(error.localizedDescription)"
        }
    }

    func retrySaves() {
        guard let store else { launch(); return }
        for (id, match) in unsaved where match.record.me.id == me.id {
            do {
                try store.save(match)
                unsaved[id] = nil
                if match.record.plan.mode.isAsync { submit(id) }
                if match.record.plan.mode == .live { live?.finish(match) }
            } catch { report(error) }
        }
    }

    func review(_ record: MatchRecord) async {
        do {
            guard let match = try store?.load(record.id), match.record.canReview else { throw MatchError.unavailable }
            let board = try await BoardLibrary.shared.historicalBoard(match)
            guard me.id == record.me.id, case .menu = screen else { return }
            screen = .results(match, board)
        } catch { report(error) }
    }

    func home() {
        current = nil
        screen = .menu
        accountChanged(center.player)
        routeIfPossible()
    }

    func resolveLive(_ match: SavedMatch, store: MatchStore) {
        do {
            try store.save(match)
            if self.store === store { try applyUpdate(match.record) }
        } catch {
            unsaved[match.record.id] = match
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
