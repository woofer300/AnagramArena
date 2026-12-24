import SwiftUI

/// Redraw only the moving layer, never the touch targets. An old completion
/// cannot pause a newer flight because its deadline won't match.
struct MotionFrames<Content: View>: View {
    let through: ContinuousClock.Instant
    @ViewBuilder let content: (ContinuousClock.Instant) -> Content
    @State private var completed: ContinuousClock.Instant?

    var body: some View {
        TimelineView(.animation(paused: completed == through)) { _ in
            content(.now)
        }
        .task(id: through) {
            do {
                try await Task.sleep(until: through, clock: .continuous)
                try Task.checkCancellation()
                completed = through
            } catch {}
        }
    }
}

struct PlayView: View {
    let session: PlaySession
    let mode: GameMode
    let live: LiveRoom?
    private var guide: (tutorial: Tutorial, exit: () -> Void)?
    @State private var confirming = false

    init(session: PlaySession, mode: GameMode = .solo, live: LiveRoom? = nil) {
        self.session = session
        self.mode = mode
        self.live = live
    }

    init(tutorial: Tutorial, exit: @escaping () -> Void) {
        self.init(session: tutorial.session)
        guide = (tutorial, exit)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(520, proxy.size.width)
            let height = proxy.size.height
            let compact = height < 680
            let hint = guide?.tutorial.hint
            let narrow = hint != nil && width < 360
            VStack(spacing: 0) {
                topBar(target: hint?.target, narrow: narrow)
                    .padding(.horizontal, narrow ? 12 : 20)
                    .padding(.top, compact ? 8 : 16)
                MotionFrames(through: session.motion.feedbackEnd) { now in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        scoreboard(now: now, width: width, compact: compact)
                        Spacer(minLength: 0)
                        if let guide, let hint {
                            TutorialPrompt(step: guide.tutorial.step, hint: hint, compact: compact)
                                .padding(.top, 8)
                        }
                    }
                }
                .padding(.bottom, hint == nil ? min(120, height * 0.13) : min(90, height * 0.065))
                TileBoard(round: session.round, motion: session.motion,
                          width: width - 20, compact: compact, send: send, highlight: hint?.target)
                    .padding(.bottom, max(24, height * 0.067))
            }
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity)
        }
        .task { await session.countDown() }
        .alert(mode == .solo ? "End round?" : "Forfeit round?", isPresented: $confirming) {
            Button(mode == .solo ? "End Round" : "Forfeit", role: .destructive) {
                send(mode == .solo ? .finishPractice : .forfeit)
            }
            Button("Keep Playing", role: .cancel) {}
        } message: {
            Text(mode == .solo ? "You'll keep your current score. The clock is still running."
                 : "You'll lose this match, regardless of your score. The clock is still running.")
        }
        .onChange(of: session.secondsLeft, initial: true) { _, seconds in
            if let seconds, (1...3).contains(seconds) { session.feedback(.warning) }
        }
    }

    private func send(_ action: Round.Action) {
        if let guide { guide.tutorial.send(action) }
        else { session.send(action) }
    }

    private func topBar(target: Tutorial.Target?, narrow: Bool) -> some View {
        HStack(spacing: narrow ? 6 : 10) {
            Button { send(.shuffle) } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 23, weight: .bold))
                    .frame(width: 58, height: 48)
                    .background { KeyFace(tone: .dark, radius: 16, depth: 3) }
            }
            .buttonStyle(.plain)
            .tutorialHighlight(target == .shuffle, radius: 16)
            .accessibilityLabel("Shuffle")
            .accessibilityIdentifier("shuffle")
            Spacer(minLength: 0)
            if let guide {
                Label("Tutorial", systemImage: "infinity")
                    .font(.arenaBold(16)).foregroundStyle(Ink.mint)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                Button(target == .finish ? "Finish" : "Skip", action: guide.exit)
                    .buttonStyle(KeyStyle(tone: .dark, height: 48, radius: 16, depth: 3))
                    .frame(width: narrow ? 72 : 88)
                    .tutorialHighlight(target == .finish, radius: 16)
                    .accessibilityIdentifier(target == .finish ? "finishTutorial" : "skipTutorial")
            } else if let seconds = session.secondsLeft {
                HStack(spacing: 9) {
                    Image(systemName: "timer")
                        .font(.system(size: 23, weight: .semibold))
                    Text(Self.clockText(seconds))
                        .font(.numerals(32))
                        .accessibilityIdentifier("timer")
                        .lineLimit(1)
                        .minimumScaleFactor(0.44)
                }
                .foregroundStyle(seconds <= 5 ? Ink.coral : Ink.ivory)
            } else {
                Label("Practice", systemImage: "infinity")
                    .font(.arenaBold(16))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(Ink.mint)
            }
            if guide == nil {
                Spacer(minLength: 0)
                Button {
                    if session.secondsLeft == nil { send(.finishPractice) }
                    else { confirming = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Ink.secondary)
                        .frame(width: 58, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode == .solo ? "End round" : "Forfeit")
                .accessibilityIdentifier(mode == .solo ? "finish" : "forfeit")
            }
        }
        .frame(height: 48)
    }

    static func clockText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let remainder = seconds % 60
        return "\(minutes < 10 ? "0" : "")\(minutes):\(remainder < 10 ? "0" : "")\(remainder)"
    }

    private func scoreboard(now: ContinuousClock.Instant, width: CGFloat, compact: Bool) -> some View {
        let display = Int(session.motion.score.value(at: now).rounded())
        let count = session.round.found.count
        let scoreHeight: CGFloat = compact ? 102 : 129
        return VStack(spacing: 0) {
            ArenaCaption(text: "Score")
            Text(display.formatted())
                .font(.numerals(min(width * 0.26, compact ? 83 : 110), weight: .heavy))
                .tracking(-2)
                .minimumScaleFactor(guide == nil ? 0.55 : 0.35)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(width: width)
                .frame(minHeight: guide == nil ? scoreHeight : 40, maxHeight: scoreHeight)
                .accessibilityLabel("Score")
                .accessibilityValue("\(session.round.score)")
                .accessibilityIdentifier("score")
            Text(count == 1 ? "1 word found" : "\(count) words found")
                .font(.arenaBold(20).monospacedDigit())
                .foregroundStyle(Ink.secondary)
                .accessibilityIdentifier("wordCount")
            if mode == .live, let live {
                let name = Text(live.connectionLabel ?? live.friend.name)
                let totals = HStack(spacing: 9) {
                    Text("\(live.progress.score.formatted()) pts").font(.numerals(19))
                    Text(live.progress.count == 1 ? "1 word" : "\(live.progress.count) words")
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { name; totals }
                    VStack(spacing: 0) { name; totals }
                }
                .lineLimit(1).minimumScaleFactor(0.76)
                .foregroundStyle(Ink.mint)
                .font(.arenaBold(16))
                .frame(height: 44)
                .padding(.top, compact ? 4 : 14)
                .padding(.horizontal, 18)
            }
        }
        .background { TrackLines().frame(width: width, height: width * 0.86) }
    }

}
