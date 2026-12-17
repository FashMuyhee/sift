import SiftCore
import SwiftUI

// MARK: - All apps

struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var order = Order.size

    enum Order: String, CaseIterable {
        case size = "Size", lastUsed = "Last Used", name = "Name"
    }

    var body: some View {
        let apps = sorted(model.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) })
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(symbol: "square.grid.2x2.fill", color: .blue, title: "Applications",
                             subtitle: "Uninstall apps with the files they leave behind",
                             bytes: model.apps.reduce(0) { $0 + $1.totalBytes },
                             caption: "\(model.apps.count) apps")

                if !model.orphans.isEmpty {
                    NavigationRow(symbol: "shippingbox", color: .gray, title: "Leftovers from removed apps",
                                  subtitle: model.orphans.count == 1 ? "1 app you deleted left data behind"
                                      : "\(model.orphans.count) apps you deleted left data behind",
                                  bytes: model.orphans.reduce(0) { $0 + $1.bytes }, fraction: nil) {
                        model.path.append(.orphans)
                    }
                    .listPanel()
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .bottom) {
                        SectionHeader(title: "Installed", detail: "Apple's own apps aren't listed: macOS restores them.")
                        Spacer()
                        Picker("Sort by", selection: $order) {
                            ForEach(Order.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    if apps.isEmpty {
                        ContentUnavailableView.search(text: search).frame(maxWidth: .infinity)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(apps) { app in AppRow(app: app) }
                        }
                        .listPanel()
                    }
                }
            }
            .screenLayout()
        }
        .navigationTitle("Applications")
        .searchable(text: $search, placement: .toolbar, prompt: "Search apps")
    }

    private func sorted(_ apps: [InstalledApp]) -> [InstalledApp] {
        switch order {
        case .size: apps
        case .lastUsed: apps.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        case .name: apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    @State private var hovering = false

    var body: some View {
        Button {
            model.path.append(.app(app.path))
        } label: {
            HStack(spacing: 14) {
                Image(nsImage: Finder.icon(app.path)).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(app.totalBytes.formattedBytes).font(.headline.monospacedDigit())
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(12)
            .contentShape(.rect)
            .background(hovering ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let used = app.lastUsed {
            parts.append("Opened " + used.formatted(.relative(presentation: .named)))
        } else {
            parts.append("Never opened")
        }
        if app.leftoverBytes >= 1 << 20 { parts.append("\(app.leftoverBytes.formattedBytes) of data") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - One app

struct AppDetailView: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var leftovers: Set<String>?
    @State private var running = false

    var body: some View {
        ScrollView {
            if let app = model.app(at: path) {
                let chosen = leftovers ?? Set(app.leftovers.map(\.path))
                let bytes = app.appBytes + app.leftovers.filter { chosen.contains($0.path) }.reduce(0) { $0 + $1.bytes }
                VStack(alignment: .leading, spacing: 22) {
                    header(app)
                    uninstallCard(app, bytes: bytes, chosen: chosen)
                    if !app.leftovers.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            let all = Set(app.leftovers.map(\.path))
                            SectionHeaderBar(title: "Data it keeps",
                                             detail: "Settings, caches and documents saved in your Library. Untick anything you want to keep.") {
                                SelectAllButtons(allSelected: all.isSubset(of: chosen),
                                                 noneSelected: all.isDisjoint(with: chosen),
                                                 selectAll: { leftovers = all },
                                                 deselectAll: { leftovers = [] })
                            }
                            VStack(spacing: 0) {
                                ForEach(app.leftovers) { leftover in leftoverRow(leftover, chosen: chosen, app: app) }
                            }
                            .listPanel()
                        }
                    }
                }
                .screenLayout()
                .task(id: app.bundleID) {
                    while !Task.isCancelled {
                        running = model.isRunning(app)
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            } else {
                ContentUnavailableView("Uninstalled", systemImage: "checkmark.circle",
                                       description: Text("You can put it back from the Recent cleanups list."))
            }
        }
        .navigationTitle("Applications")
    }

    private func header(_ app: InstalledApp) -> some View {
        HStack(spacing: 18) {
            Image(nsImage: Finder.icon(app.path)).resizable().frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.system(size: 30, weight: .bold, design: .rounded))
                HStack(spacing: 8) {
                    if let version = app.version { Text("Version \(version)") }
                    if app.fromAppStore {
                        Label("App Store", systemImage: "bag").labelStyle(.titleAndIcon)
                    }
                }
                .foregroundStyle(.secondary)
                Text(app.bundleID).font(.caption.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                Text(app.totalBytes.formattedBytes).font(.system(size: 34, weight: .bold, design: .rounded))
                Text("\(app.appBytes.formattedBytes) app · \(app.leftoverBytes.formattedBytes) data")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func uninstallCard(_ app: InstalledApp, bytes: UInt64, chosen: Set<String>) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                if running {
                    Label("\(app.name) is open", systemImage: "exclamationmark.circle.fill").font(.headline)
                        .foregroundStyle(.orange)
                    Text("Quit it before uninstalling.").foregroundStyle(.secondary)
                } else {
                    Text("Uninstall \(app.name)").font(.headline)
                    Text("The app and the ticked data go to the Trash. You can put them back until it's emptied.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if running {
                Button("Quit \(app.name)") { model.quit(app) }
                    .controlSize(.large)
            }
            Button {
                model.uninstall(app, leftovers: chosen)
            } label: {
                Text("Uninstall · \(bytes.formattedBytes)").contentTransition(.numericText())
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(running)
        }
        .card()
    }

    private func leftoverRow(_ leftover: Leftover, chosen: Set<String>, app: InstalledApp) -> some View {
        HStack(spacing: 12) {
            Toggle("Include \(leftover.name)", isOn: Binding {
                chosen.contains(leftover.path)
            } set: { on in
                var next = chosen
                if on { next.insert(leftover.path) } else { next.remove(leftover.path) }
                leftovers = next
            })
            .toggleStyle(.checkbox)
            .labelsHidden()
            Image(nsImage: Finder.icon(leftover.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(leftover.place).font(.headline)
                Text(Finder.display(leftover.path)).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(leftover.bytes.formattedBytes).monospacedDigit()
            Button("Show in Finder", systemImage: "magnifyingglass") { Finder.reveal(leftover.path) }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(12)
    }
}

// MARK: - Leftovers of removed apps

struct OrphansView: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: Set<String> = []

    var body: some View {
        let picked = model.orphans.filter { chosen.contains($0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(symbol: "shippingbox.fill", color: .gray, title: "Leftovers",
                             subtitle: "Data from apps that are no longer on this Mac",
                             bytes: model.orphans.isEmpty ? nil : model.orphans.reduce(0) { $0 + $1.bytes },
                             caption: picked.isEmpty ? "None selected"
                                 : "\(picked.reduce(0) { $0 + $1.bytes }.formattedBytes) selected")
                if model.orphans.isEmpty {
                    ContentUnavailableView("No leftovers", systemImage: "checkmark.circle",
                                           description: Text("Nothing is left from apps you removed."))
                        .frame(maxWidth: .infinity)
                        .card()
                } else {
                    let all = Set(model.orphans.map(\.id))
                    HStack(alignment: .center, spacing: 12) {
                        Label("Nothing is ticked for you: an app installed somewhere Sift can't see may still use this data.",
                              systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        SelectAllButtons(allSelected: all.isSubset(of: chosen),
                                         noneSelected: all.isDisjoint(with: chosen),
                                         selectAll: { chosen = all },
                                         deselectAll: { chosen = [] })
                    }
                    VStack(spacing: 0) {
                        ForEach(model.orphans) { group in
                            HStack(spacing: 12) {
                                Toggle("Select \(group.bundleID)", isOn: Binding {
                                    chosen.contains(group.id)
                                } set: { on in
                                    if on { chosen.insert(group.id) } else { chosen.remove(group.id) }
                                })
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.bundleID).font(.headline.monospaced()).lineLimit(1)
                                    Text(group.leftovers.map(\.place).joined(separator: ", "))
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text(group.bytes.formattedBytes).monospacedDigit()
                                Button("Show in Finder", systemImage: "magnifyingglass") {
                                    Finder.reveal(group.leftovers[0].path)
                                }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            .padding(12)
                        }
                    }
                    .listPanel()
                }
            }
            .screenLayout()
        }
        .navigationTitle("Leftovers")
        .toolbar {
            if !model.orphans.isEmpty {
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.removeOrphans(picked)
                        chosen = []
                    } label: {
                        Label("Move \(picked.count) to Trash", systemImage: "trash").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(picked.isEmpty)
                }
            }
        }
    }
}

// MARK: - Home screen entry points

/// Duplicates and Applications, under the Developer card on the home screen.
struct MoreTools: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "More ways to free space", detail: "Each opens its own screen.")
            VStack(spacing: 0) {
                NavigationRow(symbol: "doc.on.doc.fill", color: .teal, title: "Duplicates",
                              subtitle: duplicateSubtitle, bytes: duplicateBytes, fraction: nil) {
                    model.path.append(.duplicates)
                }
                Divider().padding(.leading, 64)
                NavigationRow(symbol: "square.grid.2x2.fill", color: .blue, title: "Applications",
                              subtitle: "Uninstall \(model.apps.count) apps with the data they leave behind",
                              bytes: model.apps.reduce(0) { $0 + $1.totalBytes }, fraction: nil) {
                    model.path.append(.apps)
                }
            }
            .listPanel()
        }
    }

    /// No figure until a search has found something to measure.
    private var duplicateBytes: UInt64? {
        guard case .found = model.duplicateSearch else { return nil }
        return model.duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    private var duplicateSubtitle: String {
        switch model.duplicateSearch {
        case .idle: "Find identical files in your folders"
        case .searching: "Comparing files…"
        case .found(let groups): groups.isEmpty ? "No duplicates found" : "\(groups.count) sets of identical files"
        }
    }
}
