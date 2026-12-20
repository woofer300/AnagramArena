import SwiftUI

struct ResultsView: View {
    @Environment(Arena.self) private var arena
    let result: RoundResult
    let match: SavedMatch
    let rival: RoundResult?
    private var plan: MatchPlan { match.record.plan }
    private var record: MatchRecord { match.record }

    @State private var showAnswers = false
    @State private var showReplay = false
    @State private var gettingBoard = false
    @State private var loadFailed = false

    init(match: SavedMatch, board: Board) {
        self.match = match
        let local = match.record.local
        result = RoundResult(board: board, found: local?.found ?? [], score: local?.score ?? 0)
        rival = match.record.rival.map { RoundResult(board: board, found: $0.found, score: $0.score) }
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 680
            let width = min(proxy.size.width, 500)
            VStack(spacing: 6) {
                HStack {
                    IconKey(symbol: arena.tab == .home ? "house.fill" : "chevron.left",
                            label: arena.tab == .home ? "Home" : "Back", action: arena.home)
                        .accessibilityIdentifier("home")
                    Spacer()
                    ArenaCaption(text: header)
                    Spacer()
                    BookmarkButton(record: record)
                }
                ScrollView {
                    VStack(spacing: compact ? 14 : 18) {
                        if let rival, let opponent = record.opponent {
                            comparisons(rival: rival, opponent: opponent, width: width)
                            if record.finalizationPending == true {
                                HStack {
                                    Text("Both rounds saved. Game Center update pending.")
                                        .font(.arena(14)).foregroundStyle(Ink.secondary)
                                    refreshResult
                                }
                            }
                        } else {
                            finalScore(compact: compact, width: width)
                            stats
                            if plan.mode != .solo { waiting }
                        }
                        VStack(spacing: 4) {
                            HStack {
                                Text(rival == nil ? "Your words" : "Words found").font(.arenaBold(22))
                                Spacer()
                                Button { showAnswers = true } label: {
                                    Label("Answers", systemImage: "book.closed")
                                        .font(.arenaBold(16)).foregroundStyle(Ink.mint)
                                        .frame(height: 44).contentShape(.rect)
                                }
                                .accessibilityIdentifier("answers")
                            }
                            if let rival {
                                HStack(alignment: .top, spacing: 16) {
                                    wordColumn(result, name: record.me.name, color: Ink.lime)
                                    wordColumn(rival, name: record.opponent?.name ?? "Opponent", color: Ink.mint)
                                }
                            } else {
                                scoredList.frame(height: result.scoredWords.isEmpty ? 102 :
                                    min(240, CGFloat(result.scoredWords.count * 48)))
                            }
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Score progression").font(.arenaBold(18))
                            RoundChart(record: record).frame(height: compact ? 100 : 130)
                        }
                        boardDetails
                        if record.deliveryUnconfirmed == true {
                            Text("Your opponent may not have received your result.").font(.arena(15))
                                .foregroundStyle(Ink.coral)
                        }
                    }
                    .padding(.bottom, 14)
                }
                .scrollIndicators(.hidden)
                actions(compact: compact)
            }
            .padding(.top, compact ? 6 : 12)
            .padding(.bottom, compact ? 14 : 22)
            .padding(.horizontal, width * 0.055)
            .frame(width: width, height: proxy.size.height)
            .frame(maxWidth: .infinity)
        }
        .disabled(gettingBoard)
        .onChange(of: arena.store?.revision, initial: true) {
            // Show a delivery receipt without waiting for a separate Game Center update.
            if record.challenge != nil, let latest = try? arena.store?.summary(record.id),
               latest.canReview, latest != record {
                try? arena.applyUpdate(latest)
            }
        }
        .sheet(isPresented: $showAnswers) { AnswersView(result: result, rival: rival?.found) }
        .fullScreenCover(isPresented: $showReplay) { ReplayView(match: match, board: result.board) }
        .task(id: gettingBoard) {
            guard gettingBoard else { return }
            do {
                let (board, percentile) = try await BoardLibrary.shared.prepare(plan.config, excluding: plan.key)
                try Task.checkCancellation()
                await arena.playAgain(record, board: board, percentile: percentile)
                gettingBoard = false
            } catch {
                if !Task.isCancelled {
                    gettingBoard = false
                    loadFailed = true
                }
            }
        }
        .alert("Could not load a new board", isPresented: $loadFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private var header: String {
        switch record.outcome {
        case .win: "You won"
        case .loss: "You lost"
        case .tie: "Tie"
        case nil: record.hasForfeit ? "Forfeit" : "Final score"
        }
    }

    private var waiting: some View {
        HStack {
            Avatar(player: record.opponent, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.opponent?.name ?? (record.challenge == nil ? "Finding an opponent" : "Your friend"))
                    .font(.arenaBold(16)).lineLimit(1).minimumScaleFactor(0.75)
                Text(waitingText).font(.arena(14)).foregroundStyle(Ink.secondary)
            }
            Spacer()
            if plan.mode.isAsync && !record.archived { refreshResult }
        }
    }

