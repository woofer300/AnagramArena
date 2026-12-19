import SwiftUI

enum CareerPage: String, CaseIterable {
    case overview = "Overview", performance = "Performance", history = "History"
}

struct CareerView: View {
    @Environment(Arena.self) private var arena
    @State private var position = ScrollPosition(edge: .top)
    @State private var performance: (request: PerformanceRequest, report: PerformanceReport)?

    private struct PerformanceRequest: Equatable {
        let revision: Int
        let filter: MatchFilter
    }

    private var performanceRequest: PerformanceRequest? {
        guard let store = arena.store, store.cachedCareer?.games.isEmpty == false else { return nil }
        return PerformanceRequest(revision: store.revision, filter: arena.performanceFilter)
    }

    var body: some View {
        @Bindable var arena = arena
        let request = performanceRequest
        VStack(spacing: 14) {
            PageHeading(title: "Career")
            Picker("Career", selection: $arena.careerPage) {
                ForEach(CareerPage.allCases, id: \.self) { page in Text(page.rawValue).tag(page) }
            }
            .pickerStyle(.segmented)
            .sensoryFeedback(.selection, trigger: arena.careerPage) { _, _ in arena.preferences.haptics }
            ScrollView {
                if arena.careerPage == .history {
                    HistoryView(filter: $arena.historyFilter)
                } else {
                    CareerLoader { data in
                        if data.games.isEmpty {
                            EmptyMessage(symbol: "chart.bar", title: "Your first round awaits",
                                         detail: "Play a game to see your stats here, even when you\u{2019}re offline.")
                        } else if arena.careerPage == .overview {
                            OverviewView(data: data)
                        } else {
                            let report = performance?.request.filter == arena.performanceFilter ? performance?.report : nil
                            PerformanceView(report: report, filter: $arena.performanceFilter)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onChange(of: arena.careerPage) { position.scrollTo(edge: .top) }
        }
        .padding(.horizontal, 20).padding(.top, 16).frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background { ArenaBackdrop() }
        .task(id: request) {
            guard let request, request != performance?.request, let data = arena.store?.cachedCareer else { return }
            let result = await Self.compute(data, filter: request.filter)
            if !Task.isCancelled, request == performanceRequest { performance = (request, result) }
        }
    }

    @concurrent
    private nonisolated static func compute(_ data: CareerData, filter: MatchFilter) async -> PerformanceReport {
        data.performance(filter: filter)
    }
}

struct CareerProgress: View {
    var label: String?
    @State private var visible = false

    var body: some View {
        ZStack {
            if visible {
                if let label { ProgressView(label) } else { ProgressView() }
            }
        }
        .task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            visible = true
        }
    }
}

struct CareerLoader<Content: View>: View {
    @Environment(Arena.self) private var arena
    var opponentID: String?
    @ViewBuilder let content: (CareerData) -> Content
    @State private var snapshot: (revision: Int, data: CareerData)?
    @State private var failed = false

    private var data: CareerData? {
        if opponentID == nil, let cached = arena.store?.cachedCareer { return cached }
        return snapshot?.data
    }

    var body: some View {
        Group {
            if failed {
                Button("Retry loading statistics") { Task { await load() } }.padding()
            } else if let data {
                content(data)
            } else {
                CareerProgress(label: "Reading games").padding(32)
            }
        }
        .task(id: arena.store?.revision) { await load() }
    }

    private func load() async {
        guard let store = arena.store, snapshot?.revision != store.revision else { return }
        let revision = store.revision
        failed = false
        do {
            let loaded = try await store.career(opponent: opponentID)
            if !Task.isCancelled, arena.store === store, store.revision == revision {
                snapshot = (revision, loaded)
            }
        } catch {
            if !Task.isCancelled, arena.store === store, store.revision == revision { failed = true }
        }
    }
}

enum StatText {
    static let unavailable = "\u{2014}"

    static func number(_ value: Double?, signed: Bool = false, places: Int = 1) -> String {
        guard let value else { return unavailable }
        return (signed && value > 0 ? "+" : "") + value.formatted(.number.precision(.fractionLength(0...places)))
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return unavailable }
        return value.formatted(.percent.precision(.fractionLength(0...2)))
    }

    static func time(_ value: Double?) -> String {
        guard let value else { return unavailable }
        return number(value, places: 2) + "s"
    }

    static func duration(_ value: Double) -> String {
        let seconds = Int(value)
        if seconds < 60 { return time(value) }
        if seconds < 3_600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3_600)h \(seconds / 60 % 60)m"
    }
}

struct StatRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label).font(.arena(16)).foregroundStyle(Ink.secondary)
            Spacer(minLength: 0)
            Text(value).font(.numerals(17)).lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { ArenaRule() }
        .accessibilityElement(children: .combine)
    }
}

struct StatGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.arenaBold(21)).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

struct StatPair: View {
    let label: String
    let value: String
    var color = Ink.ivory

