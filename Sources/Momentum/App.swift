import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct MomentumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: Store
    @StateObject private var timer: FocusTimer

    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        _timer = StateObject(wrappedValue: FocusTimer(store: store))
    }

    var body: some Scene {
        Window("Momentum", id: "main") {
            ContentView()
                .environmentObject(store)
                .environmentObject(timer)
                .frame(minWidth: 1000, minHeight: 620)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Process Meeting Notes…") {
                    NotificationCenter.default.post(name: .openProcessNotes, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(store)
        }
    }
}