    @ViewBuilder private var refreshResult: some View {
        if arena.turns != nil {
            IconKey(symbol: "arrow.clockwise", label: "Refresh result") { arena.submit(record.id) }
        }
    }

    private var waitingText: String {
        switch record.phase {
        case .declined: "Challenge declined. Your round is saved."
        case .waiting where record.challenge != nil: "Result sent. Waiting for their round."
        case .submitting where record.challenge != nil: "Saved on this device. Delivery pending."
        case .interrupted: "Result unconfirmed. Your round is saved."
        case .submitting: plan.mode == .live ? "Exchanging results" : "Result saved. Waiting to send."
        default: "Waiting for their round"
        }
    }

    private func comparisons(rival: RoundResult, opponent: Player, width: CGFloat) -> some View {
        let difference = result.score - rival.score
        return VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                standing(record.me, round: result, color: Ink.lime)
                standing(opponent, round: rival, color: Ink.mint)
            }
            .background { TrackLines().frame(width: width, height: width * 0.6) }
            if record.hasForfeit {
                Text(record.outcome == nil ? "Both players forfeited" :
                        record.local?.forfeited == true ? "You forfeited" : "Opponent forfeited")
                    .font(.arenaBold(15)).foregroundStyle(Ink.coral)
            }
            Text("\(difference > 0 ? "+" : "")\(difference.formatted()) points  \u{00b7}  \(plan.maximum.formatted()) max  \u{00b7}  \(plan.total) words")
                .font(.arena(14)).foregroundStyle(Ink.secondary).lineLimit(1).minimumScaleFactor(0.76)
        }
    }

    private func standing(_ player: Player, round: RoundResult, color: Color) -> some View {
        VStack(spacing: 5) {
            Avatar(player: player, size: 48)
            Text(player.name).font(.arenaBold(17)).lineLimit(1).minimumScaleFactor(0.76)
            Text(round.score.formatted()).font(.numerals(40, weight: .heavy))
                .lineLimit(1).minimumScaleFactor(0.64).foregroundStyle(color)
            Text(round.found.count == 1 ? "1 word" : "\(round.found.count) words").font(.arenaBold(16))
            Text("\(percent(round.pointsFraction)) score\n\(percent(round.wordsFraction)) words")
                .font(.arena(14)).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...2)))
    }

    private func wordColumn(_ round: RoundResult, name: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(name).font(.arenaBold(15)).foregroundStyle(color).lineLimit(1)
            if round.scoredWords.isEmpty {
                Text("No words").font(.arena(15)).foregroundStyle(Ink.secondary).padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(round.scoredWords, id: \.self) { word in
                            HStack(spacing: 3) {
                                Text(round.board.mask.display(word)).font(.arenaBold(15))
                                Spacer(minLength: 0)
                                Text(round.board.points[word.utf8.count].formatted())
                                    .font(.numerals(14)).foregroundStyle(color)
                            }
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .frame(height: 42).overlay(alignment: .bottom) { ArenaRule() }
                        }
                    }
                }
                .frame(height: min(252, CGFloat(round.scoredWords.count * 42)))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var boardDetails: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(plan.homes, id: \.self) { id in
                    Text(String(result.board.letters[id]))
                        .font(.arenaBold(21)).foregroundStyle(Ink.deep).padding(.bottom, 3)
                        .frame(maxWidth: 44).frame(height: 44)
                        .background { KeyFace(tone: .ivory, radius: 10, depth: 3) }
                }
            }
            Text("\(plan.config.size) letters \u{00b7} \(plan.config.duration) \u{00b7} \(plan.config.minimum.preset)")
                .font(.arenaBold(16))
            Text("\(plan.quality.title) board \u{00b7} \(record.date.formatted(date: .abbreviated, time: .shortened))")
                .font(.arena(14)).foregroundStyle(Ink.secondary)
        }
    }

    private func finalScore(compact: Bool, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(result.score.formatted())
                .font(.numerals(compact ? 67 : 85, weight: .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .frame(height: compact ? 80 : 100)
                .accessibilityIdentifier("finalScore")
        }
        .background { TrackLines().frame(width: width, height: width * 0.8) }
    }

    private var stats: some View {
        VStack(spacing: 15) {
            stat("\(result.score.formatted()) of \(result.board.maximum.formatted()) points",
                 fraction: result.pointsFraction, color: Ink.lime)
            stat("\(result.found.count) of \(result.answers.count) words", fraction: result.wordsFraction,
                 color: Ink.mint)
        }
        .padding(.horizontal, 4)
    }

    private func stat(_ title: String, fraction: Double, color: Color) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).font(.arenaBold(16))
                Spacer()
                Text(fraction.formatted(.percent.precision(.fractionLength(0...2))))
                    .font(.numerals(16))
                    .foregroundStyle(color)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Ink.edge.opacity(0.6))
                    Capsule().fill(color).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var scoredList: some View {
        if result.scoredWords.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: 28))
                Text("No words scored").font(.arenaBold(18))
                Text("Explore this board in Answers.").font(.arena(15))
            }
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(result.scoredWords, id: \.self) { word in
                        WordRow(word: word, result: result, showStatus: false)
                    }
                }
            }
            .accessibilityIdentifier("scoredWords")
        }
    }

    private func actions(compact: Bool) -> some View {
        let playable = plan.config.valid(for: plan.mode)
        let compatible = plan.versions.replay == Versions.current.replay
        let hasLocal = compatible && match.detail.localTape != nil
        let hasRival = compatible && rival != nil && match.detail.rivalTape != nil
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                if playable && (plan.mode == .solo || (record.archived && record.phase != .declined && arena.center.available)) {
                    Button { gettingBoard = true } label: {
                        if gettingBoard {
                            ProgressView().tint(Ink.deep)
                        } else {
                            Label(plan.mode == .solo ? "New board" : "Rematch", systemImage: "play.fill")
                                .font(.arenaBold(18))
                        }
                    }
                    .buttonStyle(KeyStyle(height: compact ? 54 : 60))
                    .disabled(plan.mode.isAsync && arena.finding)
                    .accessibilityIdentifier("newBoard")
                }
                if hasLocal || hasRival {
                    Button { showReplay = true } label: {
                        Label("Watch replay", systemImage: "play.rectangle.fill").font(.arenaBold(18))
                    }
                    .buttonStyle(KeyStyle(tone: .dark, height: compact ? 54 : 60))
                    .accessibilityIdentifier("watchReplay")
                } else {
                    Text("Replay unavailable").font(.arena(15)).foregroundStyle(Ink.secondary)
                }
            }
            if playable && plan.mode == .solo && plan.versions == .current {
                Button {
                    arena.confirm(Setup(mode: .solo), config: plan.config, board: result.board, percentile: plan.percentile)
                } label: {
                    Label("Practice this board", systemImage: "arrow.counterclockwise").font(.arenaBold(16))
                }
                .foregroundStyle(Ink.mint).frame(height: 40)
                .accessibilityIdentifier("replay")
            } else if rival != nil && hasLocal != hasRival {
                Text(hasLocal ? "Opponent replay unavailable" : "Your replay is unavailable")
                    .font(.arena(14)).foregroundStyle(Ink.secondary)
            }
        }
    }
}

