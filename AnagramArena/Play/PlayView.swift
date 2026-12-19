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
    var mode: GameMode = .solo
    var live: LiveRoom?
    @State private var confirming = false

    var body: some View {
        GeometryReader { proxy in
            let width = min(520, proxy.size.width)
            let height = proxy.size.height
            let compact = height < 680
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 20)
                    .padding(.top, compact ? 8 : 16)
                MotionFrames(through: session.motion.feedbackEnd) { now in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        scoreboard(now: now, width: width, compact: compact)
                        Spacer(minLength: 0)
                        FeedbackLayer(messages: session.motion.messages, now: now)
                            .frame(height: min(150, height * 0.18))
                    }
                }
                TileBoard(round: session.round, motion: session.motion,
                          width: width - 20, compact: compact, send: send)
                    .padding(.bottom, max(24, height * 0.067))
            }
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity)
        }
        .task { await session.countDown() }
        .confirmationDialog("Leaving forfeits this round. The clock is still running.", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("Forfeit round", role: .destructive) { send(.forfeit) }
        }
        .onChange(of: session.secondsLeft, initial: true) { _, seconds in
            if let seconds, (1...3).contains(seconds) { session.feedback(.warning) }
        }
    }

    private func send(_ action: Round.Action) {
        session.send(action)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { send(.shuffle) } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 23, weight: .bold))
                    .frame(width: 58, height: 48)
                    .background { KeyFace(tone: .dark, radius: 16, depth: 3) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Shuffle")
            .accessibilityIdentifier("shuffle")
            Button { send(.clear) } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 44, height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear word")
            .disabled(session.round.selection.isEmpty)
            if mode != .solo {
                Button { confirming = true } label: {
                    Image(systemName: "flag").frame(width: 38, height: 48)
                }.buttonStyle(.plain).accessibilityLabel("Forfeit")
            }
            Spacer(minLength: 0)
            if let seconds = session.secondsLeft {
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
                Spacer(minLength: 0)
                Button("Finish") { send(.finishPractice) }
                    .buttonStyle(KeyStyle(tone: .dark, height: 48, radius: 16, depth: 3))
                    .frame(width: 96)
                    .accessibilityIdentifier("finish")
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
        return VStack(spacing: 0) {
            ArenaCaption(text: "Score")
            Text(display.formatted())
                .font(.numerals(min(width * 0.26, compact ? 83 : 110), weight: .heavy))
                .tracking(-2)
                .minimumScaleFactor(0.55)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(width: width, height: compact ? 102 : 129)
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

struct FeedbackLayer: View {
    let messages: [FloatingMessage]
    let now: ContinuousClock.Instant
    var size: CGFloat = 19

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            ZStack {
                ForEach(messages) { message in
                    let age = message.progress(at: now)
                    if age < 1 {
                        let index = messages[0].id - message.id
                        let dy = CGFloat(index) * min(31, height * 0.4 / CGFloat(max(1, messages.count - 1)))
                        Text(message.submission.message)
                            .font(.arenaBold(size))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(feedbackColor(message.submission.verdict))
                            .frame(width: geometry.size.width - 24)
                            .position(x: geometry.size.width / 2,
                                      y: height * (0.8 - age * 0.35) - dy)
                            .opacity(1 - age * age)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func feedbackColor(_ verdict: Submission.Verdict) -> Color {
        switch verdict {
        case .scored: Ink.lime
        case .duplicate: Ink.mint
        case .invalid: Ink.coral
        }
    }
}
