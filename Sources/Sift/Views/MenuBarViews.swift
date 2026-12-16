import AppKit
import SiftCore
import SwiftUI

/// The panel under the menu bar icon: free space at a glance, and the way back into Sift.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let volume = model.volume {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(volume.availableBytes.formattedBytes)
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .contentTransition(.numericText())
                        Text("free").foregroundStyle(.secondary)
                        Spacer()
                    }
                    ProgressView(value: Double(volume.usedBytes), total: Double(max(volume.totalBytes, 1)))
                        .tint(volume.availableBytes < volume.totalBytes / 10 ? .orange : .accentColor)
                    Text("\(volume.usedBytes.formattedBytes) used of \(volume.totalBytes.formattedBytes)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if let developer = model.developer {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    shortcut("hammer.fill", .orange, "Developer",
                             "\(developer.bytes(for: .regenerable).formattedBytes) rebuilds on its own") {
                        open(.developer)
                    }
                    shortcut("doc.on.doc.fill", .teal, "Duplicates", duplicateText) { open(.duplicates) }
                    shortcut("square.grid.2x2.fill", .blue, "Applications", "\(model.apps.count) apps") { open(.apps) }
                }
            }

            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(status).lineLimit(1)
                    if let changes { Text(changes).lineLimit(1) }
                }
                .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.phase == .finished ? "Rescan" : "Scan") {
                    model.phase == .finished ? model.rescan() : model.startScan()
                }
                .disabled(model.phase == .scanning || model.refreshing)
            }
            HStack {
                Button("Open Sift") { open(nil) }
                    .buttonStyle(.glassProminent)
                Spacer()
                Button("Settings…", systemImage: "gear") {
                    NSApp.activate()
                    openSettings()
                }
                .labelStyle(.iconOnly)
                Button("Quit Sift", systemImage: "power") { NSApp.terminate(nil) }
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { model.refreshVolume() }
    }

    private var status: String {
        if model.phase == .scanning { return "Scanning…" }
        if model.refreshing { return "Refreshing…" }
        guard let date = model.lastScanDate else { return "Not scanned yet" }
        return "Scanned " + date.formatted(.relative(presentation: .named))
    }

    /// On its own line: next to the scan time it no longer fits the panel.
    private var changes: String? {
        guard model.phase == .finished, !model.refreshing, model.pendingChanges > 0 else { return nil }
        return model.pendingChanges == 1 ? "1 folder changed" : "\(model.pendingChanges.formatted()) folders changed"
    }

    private var duplicateText: String {
        switch model.duplicateSearch {
        case .idle: "Not searched yet"
        case .searching: "Comparing files…"
        case .found(let groups): "\(groups.reduce(0) { $0 + $1.reclaimableBytes }.formattedBytes) in \(groups.count) sets"
        }
    }

    private func shortcut(_ symbol: String, _ color: Color, _ title: String, _ detail: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SymbolTile(symbol: symbol, color: color, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Brings the main window forward, on a screen when one is given.
    private func open(_ route: Route?) {
        openWindow(id: "main")
        NSApp.activate()
        if let route { model.path = [route] }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBarExtra") private var showMenuBar = true
    @AppStorage("watchForChanges") private var watchForChanges = true
    @AppStorage("duplicateMinimumMB") private var duplicateMinimumMB = 1

    var body: some View {
        Form {
            Section {
                Toggle("Show Sift in the menu bar", isOn: $showMenuBar)
            } footer: {
                Text("Free space at a glance. Closing the window keeps Sift running there.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Watch for changes after a scan", isOn: $watchForChanges)
                    .onChange(of: watchForChanges) { _, on in if !on { model.stopWatching() } }
            } footer: {
                Text("Rescan then re-reads only the folders that changed, in seconds instead of a full scan. Uses FSEvents, the service Spotlight and Time Machine rely on. Takes effect from the next scan.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Ignore files smaller than", selection: $duplicateMinimumMB) {
                    Text("1 MB").tag(1)
                    Text("10 MB").tag(10)
                    Text("100 MB").tag(100)
                }
            } header: {
                Text("Duplicates")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
