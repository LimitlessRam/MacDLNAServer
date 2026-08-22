import AppKit
import Combine
import DLNACore
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var isRunning = false
    @Published var localIP: String = "—"
    @Published var port: UInt16 = 8080
    @Published var folderURL: URL?
    @Published var folderPath: String = "No folder selected"
    @Published var activityText: String = "Idle"
    @Published var streams: [StreamSession] = []
    @Published var errorMessage: String?
    @Published var launchAtLogin: Bool = false
    @Published var isBusy = false
    @Published var keepRunningWithLidClosed: Bool = false
    @Published var isOnACPower: Bool = SleepPrevention.onACPower()

    let server = ProcessDLNA.server
    private var openPanel: NSOpenPanel?
    private let sleepPrevention = SleepPrevention()
    private static let lidClosedKey = "com.macdlnaserver.keepRunningWithLidClosed"

    init() {
        if let restored = FolderBookmark.restore() {
            folderURL = restored
            folderPath = restored.path
            server.updateRootFolder(restored)
        }
        launchAtLogin = LaunchAtLogin.isEnabled
        keepRunningWithLidClosed = UserDefaults.standard.bool(forKey: Self.lidClosedKey)
        refreshNetwork()
        isOnACPower = SleepPrevention.onACPower()

        server.onActivityChange = { [weak self] sessions in
            Task { @MainActor in
                self?.streams = sessions
                if sessions.isEmpty {
                    self?.activityText = "Idle"
                } else {
                    self?.activityText = sessions
                        .map { "\($0.clientIP) ← \($0.filename)" }
                        .joined(separator: "\n")
                }
            }
        }
        server.onNetworkChange = { [weak self] ip in
            Task { @MainActor in
                self?.localIP = ip ?? "—"
                self?.port = self?.server.boundPort ?? 8080
            }
        }
    }

    var statusLabel: String {
        isRunning ? "Active" : "Stopped"
    }

    var endpointLabel: String {
        "\(localIP):\(port)"
    }

    func refreshNetwork() {
        localIP = LocalIPv4.primary() ?? "—"
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Share"
        panel.message = "Choose a folder to share with DLNA devices on your network"
        panel.directoryURL = folderURL ?? FileManager.default.homeDirectoryForCurrentUser
        // runModal() from a MenuBarExtra often never shows a window. begin() does.
        NSApp.activate(ignoringOtherApps: true)
        openPanel = panel
        panel.begin { [weak self] response in
            guard let self else { return }
            self.openPanel = nil
            guard response == .OK, let url = panel.url else { return }
            self.setFolder(url)
        }
    }

    func setFolder(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            errorMessage = "That drop is not a folder."
            return
        }
        folderURL?.stopAccessingSecurityScopedResource()
        _ = url.startAccessingSecurityScopedResource()
        folderURL = url
        folderPath = url.path
        FolderBookmark.save(url)
        server.updateRootFolder(url)
        errorMessage = nil
    }

    func toggleServer() {
        guard !isBusy else { return }
        if isRunning {
            stopServer()
        } else {
            Task { await startServer() }
        }
    }

    func startServer() async {
        guard let folderURL else {
            errorMessage = "Select a folder to share first."
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await server.start(rootFolder: folderURL)
            isRunning = true
            port = server.boundPort
            localIP = server.localIP ?? LocalIPv4.primary() ?? "—"
            syncSleepPrevention()
        } catch {
            server.stop()
            isRunning = false
            sleepPrevention.setEnabled(false)
            errorMessage = error.localizedDescription
        }
    }

    func stopServer() {
        sleepPrevention.setEnabled(false)
        server.stop()
        isRunning = false
        streams = []
        activityText = "Idle"
        refreshNetwork()
    }

    func setKeepRunningWithLidClosed(_ enabled: Bool) {
        keepRunningWithLidClosed = enabled
        UserDefaults.standard.set(enabled, forKey: Self.lidClosedKey)
        isOnACPower = SleepPrevention.onACPower()
        syncSleepPrevention()
    }

    private func syncSleepPrevention() {
        isOnACPower = SleepPrevention.onACPower()
        sleepPrevention.setEnabled(isRunning && keepRunningWithLidClosed)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.setEnabled(enabled)
            launchAtLogin = LaunchAtLogin.isEnabled
            errorMessage = nil
        } catch {
            launchAtLogin = LaunchAtLogin.isEnabled
            errorMessage = "Launch at Login requires the packaged app (not `swift run`): \(error.localizedDescription)"
        }
    }

    func quit() {
        stopServer()
        NSApp.terminate(nil)
    }
}
