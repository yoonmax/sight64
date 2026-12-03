// sight64 macOS developer harness.
//
// Runs the same Sight64Core + Sight64UI code as the iOS app on a Mac, so the
// interface, the vision pipeline and Stockfish can be exercised without an
// iPhone or Xcode. Meta glasses are unavailable here (the SDK is iOS-only).

import AppKit
import SwiftUI
import Sight64Core
import Sight64UI

@main
struct Sight64MacApp: App {
    @State private var session = SessionController()

    init() {
        let args = CommandLine.arguments
        if args.contains("--icon") {
            MainActor.assumeIsolated { Snapshotter.renderIcon(arguments: args) }
            exit(0)
        }
        if args.contains("--snapshot") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in
                await Snapshotter.run(arguments: args)
                exit(0)
            }
            return
        }
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("sight64") {
            RootView(session: session)
                .frame(minWidth: 430, idealWidth: 460, minHeight: 820, idealHeight: 900)
        }
        .windowResizability(.contentMinSize)
    }
}
