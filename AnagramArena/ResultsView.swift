import SwiftUI

struct ResultsView: View {
    @Environment(Arena.self) private var arena
    let result: RoundResult
    let match: SavedMatch
    private var plan: MatchPlan { match.record.plan }

    @State private var showAnswers = false
    @State private var gettingBoard = false
    @State private var loadFailed = false

    init(match: SavedMatch, board: Board) {
        self.match = match
        let local = match.record.local
        result = RoundResult(board: board, found: local?.found ?? [], score: local?.score ?? 0)
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 680
            let width = min(proxy.size.width, 500)
            VStack(spacing: compact ? 12 : 18) {
                finalScore(compact: compact, width: width)
                if plan.mode != .solo {
                    Text(match.record.status).font(.arenaBold(17)).foregroundStyle(Ink.mint)
                }
                stats
                VStack(spacing: 6) {
                    HStack {
                        Text("Your words").font(.arenaBold(22))
                        Spacer()
                        Button {
                            showAnswers = true
                        } label: {
                            Label("Answers", systemImage: "book.closed")
                                .font(.arenaBold(16))
                                .foregroundStyle(Ink.mint)
                                .frame(height: 44)
                                .contentShape(.rect)
                        }
                        .accessibilityIdentifier("answers")
                    }
                    scoredList
                }
                actions(compact: compact)
            }
            .padding(.top, compact ? 14 : 26)
            .padding(.bottom, compact ? 14 : 22)
            .padding(.horizontal, width * 0.055)
            .frame(width: width, height: proxy.size.height)
            .frame(maxWidth: .infinity)
        }
        .disabled(gettingBoard)
        .sheet(isPresented: $showAnswers) { AnswersView(result: result) }
        .task(id: gettingBoard) {
            guard gettingBoard else { return }
            do {
                let (board, percentile) = try await BoardLibrary.shared.prepare(plan.config, excluding: plan.key)
                try Task.checkCancellation()
                arena.confirm(Setup(mode: plan.mode, opponent: match.record.opponent),
                              config: plan.config, board: board, percentile: percentile)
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

    private func finalScore(compact: Bool, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ArenaCaption(text: "Final score")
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
        VStack(spacing: 12) {
            if plan.mode == .solo {
            Button { gettingBoard = true } label: {
                if gettingBoard {
                    ProgressView().tint(Ink.deep)
                } else {
                    Label("New board", systemImage: "play.fill")
                }
            }
            .buttonStyle(KeyStyle(height: compact ? 54 : 62))
            .accessibilityIdentifier("newBoard")
            }
            HStack(spacing: 10) {
                if plan.mode == .solo {
                Button {
                    arena.confirm(Setup(mode: .solo), config: plan.config, board: result.board, percentile: plan.percentile)
                } label: {
                    Label("Replay this board", systemImage: "arrow.counterclockwise")
                        .font(.arenaBold(16))
                        .padding(.horizontal, 8)
                }
                .accessibilityIdentifier("replay")
                }
                Button(action: arena.home) {
                    Label("Home", systemImage: "house.fill")
                        .font(.arenaBold(16))
                }
                .frame(width: 102)
                .accessibilityIdentifier("home")
            }
            .buttonStyle(KeyStyle(tone: .dark, height: 50, radius: 15, depth: 3))
        }
    }
}

private struct AnswersView: View {
    @Environment(\.dismiss) private var dismiss
    let result: RoundResult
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
                                    WordRow(word: word, result: result, showStatus: true)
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

    var body: some View {
        let found = result.found.contains(word)
        let points = result.board.points[word.utf8.count]
        let display = result.board.mask.display(word)
        HStack(spacing: 8) {
            Text(display)
                .font(.arenaBold(18))
                .tracking(0.8)
            Spacer(minLength: 0)
            if showStatus {
                Label(found ? "Found" : "Missed", systemImage: found ? "checkmark.circle.fill" : "circle")
                    .font(.arena(14))
                    .foregroundStyle(found ? Ink.mint : Ink.secondary)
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
        .accessibilityValue("\(found ? "Found" : "Missed"), \(points) points")
        .accessibilityIdentifier(showStatus ? "answerWord" : "scoredWord")
    }
}