private struct AnswersView: View {
    @Environment(\.dismiss) private var dismiss
    let result: RoundResult
    let rival: Set<String>?
    @State private var filter = Filter.all

    private enum Filter: String, CaseIterable {
        case all = "All"
        case missed = "Missed"
        case found = "Found"
    }

    private var words: [String] {
        switch filter {
        case .all: result.answers
        case .missed: result.answers.filter { !result.found.contains($0) }
        case .found: result.scoredWords
        }
    }

    private func count(_ filter: Filter) -> Int {
        switch filter {
        case .all: result.answers.count
        case .missed: result.answers.count - result.found.count
        case .found: result.found.count
        }
    }

    var body: some View {
        let groups = Dictionary(grouping: words, by: \.count)
        VStack(spacing: 16) {
            HStack {
                Text("Answers").font(.arenaBold(26))
                Spacer()
                IconKey(symbol: "xmark", label: "Done") { dismiss() }
                    .accessibilityIdentifier("closeAnswers")
            }
            HStack(spacing: 6) {
                ForEach(Filter.allCases, id: \.self) { choice in
                    Button { filter = choice } label: {
                        Text("\(choice.rawValue) \(count(choice))")
                            .font(.arenaBold(15))
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(KeyStyle(tone: filter == choice ? .ivory : .dark,
                                          height: 45, radius: 13, depth: 3))
                    .accessibilityAddTraits(filter == choice ? .isSelected : [])
                    .accessibilityIdentifier("filter.\(choice.rawValue)")
                }
            }
            if groups.isEmpty {
                Text(filter == .missed ? "You found every word!" : "No words scored this round.")
                    .font(.arenaBold(18))
                    .foregroundStyle(Ink.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(groups.keys.sorted(by: >), id: \.self) { length in
                            Section {
                                ForEach(groups[length] ?? [], id: \.self) { word in
                                    WordRow(word: word, result: result, showStatus: true, rival: rival)
                                }
                            } header: {
                                Text("\(length) letters")
                                    .font(.arenaBold(15))
                                    .foregroundStyle(Ink.lime)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .frame(height: 38)
                                    .background(Ink.deep)
                            }
                        }
                    }
                }
                .id(filter)
                .accessibilityIdentifier("solutions")
            }
        }
        .foregroundStyle(Ink.ivory)
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .presentationBackground(Ink.deep)
    }
}