    var body: some View {
        VStack(spacing: 1) {
            Text(value).font(.numerals(29, weight: .heavy)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.56)
            Text(label).font(.arenaBold(14)).foregroundStyle(Ink.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct Expandable<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup {
            VStack(spacing: 0) { content() }
        } label: {
            Text(title).font(.arenaBold(16)).foregroundStyle(Ink.mint).frame(minHeight: 44)
        }
        .tint(Ink.mint)
    }
}

private enum CompetitionScope: String, CaseIterable {
    case all = "All opponents", friends = "Friends", online = "Public", live = "Live", turns = "Asynchronous"

    var filter: MatchFilter {
        switch self {
        case .all: MatchFilter()
        case .friends: MatchFilter(kind: .friends)
        case .online: MatchFilter(kind: .online)
        case .live: MatchFilter(delivery: .live)
        case .turns: MatchFilter(delivery: .async)
        }
    }
}

struct OverviewView: View {
    let data: CareerData
    @State private var scope = CompetitionScope.all

    var body: some View {
        let totals = data.lifetime
        let competition = data.competition(filter: scope.filter)
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                ArenaCaption(text: "Lifetime points")
                Text(totals.points.formatted()).font(.numerals(56, weight: .heavy))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .background { TrackLines().frame(height: 180) }
                HStack {
                    StatPair(label: "Games", value: totals.games.formatted())
                    StatPair(label: "Playtime", value: StatText.duration(totals.time))
                    StatPair(label: "Words", value: totals.words.formatted())
                }
            }
            .padding(.top, 10)
            VStack(spacing: 0) {
                StatRow("Unique words", totals.unique.formatted())
                StatRow("Full-board words", totals.fullBoard.formatted())
                Expandable(title: "Games by mode") {
                    ForEach(GameMode.allCases, id: \.self) { mode in
                        StatRow(mode.title, totals.byMode[mode, default: 0].formatted())
                    }
                }
                Expandable(title: "Unique words by length") {
                    ForEach(3...8, id: \.self) { length in
                        StatRow("\(length) letters", totals.byLength[length, default: 0].formatted())
                    }
                }
            }
            HStack {
                Text("Multiplayer").font(.arenaBold(22))
                Spacer()
                Menu {
                    Picker("Opponents", selection: $scope) {
                        ForEach(CompetitionScope.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }
                } label: {
                    Label(scope.rawValue, systemImage: "line.3.horizontal.decrease")
                        .font(.arenaBold(15)).foregroundStyle(Ink.mint)
                }
            }
            if competition.record.games > 0 {
                RecordSummary(stats: competition)
                VStack(spacing: 0) {
                    StatRow("Current win streak", "\(competition.current)")
                    StatRow("Longest win streak", "\(competition.longest)")
                    StatRow("Your forfeits", "\(competition.forfeits)")
                    StatRow("Average score share", StatText.percent(competition.share))
                    StatRow("Average score difference", StatText.number(competition.difference, signed: true))
                    StatRow("Average word difference", StatText.number(competition.wordDifference, signed: true))
                    StatRow("Largest win", competition.largestWin?.formatted() ?? StatText.unavailable)
                    Expandable(title: "Record by mode") {
                        ModeRecords(stats: competition)
                    }
                }
            } else {
                Text("No resolved matches in this group yet.").font(.arena(16)).foregroundStyle(Ink.secondary)
            }
        }
        .padding(.bottom, 24)
    }
}

struct RecordSummary: View {
    let stats: Competition

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                StatPair(label: "Wins", value: "\(stats.record.wins)", color: Ink.lime)
                StatPair(label: "Losses", value: "\(stats.record.losses)", color: Ink.coral)
                StatPair(label: "Ties", value: "\(stats.record.ties)", color: Ink.mint)
                StatPair(label: "Win rate", value: StatText.percent(stats.record.winRate))
            }
            HStack(spacing: 5) {
                Text("Last \(stats.lastTen.count)").font(.arena(14)).foregroundStyle(Ink.secondary)
                Spacer(minLength: 0)
                ForEach(Array(stats.lastTen.enumerated()), id: \.offset) { _, result in
                    Text(String(result.rawValue.prefix(1))).font(.numerals(12))
                        .foregroundStyle(Ink.deep)
                        .frame(maxWidth: 24).frame(height: 24)
                        .background(result == .win ? Ink.lime : result == .loss ? Ink.coral : Ink.mint, in: .circle)
                        .accessibilityLabel(result.rawValue)
                }
            }
        }
    }
}

struct ModeRecords: View {
    let stats: Competition

    var body: some View {
        ForEach([GameMode.friend, .quick, .live], id: \.self) { mode in
            if let line = stats.byMode[mode] {
                StatRow(mode == .friend ? "Asynchronous friend" : mode == .quick ? "Public" : "Live friend",
                        "\(line.wins)W  \(line.losses)L  \(line.ties)T")
            }
        }
    }
}
