import HenchBrowser
import SwiftUI

/// Started from main.swift, which first handles the bridge and headless modes.
struct HenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // The main window is managed by AppDelegate so the Dock icon can always reopen it.
        Settings { EmptyView() }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.showSetup() }
                    .keyboardShortcut(",")
            }
            CommandGroup(after: .appSettings) {
                Button("Pair iPhone…") { PairPhoneWindow.shared.show() }
            }
            // Nothing to make: texting Hench happens on the iPhone.
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .windowList) {
                Button("Hench") { appDelegate.showMain() }
                    .keyboardShortcut("0")
                // Where the person signs in to sites for Hench.
                Button("Hench’s Browser") { HenchBrowser.shared.show() }
            }
        }
    }
}
