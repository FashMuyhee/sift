import AppKit
import SiftCore
import SwiftUI

extension StorageCategory {
    var color: Color {
        switch self {
        case .apps: .blue
        case .developer: .orange
        case .movies: .purple
        case .images: .pink
        case .music: .red
        case .documents: .teal
        case .archives: .brown
        case .caches: .yellow
        case .systemData: .gray
        case .cloud: .cyan
        case .trash: .mint
        case .other: .indigo
        }
    }

    var blurb: String {
        switch self {
        case .apps: "Applications and the data they keep"
        case .developer: "Xcode, SDKs, package caches and build output"
        case .movies: "Video files outside app libraries"
        case .images: "Photos, screenshots and image libraries"
        case .music: "Songs, recordings and audio projects"
        case .documents: "PDFs, office files and text"
        case .archives: "Disk images, zips and installers"
        case .caches: "Temporary data apps rebuild on their own"
        case .systemData: "macOS, Mail, Messages and device backups"
        case .cloud: "Files synced from iCloud and cloud drives"
        case .trash: "Items waiting to be emptied"
        case .other: "Files that fit no other group"
        }
    }
}

enum Hidden {
    static let title = "Hidden and Purgeable"
    static let blurb = "Snapshots, swap and space macOS frees on demand"
    static let symbol = "eye.slash"
    static let color = Color.secondary
}

/// Card surface used for content blocks.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(22)
            .background(.background.secondary, in: .rect(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
            }
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }

    /// Rounded panel that holds a list of rows.
    func listPanel() -> some View {
        padding(8)
            .background(.background.secondary, in: .rect(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
            }
    }

    /// Standard width and padding for a scrolling screen.
    func screenLayout() -> some View {
        frame(maxWidth: 860)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
    }
}

/// A row that opens another screen: icon tile, title, subtitle, size, share bar, chevron.
struct NavigationRow<Trailing: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let subtitle: String?
    /// nil shows no size, for rows with nothing measured yet.
    let bytes: UInt64?
    /// Share of the whole shown as a bar; nil hides the bar.
    let fraction: Double?
    /// nil makes the row informational only.
    let action: (() -> Void)?
    @ViewBuilder var trailing: Trailing

    @State private var hovering = false

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 14) {
                SymbolTile(symbol: symbol, color: color, size: 38)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(title).font(.headline).lineLimit(1)
                        Spacer(minLength: 8)
                        trailing
                        if let bytes {
                            Text(bytes.formattedBytes).font(.headline.monospacedDigit())
                        }
                    }
                    if let subtitle {
                        Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let fraction {
                        ProportionBar(fraction: fraction, color: color)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(action == nil ? 0 : 1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .contentShape(.rect)
            .background(hovering && action != nil ? Color.primary.opacity(0.05) : .clear,
                        in: .rect(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

extension NavigationRow where Trailing == EmptyView {
    init(symbol: String, color: Color, title: String, subtitle: String?, bytes: UInt64?,
         fraction: Double?, action: (() -> Void)?) {
        self.init(symbol: symbol, color: color, title: title, subtitle: subtitle, bytes: bytes,
                  fraction: fraction, action: action) { EmptyView() }
    }
}

/// SF Symbol in a tinted rounded square, like the icons in System Settings.
struct SymbolTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: .rect(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

enum Finder {
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func icon(_ path: String) -> NSImage {
        NSWorkspace.shared.icon(forFile: path)
    }

    static func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    /// "~/Library/Caches" instead of "/Users/name/Library/Caches".
    static func display(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

/// Select All and Deselect All side by side, over one list of checkboxes.
/// Each greys out when it would change nothing.
struct SelectAllButtons: View {
    let allSelected: Bool
    let noneSelected: Bool
    let selectAll: () -> Void
    let deselectAll: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Select All") { withAnimation(.snappy) { selectAll() } }
                .disabled(allSelected)
            Button("Deselect All") { withAnimation(.snappy) { deselectAll() } }
                .disabled(noneSelected)
        }
        .fixedSize()
    }
}

/// A file or folder a list can pick for the Trash.
struct PickCandidate {
    let path: String
    let bytes: UInt64
}

/// The pair for a list of files and folders. Leaves out paths Sift won't remove and
/// paths already going with a ticked folder above them.
struct PickAllButtons: View {
    @Environment(AppModel.self) private var model
    let candidates: [PickCandidate]

    var body: some View {
        let home = NSHomeDirectory()
        let eligible = candidates.filter {
            CleanupSafety.refusal(for: $0.path, home: home) == nil && !model.picked.covers($0.path)
        }
        SelectAllButtons(
            allSelected: eligible.allSatisfy { model.picked.contains($0.path) },
            noneSelected: !eligible.contains { model.picked.contains($0.path) },
            selectAll: { for item in eligible { model.picked.pick(item.path, bytes: item.bytes) } },
            deselectAll: { model.picked.remove(eligible.map(\.path)) }
        )
    }
}

/// A section title with controls on the right.
struct SectionHeaderBar<Trailing: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            SectionHeader(title: title, detail: detail)
            Spacer(minLength: 12)
            trailing
        }
    }
}
