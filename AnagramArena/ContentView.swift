//
//  ContentView.swift
//  AnagramArena
//
//  Created by Chris Voon on 12/17/26.
//

import CloudKit
import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arena = Arena()

    var body: some View {
        @Bindable var center = arena.center
        ZStack {
            ArenaBackdrop().zIndex(-1)
            switch arena.screen {
            case .tutorial(let welcome):
                TutorialView(showWelcome: welcome)
            case .menu:
                TabView(selection: $arena.tab) {
                    Tab("Home", systemImage: "house.fill", value: Arena.Tab.home) {
                        HomeView()
                    }
                    .badge(arena.badge)
                    Tab("Friends", systemImage: "person.2.fill", value: Arena.Tab.friends) {
                        if let player = arena.friendProfile { RivalryView(friend: player) }
                        else { FriendsView() }
                    }
                    Tab("Career", systemImage: "chart.bar.fill", value: Arena.Tab.career) {
                        CareerView()
                    }
                }
                .id(arena.store?.scope)
                .sensoryFeedback(.selection, trigger: arena.tab) { _, _ in arena.preferences.haptics }
            case .setup(let setup):
                SetupView(setup: setup)
            case .online:
                OnlineView()
            case .turn(let id):
                TurnView(id: id)
            case .lobby(let room):
                LiveLobby(room: room)
            case .playing(let session):
                PlayView(session: session, mode: arena.current?.record.plan.mode ?? .solo, live: arena.live)
                    .disabled(session.round.end != nil)
                    .allowsHitTesting(session.round.end == nil)
                    .transition(.opacity)
                    .task(id: phase == .active ? session.resultsAt : nil) {
                        await showResults(for: session)
                    }
            case .results(let match, let board):
                ResultsView(match: match, board: board)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 16)))
                    .zIndex(1)
            }
        }
        .environment(arena)
        .foregroundStyle(Ink.ivory)
        .tint(Ink.lime)
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: arena.taps)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.9), trigger: arena.accents)
        .task { arena.launch() }
        .sheet(item: $center.sheet) { sheet in sheet }
        .onChange(of: arena.store?.revision, initial: true) {
            arena.reloadRows()
            arena.cloud.request(arena, delay: .seconds(1))
        }
        .onChange(of: arena.preferences.state) {
            if arena.preferences.needsUpload { arena.cloud.request(arena, delay: .seconds(1)) }
        }
        .task(id: arena.canSyncArchive) {
            guard arena.canSyncArchive else { arena.cloud.stop(); return }
            while !Task.isCancelled {
                arena.cloud.request(arena)
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                if !arena.matchNotes.isEmpty || arena.activeMatches.contains(where: \.needsTurnRefresh)
                    || (try? arena.store?.challengeWork().isEmpty) == false {
                    await arena.sync()
                }
            }
        }
        .onChange(of: arena.cloud.profiles.account) { _, account in
            // Game Center may sign in before the first iCloud profile check.
            if account != nil, arena.turns != nil { Task { await arena.sync() } }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                arena.cloud.stop(accountChange: true)
                arena.accountChanged(arena.center.player)
                arena.cloud.request(arena)
            }
        }
        .task(id: arena.preferences.sound && phase != .background) {
            await GameAudio.shared.setActive(arena.preferences.sound && phase != .background)
        }
        .onChange(of: phase, initial: true) { _, phase in
            arena.foreground = phase == .active
            if case .playing(let session) = arena.screen { session.handleScene(phase) }
            if phase == .background, case .lobby(let room) = arena.screen {
                room.cancel()
                arena.home()
            }
            if phase == .active {
                arena.retrySaves()
                arena.routeIfPossible()
                Task { await arena.sync() }
            }
        }
        .alert("Anagram Arena", isPresented: Binding(get: { arena.issue != nil }, set: { if !$0 { arena.issue = nil } })) {
            Button("OK") { arena.retrySaves() }
        } message: {
            Text(arena.issue ?? "")
        }
    }

    private func showResults(for session: PlaySession) async {
        guard phase == .active, let time = session.resultsAt else { return }
        if time > .now {
            do { try await Task.sleep(until: time, clock: .continuous) }
            catch { return }
        }
        guard !Task.isCancelled, phase == .active, case .playing(let current) = arena.screen, current === session,
              let match = arena.current, match.record.canReview else { return }
        arena.feedback(.finish)
        withAnimation(.easeInOut(duration: 0.32)) {
            arena.screen = .results(match, session.round.board)
        }
    }
}

#Preview {
    ContentView()
}
