//
//  heydecentApp.swift
//  heydecent
//
//  Created by MD Tanvir Ahamed Shah on 10/11/26.
//

import SwiftUI

@main
struct heydecentApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Every surface is a custom panel created by AppDelegate.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { AppState.shared.openSettings(.general) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {}
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        WindowRegistry.shared.setUp()
        InputMonitor.shared.start()
        AppState.shared.start()
        DemoScenes.applyLaunchArguments()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let app = AppState.shared
        if app.phase == .main { app.openHome(agentID: app.firstUnreadOrSuggestions) }
        return false
    }
}
