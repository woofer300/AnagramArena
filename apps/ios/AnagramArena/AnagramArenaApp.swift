//
//  AnagramArenaApp.swift
//  AnagramArena
//
//  Created by Chris Voon on 12/17/26.
//

import SwiftUI

@main
struct AnagramArenaApp: App {
    @UIApplicationDelegateAdaptor(Notifications.self) private var notifications

    var body: some Scene {
        WindowGroup {
            ContentView(notifications: notifications)
        }
    }
}
