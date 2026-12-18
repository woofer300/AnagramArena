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
    @State private var screen = Screen.home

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
                HomeView(size: $size, position: $position, seconds: $seconds, start: start)
            case .playing(let session):
                PlayView(session: session)
                    .onChange(of: session.round.end) { _, _ in end(session) }
            case .results(let result):
                ResultsView(result: result, request: BoardRequest(size: size, position: position),
                            start: start, home: { screen = .home })
            }
        }
        .foregroundStyle(Ink.ivory)
        .tint(Ink.lime)
        .preferredColorScheme(.dark)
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
        screen = .playing(PlaySession(board: board, seconds: seconds > 0 ? seconds : nil))
    }

    private func end(_ session: PlaySession) {
        guard case .playing(let current) = screen, current === session else { return }
        if let result = session.round.result {
            screen = .results(result)
        } else if session.round.end == .forfeited {
            screen = .home
        }
    }
}

#Preview {
    ContentView()
}
