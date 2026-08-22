import AppKit
import DLNACore
import SwiftUI

enum ProcessDLNA {
    static let server = DLNAServer(port: 8080)
}

@main
struct MacDLNAServerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(appState)
        } label: {
            Image(systemName: appState.isRunning ? "play.tv.fill" : "play.tv")
                .symbolRenderingMode(.hierarchical)
                .help(appState.isRunning
                      ? "Mac DLNA Server — Active (\(appState.endpointLabel))"
                      : "Mac DLNA Server — Stopped")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessDLNA.server.stop()
    }
}
