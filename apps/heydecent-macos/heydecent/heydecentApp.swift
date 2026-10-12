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
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-selftest") {
            let suite = i + 1 < args.count ? args[i + 1] : "all"
            NSApp.setActivationPolicy(.accessory)
            Task {
                let ok = await SelfTest.run(suite)
                print(ok ? "SELFTEST OK" : "SELFTEST FAILED")
                exit(ok ? 0 : 1)
            }
            return
        }
        NSApp.setActivationPolicy(.regular)
        WindowRegistry.shared.setUp()
        InputMonitor.shared.start()
        AppState.shared.start()
        DemoScenes.applyLaunchArguments()
    }

    /// macOS quits the app after Screen Recording is allowed, and doesn't always reopen it.
    /// A detached shell waits for this process to exit, then opens the app again.
    func applicationWillTerminate(_ notification: Notification) {
        guard AppState.shared.relaunchOnQuit else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let app = AppState.shared
        if app.phase == .main { app.openHome(agentID: app.firstUnreadOrSuggestions) }
        return false
    }
}
