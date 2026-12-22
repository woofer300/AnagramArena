import SwiftUI

struct TutorialView: View {
    @Environment(Arena.self) private var arena
    let showWelcome: Bool
    @State private var tutorial: Tutorial?
    @State private var finished = false
    @State private var failed = false

    var body: some View {
        ZStack {
            if showWelcome {
                WelcomeView(learn: {
                    arena.feedback(.select)
                    withAnimation(.easeOut(duration: 0.2)) { arena.screen = .tutorial(welcome: false) }
                }, skip: skip)
            } else if let tutorial {
                if finished {
                    TutorialCompletion(round: tutorial.session.round)
                } else {
                    PlayView(tutorial: tutorial) {
                        guard tutorial.step == .ready else { skip(); return }
                        arena.feedback(.finish)
                        withAnimation(.easeOut(duration: 0.2)) { finished = true }
                    }
                }
            } else {
                VStack(spacing: 20) {
                    if failed {
                        Text("Could not load the tutorial").font(.arenaBold(20))
                        Button("Try again") { Task { await prepare() } }.buttonStyle(KeyStyle())
                    } else {
                        ProgressView("Preparing tiles")
                    }
                    Button("Skip tutorial", action: skip)
                        .font(.arenaBold(18)).frame(minHeight: 44)
                        .accessibilityIdentifier("skipTutorial")
                }
                .padding(24).frame(maxWidth: 480)
            }
        }
        .task { await prepare() }
        .onChange(of: tutorial?.step) {
            if tutorial?.step == .ready { arena.completeOnboarding() }
        }
    }

    private func prepare() async {
        guard tutorial == nil else { return }
        failed = false
        do {
            let lesson = try await Tutorial { [weak arena] cue in arena?.feedback(cue) }
            if !Task.isCancelled { tutorial = lesson }
        } catch { if !Task.isCancelled { failed = true } }
    }

    private func skip() {
        arena.completeOnboarding()
        arena.home()
    }
}

private struct WelcomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let learn: () -> Void
    let skip: () -> Void
    @State private var example = 0
    private let words = ["CAST", "CATS", "ACTS"]

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 480)
            let compact = geometry.size.height < 680
            let key = width * 0.145
            let letters = Array(words[example])
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 16) {
                    ArenaCaption(text: "Welcome to")
                    Wordmark(width: width * 0.76)
                }
                Spacer()
                VStack(spacing: 22) {
                    HStack(spacing: 7) {
                        ForEach(letters.indices, id: \.self) { index in
                            LetterTile(letter: letters[index], selected: false, width: key, height: key * 1.24, radius: 13)
                        }
                    }
                    .contentTransition(.opacity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("CAST, CATS and ACTS use the same letters.")
                    Text("How many words can you find\nwith the same letters?")
                        .font(.arenaBold(compact ? 20 : 22))
                        .multilineTextAlignment(.center)
                }
                Spacer()
                VStack(spacing: 10) {
                    Button(action: learn) { Label("Learn to play", systemImage: "play.fill") }
                        .buttonStyle(KeyStyle(height: compact ? 60 : 68))
                        .accessibilityIdentifier("learnToPlay")
                    Button("Skip tutorial", action: skip)
                        .font(.arenaBold(18)).foregroundStyle(Ink.mint)
                        .frame(minHeight: 48)
                        .accessibilityIdentifier("skipTutorial")
                }
            }
            .padding(.horizontal, width * 0.064)
            .padding(.bottom, compact ? 18 : 24)
            .frame(width: width, height: geometry.size.height)
            .frame(maxWidth: .infinity)
        }
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            for index in words.indices.dropFirst() {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                withAnimation(.easeInOut(duration: 0.22)) { example = index }
            }
        }
    }
}

struct TutorialPrompt: View {
    let step: Tutorial.Step
    let hint: Tutorial.Hint
    let compact: Bool

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                ForEach(Tutorial.Step.allCases.dropLast(), id: \.self) { lesson in
                    Capsule().fill(lesson.rawValue <= step.rawValue ? Ink.mint : Ink.edge)
                        .frame(width: 22, height: 4)
                }
            }
            .padding(.bottom, 6)
            HStack(spacing: 8) {
                if hint.target == .shuffle { Image(systemName: "shuffle") }
                Text(hint.title)
            }
            .font(.arenaBold(compact ? 23 : 26)).foregroundStyle(Ink.mint)
            Text(hint.detail)
                .font(.arena(compact ? 16 : 17))
                .multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.85)
                .frame(maxWidth: 355, minHeight: compact ? 46 : 50, alignment: .top)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tutorialHint")
    }
}

