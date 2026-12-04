import AeroBrowser
import SwiftUI

/// Started from main.swift, which first handles the bridge and headless modes.
struct AeroApp: App {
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
            // Nothing to make: texting Aero happens on the iPhone.
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .windowList) {
                Button("Hench") { appDelegate.showMain() }
                    .keyboardShortcut("0")
                // Where the person signs in to sites for Aero.
                Button("Hench’s Browser") { AeroBrowser.shared.show() }
            }
        }
    }
}
