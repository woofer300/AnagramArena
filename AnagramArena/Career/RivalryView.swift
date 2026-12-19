import SwiftUI

struct RivalryView: View {
    @Environment(Arena.self) private var arena
    let friend: Player
    @State private var filter = MatchFilter()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                IconKey(symbol: "chevron.left", label: "Back to friends") { arena.friendProfile = nil }
                Spacer()
                ArenaCaption(text: "Head-to-head")
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            ScrollView {
                VStack(spacing: 18) {
                    HStack {
                        identity(arena.me)
                        Text("vs").font(.arenaBold(18)).foregroundStyle(Ink.mint)
                        identity(friend)
                    }
                    .background { TrackLines().frame(height: 180) }
                    HStack(spacing: 10) {
                        Button("Challenge") { arena.screen = .setup(Setup(mode: .friend, opponent: friend)) }
                            .buttonStyle(KeyStyle(height: 54))
                        Button("Play live") { arena.screen = .setup(Setup(mode: .live, opponent: friend)) }
                            .buttonStyle(KeyStyle(tone: .ivory, height: 54))
                    }
                    .disabled(!arena.center.available)
                    CareerLoader(opponentID: friend.id) { data in
                        HeadToHead(stats: data.competition(filter: MatchFilter(opponentID: friend.id)))
                    }
                    HistoryView(filter: $filter, friend: friend)
                }
                .padding(.bottom, 24)
            }
        }
        .padding(.horizontal, 20).padding(.top, 8).frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background { ArenaBackdrop() }
        .id(friend.id)
    }

    private func identity(_ player: Player) -> some View {
        VStack(spacing: 6) {
            Avatar(player: player, size: 66)
            Text(player.name).font(.arenaBold(17)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }
}

struct HeadToHead: View {
    let stats: Competition

    var body: some View {
        if stats.record.games > 0 {
            VStack(spacing: 14) {
                Text("\(stats.record.games) resolved \(stats.record.games == 1 ? "match" : "matches")")
                    .font(.arenaBold(16)).foregroundStyle(Ink.secondary)
                RecordSummary(stats: stats)
                VStack(spacing: 0) {
                    comparison("Current win streak", "\(stats.current)", "\(stats.rivalCurrent)")
                    comparison("Longest win streak", "\(stats.longest)", "\(stats.rivalLongest)")
                    comparison("Average words", StatText.number(stats.localAverageWords), StatText.number(stats.rivalAverageWords))
                    comparison("Largest victory", stats.largestWin?.formatted() ?? StatText.unavailable,
                               stats.largestLoss?.formatted() ?? StatText.unavailable)
                    StatRow("Your average score share", StatText.percent(stats.share))
                    StatRow("Average score difference", StatText.number(stats.difference, signed: true))
                    Expandable(title: "Live vs. asynchronous") {
                        let friend = stats.byMode[.friend] ?? RecordLine()
                        let quick = stats.byMode[.quick] ?? RecordLine()
                        let live = stats.byMode[.live] ?? RecordLine()
                        StatRow("Live", "\(live.wins)W  \(live.losses)L  \(live.ties)T")
                        StatRow("Asynchronous", "\(friend.wins + quick.wins)W  \(friend.losses + quick.losses)L  \(friend.ties + quick.ties)T")
                    }
                }
            }
        } else {
            Text("Finish a match together to start your head-to-head record.")
                .font(.arena(16)).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
        }
    }

    private func comparison(_ title: String, _ mine: String, _ other: String) -> some View {
        HStack(spacing: 4) {
            Text(mine).foregroundStyle(Ink.lime).frame(width: 62)
            Text(title).font(.arena(15)).foregroundStyle(Ink.secondary).frame(maxWidth: .infinity)
            Text(other).foregroundStyle(Ink.mint).frame(width: 62)
        }
        .font(.numerals(17)).minimumScaleFactor(0.74).lineLimit(1)
        .frame(height: 42)
        .overlay(alignment: .bottom) { ArenaRule() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): you \(mine), opponent \(other)")
    }
}
