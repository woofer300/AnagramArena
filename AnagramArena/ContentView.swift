//
//  ContentView.swift
//  AnagramArena
//
//  Created by Chris Voon on 12/17/26.
//

import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage("letters") private var size = 7
    @AppStorage("percentile") private var position = 0.0
    @AppStorage("seconds") private var seconds = 60
    @AppStorage("sound") private var sound = true
    @AppStorage("haptics") private var haptics = true
    @State private var screen = Screen.home
    @State private var taps = 0
    @State private var accents = 0

    private enum Screen {
        case home
        case playing(PlaySession)
        case results(RoundResult)
    }

    var body: some View {
        ZStack {
            ArenaBackdrop()
            switch screen {
            case .home:
                HomeView(size: $size, position: $position, seconds: $seconds,
                         sound: $sound, haptics: $haptics, start: start)
            case .playing(let session):
                PlayView(session: session, feedback: feedback)
                    .onChange(of: session.round.end) { _, _ in end(session) }
            case .results(let result):
                ResultsView(result: result, request: BoardRequest(size: size, position: position),
                            start: start, home: { screen = .home })
            }
        }
        .foregroundStyle(Ink.ivory)
        .tint(Ink.lime)
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: taps)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.9), trigger: accents)
        .task(id: sound && phase != .background) {
            await GameAudio.shared.setActive(sound && phase != .background)
        }
        .onChange(of: phase) { _, phase in
            guard case .playing(let session) = screen else { return }
            if phase == .background {
                session.send(.forfeit)
                end(session)
            } else if phase == .active {
                session.refresh()
            }
        }
    }

    private func start(_ board: Board) {
        guard phase != .background else { screen = .home; return }
        if haptics { accents += 1 }
        screen = .playing(PlaySession(board: board, seconds: seconds > 0 ? seconds : nil))
    }

    private func end(_ session: PlaySession) {
        guard case .playing(let current) = screen, current === session else { return }
        if let result = session.round.result {
            feedback(.finish)
            screen = .results(result)
        } else if session.round.end == .forfeited {
            screen = .home
        }
    }

    private func feedback(_ cue: SoundCue) {
        if sound {
            let now = ContinuousClock.now
            Task { await GameAudio.shared.play(cue, requestedAt: now) }
        }
        if haptics {
            switch cue {
            case .score, .finish, .shuffle: accents += 1
            case .warning: break
            default: taps += 1
            }
        }
    }
}

#Preview {
    ContentView()
}
