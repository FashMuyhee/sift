import SiftCore
import SwiftUI

// MARK: - Risk presentation

extension Risk {
    var title: String {
        switch self {
        case .regenerable: "Regenerable"
        case .review: "Review"
        case .careful: "Careful"
        }
    }

    var explanation: String {
        switch self {
        case .regenerable: "Rebuilds or re-downloads on its own"
        case .review: "Comes back, but costs time or may hold something you want"
        case .careful: "Holds data that won't come back"
        }
    }

    var symbol: String {
        switch self {
        case .regenerable: "arrow.triangle.2.circlepath"
        case .review: "eye"
        case .careful: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .regenerable: .green
        case .review: .orange
        case .careful: .red
        }
    }
}

/// Risk shown with an icon and a word, never by color alone.
struct RiskBadge: View {
    let risk: Risk

    var body: some View {
        Label(risk.title, systemImage: risk.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(risk.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(risk.color.opacity(0.14), in: .capsule)
            .help(risk.explanation)
    }
}

// MARK: - Spotlight on the home screen

/// The entry point to developer cleanup, shown on the home screen and the Developer category.
struct DeveloperSpotlight: View {
    @Environment(AppModel.self) private var model
    let report: DeveloperReport

    var body: some View {
        Button {
            model.path.append(.developer)
        } label: {
            HStack(spacing: 18) {
                SymbolTile(symbol: "hammer.fill", color: .orange, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Developer Cleanup").font(.title2.bold())
                    Text("\(report.bytes(for: .regenerable).formattedBytes) rebuilds on its own, out of \(report.totalBytes.formattedBytes) in Xcode, simulators, Android, JavaScript and your projects.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        ForEach(Risk.allCases, id: \.self) { risk in
                            Label(report.bytes(for: risk).formattedBytes, systemImage: risk.symbol)
                                .foregroundStyle(risk.color)
                                .font(.callout.weight(.medium).monospacedDigit())
                                .help("\(risk.title): \(risk.explanation)")
                        }
                    }
                    .padding(.top, 4)
                }
                Spacer(minLength: 12)
                Image(systemName: "chevron.right").font(.title3.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .card()
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.orange.opacity(0.35), lineWidth: 1)
        }
    }
}

// MARK: - Review button (toolbar of every developer screen)

struct ReviewToolbar: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                let bytes = model.selectedBytes()
                Button {
                    model.showingReview = true
                } label: {
                    Label(bytes > 0 ? "Review \(bytes.formattedBytes)" : "Review Selection", systemImage: "checklist")
                        .labelStyle(.titleAndIcon)
                        .contentTransition(.numericText())
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}

extension View {
    func reviewToolbar() -> some View { modifier(ReviewToolbar()) }
}

// MARK: - Developer screen

struct DeveloperView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            if let report = model.developer {
                VStack(alignment: .leading, spacing: 22) {
                    ScreenHeader(symbol: "hammer.fill", color: .orange, title: "Developer",
                                 subtitle: "Build data, simulators, SDKs and package caches",
                                 bytes: report.totalBytes,
                                 caption: "\(model.selectedBytes().formattedBytes) selected")
                    riskTiles(report)
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "By tool", detail: "Open a tool to choose what to clean.")
                        VStack(spacing: 0) {
                            ForEach(Array(report.groups.enumerated()), id: \.element.group) { index, entry in
                                if index > 0 { Divider().padding(.leading, 64) }
                                NavigationRow(
                                    symbol: entry.group.symbol, color: .orange, title: entry.group.title,
                                    subtitle: entry.group.blurb, bytes: entry.bytes,
                                    fraction: Double(entry.bytes) / Double(max(report.totalBytes, 1))
                                ) {
                                    model.path.append(.devGroup(entry.group))
                                } trailing: {
                                    SelectedCaption(bytes: model.selectedBytes(in: entry.group))
                                }
                            }
                        }
                        .listPanel()
                    }
                    RecentCleanups()
                }
                .screenLayout()
            }
        }
        .navigationTitle("Developer")
        .reviewToolbar()
    }

    private func riskTiles(_ report: DeveloperReport) -> some View {
        HStack(spacing: 12) {
            ForEach(Risk.allCases, id: \.self) { risk in
                VStack(alignment: .leading, spacing: 6) {
                    Label(risk.title, systemImage: risk.symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(risk.color)
                    Text(report.bytes(for: risk).formattedBytes)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    Text(risk.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(risk.color.opacity(0.08), in: .rect(cornerRadius: 18, style: .continuous))
            }
        }
    }
}

private struct SelectedCaption: View {
    let bytes: UInt64

    var body: some View {
        if bytes > 0 {
            Text("\(bytes.formattedBytes) selected")
                .font(.caption.weight(.medium))
                .foregroundStyle(.tint)
        }
    }
}

// MARK: - One tool (group)

struct DevGroupView: View {
    @Environment(AppModel.self) private var model
    let group: DevGroup

    var body: some View {
        let targets = model.developer?.groups.first { $0.group == group }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(symbol: group.symbol, color: .orange, title: group.title, subtitle: group.blurb,
                             bytes: targets?.bytes ?? 0,
                             caption: "\(model.selectedBytes(in: group).formattedBytes) selected")
                let items = targets?.targets ?? []
                SectionHeaderBar(title: "\(items.count) items", detail: "Tick what to clean, or open an item to see inside.") {
                    DevSelectAllButtons(targets: items)
                }
                VStack(spacing: 2) {
                    ForEach(targets?.targets ?? []) { target in
                        TargetRow(target: target)
                    }
                }
                .listPanel()
            }
            .screenLayout()
        }
        .navigationTitle(group.title)
        .reviewToolbar()
    }
}