extension View {
    func tutorialHighlight(_ active: Bool, radius: CGFloat, pointer: Bool = false) -> some View {
        overlay {
            if active {
                RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                    .strokeBorder(Ink.mint, lineWidth: 2.5)
                    .padding(-3.5)
                    .shadow(color: Ink.mint.opacity(0.65), radius: 5)
                    .overlay(alignment: .bottom) {
                        if pointer {
                            Image(systemName: "arrowtriangle.up.fill")
                                .font(.system(size: 12)).foregroundStyle(Ink.mint)
                                .offset(y: 20)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct TutorialCompletion: View {
    @Environment(Arena.self) private var arena
    let round: Round
    private let config = GameConfig.standard
    @State private var prepared: (board: Board, rank: Int)?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 480)
            let compact = geometry.size.height < 680
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 20)
                    VStack(spacing: 6) {
                        ArenaCaption(text: "Tutorial complete")
                        Text("Ready to play?").font(.arenaBold(compact ? 32 : 38))
                        Text("\(round.found.count) words \u{00b7} \(round.score.formatted()) practice points")
                            .font(.arena(17)).foregroundStyle(Ink.secondary)
                    }
                    .background { TrackLines().frame(width: width, height: width * 0.6) }
                    Spacer(minLength: 24)
                    boardPools
                    Spacer(minLength: 22)
                    VStack(spacing: 10) {
                        HStack(spacing: 7) {
                            Text("\(config.size) letters \u{00b7} \(config.duration)")
                            if let prepared {
                                Image(systemName: "trophy.fill").foregroundStyle(Ink.lime)
                                Text(prepared.board.preview)
                            }
                        }
                        .font(.arenaBold(16)).foregroundStyle(Ink.secondary)
                        if failed {
                            Button("Retry loading board") { Task { await prepare() } }.buttonStyle(KeyStyle())
                        } else {
                            Button {
                                guard let prepared else { return }
                                arena.confirm(Setup(mode: .solo), config: config,
                                              board: prepared.board, rank: prepared.rank)
                            } label: {
                                Label("Start solo game", systemImage: "play.fill")
                            }
                            .buttonStyle(KeyStyle(height: compact ? 60 : 68))
                            .disabled(prepared == nil)
                            .accessibilityIdentifier("startSolo")
                        }
                        Button("Home", action: arena.home)
                            .font(.arenaBold(18)).foregroundStyle(Ink.mint)
                            .frame(minHeight: 48)
                            .accessibilityIdentifier("tutorialHome")
                    }
                }
                .padding(.horizontal, width * 0.064)
                .padding(.bottom, compact ? 14 : 24)
                .frame(width: width)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .task { await prepare() }
    }

    private var boardPools: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Board pool").font(.arenaBold(22))
            Text("Boards are ranked by maximum score, not difficulty. Choose a larger pool for variety or a smaller one for richer boards.")
                .font(.arena(16)).foregroundStyle(Ink.secondary)
            VStack(spacing: 0) {
                ForEach(BoardPool.allCases, id: \.self) { pool in
                    let standard = pool == config.pool
                    HStack {
                        Text(pool.title).font(.arenaBold(17))
                        Spacer()
                        if standard { Text("Default").font(.arenaBold(15)) }
                        else if pool == .all { Text("Most variety").font(.arena(15)).foregroundStyle(Ink.secondary) }
                        else if pool == .top50 { Text("Richest boards").font(.arena(15)).foregroundStyle(Ink.secondary) }
                    }
                    .foregroundStyle(standard ? Ink.lime : Ink.ivory)
                    .frame(height: 38)
                    .overlay(alignment: .bottom) { ArenaRule() }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func prepare() async {
        guard prepared == nil else { return }
        failed = false
        do {
            let board = try await BoardLibrary.shared.prepare(config, excluding: String(round.board.letters))
            if !Task.isCancelled { prepared = board }
        } catch { if !Task.isCancelled { failed = true } }
    }
}
