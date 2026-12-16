import SiftCore
import SwiftUI

/// One category on its own screen: its total, then the folders behind it, largest first.
struct CategoryView: View {
    @Environment(AppModel.self) private var model
    let category: StorageCategory

    @State private var limit = 40

    private var bytes: UInt64 { model.breakdown?[category] ?? 0 }
    private var items: [CategoryItem] {
        (model.breakdown?.items[category] ?? []).filter { !model.trashedPaths.contains($0.node.path) }
    }
    /// Items in the Trash are already on their way out.
    private var selectable: Bool { category != .trash }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(symbol: category.symbol, color: category.color, title: category.title,
                             subtitle: category.blurb, bytes: bytes,
                             caption: shareCaption)

                if category == .developer, let developer = model.developer, developer.totalBytes > 0 {
                    DeveloperSpotlight(report: developer)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .bottom) {
                        SectionHeader(title: "Folders", detail: selectable
                                      ? "Tick a folder to move it to the Trash, or open it to see inside."
                                      : "Open a folder to see inside it.")
                        Spacer()
                        if category == .caches, !wholeFolders.isEmpty {
                            Button(allPicked ? "Deselect All" : "Select All") { toggleAll() }
                        }
                    }
                    VStack(spacing: 2) {
                        ForEach(items.prefix(limit)) { item in
                            EntryRow(item: item, categoryBytes: bytes, tint: category.color, selectable: selectable)
                        }
                        if items.count > limit {
                            Button("Show \(items.count - limit) More") { limit = items.count }
                                .buttonStyle(.link)
                                .padding(.vertical, 8)
                        }
                    }
                    .listPanel()
                }
            }
            .screenLayout()
        }
        .navigationTitle(category.title)
        .modifier(PickedToolbar())
    }

    /// Rows that can be picked: whole folders Sift is allowed to remove.
    private var wholeFolders: [CategoryItem] {
        items.filter { $0.isWholeFolder && CleanupSafety.refusal(for: $0.node.path, home: NSHomeDirectory()) == nil }
    }

    private var allPicked: Bool {
        wholeFolders.allSatisfy { model.picked.contains($0.node.path) || model.picked.covers($0.node.path) }
    }

    private func toggleAll() {
        let pick = !allPicked
        withAnimation(.snappy) {
            for item in wholeFolders where model.picked.contains(item.node.path) != pick && !model.picked.covers(item.node.path) {
                model.picked.toggle(item.node.path, bytes: item.bytes)
            }
        }
    }

    private var shareCaption: String {
        guard let used = model.volume?.usedBytes, used > 0 else { return "" }
        let share = (Double(bytes) / Double(used)).formatted(.percent.precision(.fractionLength(0)))
        return "\(share) of used space"
    }
}

/// Big header at the top of a pushed screen.
struct ScreenHeader: View {
    let symbol: String
    let color: Color
    let title: String
    let subtitle: String
    /// nil hides the figure, for screens with nothing measured yet.
    let bytes: UInt64?
    let caption: String

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            SymbolTile(symbol: symbol, color: color, size: 64)
                .shadow(color: color.opacity(0.3), radius: 12, y: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(subtitle).font(.title3).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                if let bytes {
                    Text(bytes.formattedBytes)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                }
                if !caption.isEmpty {
                    Text(caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 6)
    }
}
