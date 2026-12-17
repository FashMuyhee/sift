import SiftCore
import SwiftUI

/// One category on its own screen: its total, then the folders behind it, largest first.
struct CategoryView: View {
    @Environment(AppModel.self) private var model
    let category: StorageCategory

    @State private var limit = 40

    private var bytes: UInt64 { model.breakdown?[category] ?? 0 }
    private var items: [CategoryItem] {
        (model.breakdown?.items[category] ?? []).filter { !model.isTrashed($0.node.path) }
    }
    /// Items in the Trash are already on their way out.
    private var selectable: Bool { category != .trash }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(symbol: category.symbol, color: category.color, title: category.title,
                             subtitle: category.blurb, bytes: bytes,
                             caption: shareCaption)

                if category == .trash {
                    EmptyTrashCard(bytes: bytes)
                }

                if category == .developer, let developer = model.developer, developer.totalBytes > 0 {
                    DeveloperSpotlight(report: developer)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeaderBar(title: "Folders", detail: selectable
                                     ? "Tick a folder to move it to the Trash, or open it to see inside."
                                     : "Open a folder to see inside it.") {
                        if selectable {
                            // Only rows on screen: "Show More" rows join once shown.
                            PickAllButtons(candidates: items.prefix(limit).filter(\.isWholeFolder)
                                .map { PickCandidate(path: $0.node.path, bytes: $0.bytes) })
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

/// Top of the Trash screen: empties it for good, after asking.
struct EmptyTrashCard: View {
    @Environment(AppModel.self) private var model
    /// What the scan counted in the Trash.
    let bytes: UInt64
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: "trash.fill", color: .red, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if case .emptying = model.emptyTrashState {
                ProgressView().controlSize(.small)
            }
            Button("Empty Trash…", role: .destructive) { confirming = true }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(isEmpty || isEmptying)
        }
        .card()
        .confirmationDialog("Empty the Trash?", isPresented: $confirming) {
            Button("Empty Trash", role: .destructive) { model.emptyTrash() }
        } message: {
            Text("\(bytes.formattedBytes) in the Trash will be deleted for good. You can't undo this, and Put Back stops working for these items.")
        }
    }

    private var isEmptying: Bool {
        if case .emptying = model.emptyTrashState { true } else { false }
    }

    private var isEmpty: Bool {
        if case .done(let result) = model.emptyTrashState, result.failures.isEmpty { return true }
        return bytes == 0
    }

    private var title: String {
        switch model.emptyTrashState {
        case .idle: bytes == 0 ? "The Trash is empty" : "Empty the Trash"
        case .emptying: "Emptying the Trash…"
        case .done(let result) where result.failures.isEmpty:
            "Trash emptied · \(result.removedBytes.formattedBytes) freed"
        case .done(let result): "\(result.failures.count) items couldn't be deleted"
        }
    }

    private var detail: String {
        switch model.emptyTrashState {
        case .done(let result) where !result.failures.isEmpty:
            result.failures.prefix(3).joined(separator: "\n")
        case .done: "The space is free now."
        default: "Deletes everything in the Trash for good. Items can't be put back afterwards."
        }
    }
}
