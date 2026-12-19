//
//  ContentView.swift
//  AnagramArena
//
//  Created by Chris Voon on 12/17/26.
//

import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            ArenaBackdrop().zIndex(-1)
            switch screen {
            case .home:
                HomeView(size: $size, position: $position, seconds: $seconds,
                         sound: $sound, haptics: $haptics, start: start)
            case .playing(let session):
                PlayView(session: session)
                    .disabled(session.round.end != nil)
                    .allowsHitTesting(session.round.end == nil)
                    .transition(.opacity)
                    .task(id: phase == .active ? session.resultsAt : nil) {
                        await showResults(for: session)
                    }
            case .results(let result):
                ResultsView(result: result, request: BoardRequest(size: size, position: position),
                            start: start, home: { screen = .home })
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 16)))
                    .zIndex(1)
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
            session.handleScene(phase)
        }
    }

    private func start(_ board: Board) {
        guard phase != .background else { screen = .home; return }
        if haptics { accents += 1 }
        screen = .playing(PlaySession(board: board, seconds: seconds > 0 ? seconds : nil,
                                      feedback: feedback))
    }

    private func showResults(for session: PlaySession) async {
        guard phase == .active, let time = session.resultsAt else { return }
        if time > .now {
            do { try await Task.sleep(until: time, clock: .continuous) }
            catch { return }
        }
        guard !Task.isCancelled, phase == .active, case .playing(let current) = screen, current === session,
              let result = session.round.result else { return }
        feedback(.finish)
        withAnimation(.easeInOut(duration: 0.32)) {
            screen = .results(result)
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