private struct WordRow: View {
    let word: String
    let result: RoundResult
    let showStatus: Bool
    var rival: Set<String>?

    var body: some View {
        let found = result.found.contains(word)
        let other = rival?.contains(word) == true
        let status = other ? (found ? "Both" : "Opponent") : (found ? (rival == nil ? "Found" : "You") : "Missed")
        let points = result.board.points[word.utf8.count]
        let display = result.board.mask.display(word)
        HStack(spacing: 8) {
            Text(display)
                .font(.arenaBold(18))
                .tracking(0.8)
            Spacer(minLength: 0)
            if showStatus {
                Label(status, systemImage: found && other ? "person.2.fill" : found || other ? "checkmark.circle.fill" : "circle")
                    .font(.arena(14))
                    .foregroundStyle(found ? (rival == nil ? Ink.mint : Ink.lime) : other ? Ink.mint : Ink.secondary)
                    .fixedSize()
            }
            Text(points.formatted())
                .font(.numerals(17))
                .foregroundStyle(showStatus ? Ink.ivory : Ink.lime)
                .frame(width: 61, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 3)
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.edge.opacity(0.48)).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display)
        .accessibilityValue("\(status), \(points) points")
        .accessibilityIdentifier(showStatus ? "answerWord" : "scoredWord")
    }
}
