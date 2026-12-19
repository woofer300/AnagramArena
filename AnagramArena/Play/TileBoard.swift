import SwiftUI
import UIKit

struct TileBoard: View {
    let round: Round
    let motion: PlayMotion
    let width: CGFloat
    let compact: Bool
    let send: (Round.Action) -> Void
    var highlight: Tutorial.Target?
    var playbackTime: ContinuousClock.Instant?
    var playbackHeight: CGFloat = 58
    var dual = false

    private var feedbackGap: CGFloat {
        playbackTime == nil ? (compact ? 37 : 41) : (dual ? 33 : 74)
    }
    private var pitch: CGFloat { width / CGFloat(round.board.letters.count) }
    private var keyWidth: CGFloat { pitch - (pitch < 52 ? 4 : 5) }
    private var keyHeight: CGFloat { playbackTime != nil ? playbackHeight : min(compact ? 61 : 79, pitch * 0.68 + 34) }
    private var rowPitch: CGFloat { keyHeight + (playbackTime != nil ? 6 : compact ? 10 : 13) }
    private var radius: CGFloat { min(13, pitch * 0.23) }

    var body: some View {
        VStack(spacing: 0) {
            if playbackTime == nil { submit }
            ZStack {
                ForEach(round.homes.indices, id: \.self) { column in
                    slot(.word(column), column: column, row: 0)
                    slot(.bank(column), column: column, row: 1)
                }
                if let playbackTime {
                    feedback(at: playbackTime)
                    artwork(at: playbackTime)
                } else {
                    MotionFrames(through: motion.feedbackEnd) { time in feedback(at: time) }
                    MotionFrames(through: motion.tilesEnd) { time in artwork(at: time) }
                }
            }
            .frame(width: width, height: rowPitch * 2)
            .padding(.top, feedbackGap)
        }
    }

    private func feedback(at time: ContinuousClock.Instant) -> some View {
        let size: CGFloat = playbackTime == nil ? 19 : (dual ? 15 : 18)
        let start = rowPitch / 2
        let travel = start + feedbackGap - size - 2
        let visible = motion.messages.prefix { $0.progress(at: time) < 1 }
        // Share the available rise so a rapid burst never pushes a line into Submit.
        let older = CGFloat(max(0, visible.count - 1))
        let stagger = min(size + 4, travel / (older + 0.5))
        return ZStack {
            ForEach(visible.enumerated(), id: \.element.id) { index, message in
                let age = message.progress(at: time)
                let rise = (travel - older * stagger) * message.rise(at: time)
                Text(message.submission.message)
                    .font(.arenaBold(size))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(feedbackColor(message.submission.verdict))
                    .shadow(color: Ink.deep, radius: 2)
                    .frame(width: width - 4)
                    .position(x: width / 2, y: start - rise - CGFloat(index) * stagger)
                    .opacity(1 - age * age)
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

    private func artwork(at time: ContinuousClock.Instant) -> some View {
        ZStack {
            ForEach(round.board.letters.indices, id: \.self) { id in
                let flight = motion.flights[id]
                let point = flight.position(at: time)
                let selected = round.selection.contains(id)
                LetterTile(letter: round.board.letters[id], selected: selected,
                           width: keyWidth, height: keyHeight, radius: radius)
                    .tutorialHighlight(highlight == .tile(id), radius: radius, pointer: !selected)
                    .position(center(column: point.x, row: point.y))
                    .zIndex(point == flight.destination ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func center(column: CGFloat, row: CGFloat) -> CGPoint {
        CGPoint(x: (column + 0.5) * pitch, y: (row + 0.5) * rowPitch)
    }

    private var submit: some View {
        let tone: KeyTone = round.canSubmit ? .lime : .disabled
        return ZStack {
            KeyFace(tone: tone, radius: 19, depth: 5)
            Text(round.end == .timeUp ? "Time\u{2019}s up" : "Submit")
                .font(.arenaBold(24))
                .foregroundStyle(round.end == .timeUp ? Ink.ivory : tone.text)
                .padding(.bottom, 5)
                .accessibilityHidden(round.end != .timeUp)
            if round.end != .timeUp {
                TapTarget(label: "Submit", identifier: "submit", enabled: round.canSubmit) { send(.submit) }
            }
        }
        .frame(width: width * 0.93, height: compact ? 56 : 63)
        .tutorialHighlight(highlight == .submit, radius: 19)
    }

    private func slot(_ slot: Round.Slot, column: Int, row: Int) -> some View {
        let id = round.tile(at: slot)
        let name = row == 0 ? "Word" : "Bank"
        let label = id.map { "\(round.board.letters[$0]), \(name) \(column + 1)" }
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            shape.fill(.black.opacity(row == 0 ? 0.31 : 0.18))
                .overlay { shape.strokeBorder(row == 0 ? Ink.edge : Ink.surface, lineWidth: 1.4) }
                .frame(width: keyWidth, height: keyHeight)
            if row == 0 {
                Capsule().fill(Ink.edge).frame(width: keyWidth * 0.31, height: 3)
                    .offset(y: keyHeight * 0.24)
            }
            if playbackTime == nil {
                TapTarget(label: label, identifier: "\(name.lowercased()).\(column)") {
                    send(.tap(slot))
                }
            }
        }
        .frame(width: pitch, height: rowPitch)
        .position(center(column: CGFloat(column), row: CGFloat(row)))
    }
}

struct LetterTile: View {
    let letter: Character
    let selected: Bool
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat

    var body: some View {
        ZStack {
            KeyFace(tone: selected ? .lime : .ivory, radius: radius, depth: 5)
            Text(String(letter))
                .font(.arenaBold(min(width * 0.76, height * 0.58)))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(Ink.deep)
                .padding(.bottom, 4)
        }
        .frame(width: width, height: height)
    }
}

/// Stationary contact areas include the gutters. Each finger acts on touch-down
/// once; moving over other tiles does nothing. The engine checks availability
/// synchronously, even if UIKit hasn't rendered the new labels or traits yet.
private struct TapTarget: UIViewRepresentable {
    let label: String?
    let identifier: String
    var enabled = true
    let action: () -> Void

    func makeUIView(context: Context) -> ContactView {
        let view = ContactView()
        view.isMultipleTouchEnabled = true
        return view
    }

    func updateUIView(_ view: ContactView, context: Context) {
        view.action = action
        view.isAccessibilityElement = label != nil
        view.accessibilityElementsHidden = label == nil
        view.accessibilityLabel = label
        view.accessibilityIdentifier = label == nil ? nil : identifier
        view.accessibilityTraits = label == nil ? [] : (enabled ? .button : [.button, .notEnabled])
    }

    final class ContactView: UIView {
        var action: (() -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for _ in touches { action?() }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}

        override func accessibilityActivate() -> Bool {
            guard !accessibilityTraits.contains(.notEnabled) else { return false }
            action?()
            return true
        }
    }
}