/// A selectable item. Containers use a mixed-state checkbox over their children.
/// The row itself opens the item's screen.
private struct TargetRow: View {
    @Environment(AppModel.self) private var model
    let target: DevTarget
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            SelectionBox(target: target)
            Button {
                model.path.append(.devTarget(target.id))
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(target.title).font(.headline).lineLimit(1)
                        if let detail = target.detail {
                            Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    RiskBadge(risk: target.maxRisk)
                    Text(target.bytes.formattedBytes)
                        .font(.headline.monospacedDigit())
                        .frame(minWidth: 80, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 14, style: .continuous))
        .onHover { hovering = $0 }
    }
}

/// Checkbox for a leaf, or a mixed-state checkbox for a container's leaves.
struct SelectionBox: View {
    @Environment(AppModel.self) private var model
    let target: DevTarget

    var body: some View {
        Group {
            if target.isContainer {
                Toggle(sources: target.leaves.map { model.isSelected($0.id) }, isOn: \.self) {
                    Text("Select \(target.title)")
                }
            } else {
                Toggle("Select \(target.title)", isOn: model.isSelected(target.id))
            }
        }
        .toggleStyle(.checkbox)
        .labelsHidden()
    }
}

/// The select pair over developer items, counted by their leaves.
private struct DevSelectAllButtons: View {
    @Environment(AppModel.self) private var model
    let targets: [DevTarget]

    var body: some View {
        let ids = targets.flatMap(\.leaves).map(\.id)
        SelectAllButtons(allSelected: ids.allSatisfy(model.devSelection.contains),
                         noneSelected: !ids.contains(where: model.devSelection.contains),
                         selectAll: { model.setSelection(targets, to: true) },
                         deselectAll: { model.setSelection(targets, to: false) })
    }
}

// MARK: - One item

struct DevTargetView: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        ScrollView {
            if let target = model.devTarget(id) {
                VStack(alignment: .leading, spacing: 20) {
                    ScreenHeader(symbol: target.group.symbol, color: target.maxRisk.color, title: target.title,
                                 subtitle: target.detail ?? target.group.title, bytes: target.bytes,
                                 caption: "\(model.selectedBytes(in: target).formattedBytes) selected")
                    explainer(target)
                    if target.isContainer {
                        children(target)
                    } else {
                        VStack(spacing: 2) { LeafRow(target: target) }.listPanel()
                    }
                }
                .screenLayout()
            }
        }
        .navigationTitle(model.devTarget(id)?.title ?? "")
        .reviewToolbar()
    }

    private func explainer(_ target: DevTarget) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                RiskBadge(risk: target.maxRisk)
                Text(target.maxRisk.explanation).foregroundStyle(.secondary)
            }
            Labeled(symbol: "info.circle", title: "What it is", text: target.about)
            Labeled(symbol: "arrow.uturn.backward.circle", title: "If you remove it", text: target.recovery)
            if let command = target.command {
                HStack(spacing: 10) {
                    Image(systemName: "terminal").foregroundStyle(.secondary)
                    Text(command).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc") { Finder.copy(command) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Copy command")
                }
                .padding(12)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
            }
        }
        .card()
    }

    private func children(_ target: DevTarget) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeaderBar(title: "\(target.children.count) items", detail: "Largest first.") {
                DevSelectAllButtons(targets: [target])
            }
            VStack(spacing: 2) {
                ForEach(target.children) { child in
                    if child.isContainer {
                        TargetRow(target: child)
                    } else {
                        LeafRow(target: child)
                    }
                }
            }
            .listPanel()
        }
    }
}

private struct Labeled: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A removable path set: checkbox, Finder icon, size, and Show in Finder.
private struct LeafRow: View {
    @Environment(AppModel.self) private var model
    let target: DevTarget
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            SelectionBox(target: target)
            Image(nsImage: Finder.icon(target.paths.first ?? "/"))
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(target.title).lineLimit(1)
                Text(target.detail ?? Finder.display(target.paths.first ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            RiskBadge(risk: target.risk)
            Text(target.bytes.formattedBytes)
                .monospacedDigit()
                .frame(minWidth: 80, alignment: .trailing)
            Button("Show in Finder", systemImage: "magnifyingglass") {
                Finder.reveal(target.paths.first { FileManager.default.fileExists(atPath: $0) } ?? target.paths[0])
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0.4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(.rect)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 12, style: .continuous))
        .onHover { hovering = $0 }
        .onTapGesture { model.isSelected(target.id).wrappedValue.toggle() }
        .contextMenu {
            Button("Show in Finder") { Finder.reveal(target.paths[0]) }
            Button("Copy Path") { Finder.copy(target.paths[0]) }
        }
    }
}

