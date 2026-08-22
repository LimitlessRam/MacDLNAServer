import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MenuBarView: View {
    @EnvironmentObject private var appState: AppState
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            folderSection
            Divider()
            activitySection
            Divider()
            controls
            if let error = appState.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 360)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: appState.isRunning ? "play.tv.fill" : "play.tv")
                .font(.title2)
                .foregroundStyle(appState.isRunning ? Color.green : Color.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text("Mac DLNA Server")
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.isRunning ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text(appState.statusLabel)
                        .font(.subheadline.weight(.medium))
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(appState.endpointLabel)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Shared Folder")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(appState.folderPath)
                .font(.caption.monospaced())
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Button("Change Folder…") {
                    appState.chooseFolder()
                }
                .disabled(appState.isBusy)
                Spacer()
            }

            dropZone
        }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(
                dropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: [6, 4])
            )
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(dropTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
            )
            .overlay {
                VStack(spacing: 4) {
                    Image(systemName: "folder.badge.plus")
                    Text("Drop a folder to share")
                        .font(.caption)
                }
                .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary)
            }
            .frame(height: 64)
            .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
                handleDrop(providers)
            }
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Streaming")
                .font(.caption)
                .foregroundStyle(.secondary)

            if appState.streams.isEmpty {
                Label("Idle", systemImage: "pause.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(appState.streams) { stream in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(stream.filename)
                                .font(.callout)
                                .lineLimit(1)
                            Text(stream.clientIP)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.15), value: appState.streams.count)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(appState.isRunning ? "Stop Server" : "Start Server", isOn: Binding(
                get: { appState.isRunning },
                set: { wantsRunning in
                    if wantsRunning != appState.isRunning {
                        appState.toggleServer()
                    }
                }
            ))
            .toggleStyle(.switch)
            .disabled(appState.isBusy)

            Toggle("Keep running with lid closed", isOn: Binding(
                get: { appState.keepRunningWithLidClosed },
                set: { appState.setKeepRunningWithLidClosed($0) }
            ))
            .toggleStyle(.switch)

            if appState.keepRunningWithLidClosed {
                Text(appState.isOnACPower
                     ? "The Mac stays awake so the TV can keep streaming after you close the lid. Plug in the power adapter."
                     : "Plug in the power adapter. macOS will still sleep on battery when the lid closes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Launch at Login", isOn: Binding(
                get: { appState.launchAtLogin },
                set: { appState.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("Quit") {
                    appState.quit()
                }
                .keyboardShortcut("q")
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let nsurl = item as? URL {
                url = nsurl
            } else if let raw = item as? String {
                url = URL(fileURLWithPath: raw)
            } else {
                url = nil
            }
            guard let url else { return }
            DispatchQueue.main.async {
                appState.setFolder(url)
            }
        }
        return true
    }
}
