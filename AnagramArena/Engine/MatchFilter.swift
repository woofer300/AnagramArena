import Foundation

nonisolated struct MatchFilter: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case solo = "Solo", friends = "Friends", online = "Public"
    }

    enum Delivery: String, CaseIterable, Sendable {
        case live = "Live", async = "Asynchronous"
    }

    enum Result: String, CaseIterable, Sendable {
        case win = "Win", loss = "Loss", tie = "Tie", forfeit = "Forfeit", finished = "Finished", unconfirmed = "Unconfirmed"
    }

    var bookmarked = false
    var mode: GameMode?
    var opponentID: String?
    var search = ""
    var size: Int?
    var seconds: Int?
    var quality: Quality?
    var outcome: Result?
    var kind: Kind?
    var delivery: Delivery?
    var minimum: Quality?
    var interval: DateInterval?

    static let standard = MatchFilter(size: GameConfig.standard.size, seconds: GameConfig.standard.seconds,
                                      minimum: GameConfig.standard.minimum)

    func includes(_ record: MatchRecord) -> Bool {
        let plan = record.plan
        if bookmarked && !record.bookmark { return false }
        if let mode, mode != plan.mode { return false }
        if let opponentID, record.opponent?.id != opponentID { return false }
        if !search.isEmpty, !plan.mode.title.localizedCaseInsensitiveContains(search),
           record.opponent?.name.localizedCaseInsensitiveContains(search) != true { return false }
        if let size, plan.config.size != size { return false }
        if let seconds, plan.config.seconds != seconds { return false }
        if let quality, plan.quality.category != quality.category { return false }
        if let minimum, plan.config.minimum.category != minimum.category { return false }
        let date = record.local?.finish ?? record.date
        if let interval, date < interval.start || date >= interval.end { return false }
        if let kind, kind != (plan.mode.isFriend ? .friends : plan.mode == .quick ? .online : .solo) { return false }
        if let delivery, delivery == .live ? plan.mode != .live : !plan.mode.isAsync { return false }
        switch outcome {
        case .win: return record.outcome == .win
        case .loss: return record.outcome == .loss
        case .tie: return record.outcome == .tie
        case .forfeit: return record.hasForfeit
        case .finished: return !record.hasForfeit && record.phase == .completed
        case .unconfirmed: return record.phase == .interrupted
        case nil: return true
        }
    }
}
