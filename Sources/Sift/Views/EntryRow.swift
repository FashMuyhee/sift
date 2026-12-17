import QuickLook
import SiftCore
import SwiftUI

/// One file or folder with its real Finder icon, size and share bar.
/// Folders open in Sift; everything can be revealed in Finder, previewed or copied.
struct EntryRow: View {
    let name: String
    let path: String
    let detail: String?
    let bytes: UInt64
    let fraction: Double
    let tint: Color
    /// Set for folders Sift can open.
    let folder: DirNode?
    /// Shows a checkbox that picks the row for the Trash.
    var selectable = false

    @Environment(AppModel.self) private var model
    @State private var hovering = false
    @State private var preview: URL?

    var body: some View {
        HStack(spacing: 12) {
            if selectable { checkbox }
            // A real button, not a tap gesture: it takes the first click in an inactive window,
            // and VoiceOver gets "open" and "tick" as two separate controls.
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(nsImage: Finder.icon(path))
                        .resizable()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(bytes.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if let detail {
                            Text(detail).font(.caption).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        ProportionBar(fraction: fraction, color: tint.opacity(0.8))
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(folder != nil ? "Opens the folder" : "Shows a preview")
            HStack(spacing: 2) {
                Button("Show in Finder", systemImage: "magnifyingglass") { Finder.reveal(path) }
                if folder != nil {
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).padding(.leading, 4)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .opacity(hovering || folder != nil ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(.rect)
        .background(rowFill, in: .rect(cornerRadius: 12, style: .continuous))
        .onHover { hovering = $0 }
        .contextMenu {
            if folder != nil { Button("Open in Sift") { open() } }
            if selectable, refusal == nil, !covered {
                Button(picked ? "Don't Move to Trash" : "Pick for Trash") { model.picked.toggle(path, bytes: bytes) }
            }
            Button("Show in Finder") { Finder.reveal(path) }
            Button("Quick Look") { preview = URL(fileURLWithPath: path) }
            Divider()
            Button("Copy Path") { Finder.copy(path) }
        }
        .quickLookPreview($preview)
        .accessibilityElement(children: .contain)
    }

    private var picked: Bool { model.picked.contains(path) }
    /// Picked through a folder above it.
    private var covered: Bool { model.picked.covers(path) }
    private var refusal: String? { CleanupSafety.refusal(for: path, home: NSHomeDirectory()) }

    private var rowFill: Color {
        if selectable, picked || covered { return Color.accentColor.opacity(hovering ? 0.14 : 0.09) }
        return hovering ? Color.primary.opacity(0.05) : .clear
    }

    private var checkbox: some View {
        Toggle("Move \(name) to the Trash", isOn: Binding {
            picked || covered
        } set: { _ in
            model.picked.toggle(path, bytes: bytes)
        })
        .toggleStyle(.checkbox)
        .labelsHidden()
        .disabled(refusal != nil || covered)
        .help(refusal ?? (covered ? "Goes with the folder it's in." : "Move to the Trash"))
    }

    private func open() {
        if let folder {
            model.path.append(.folder(FolderRoute(node: folder)))
        } else {
            preview = URL(fileURLWithPath: path)
        }
    }
}

extension EntryRow {
    /// A folder listed under a category.
    init(item: CategoryItem, categoryBytes: UInt64, tint: Color, selectable: Bool = false) {
        let path = item.node.path
        self.init(
            name: item.node.name,
            path: path,
            detail: item.isWholeFolder
                ? Finder.display((path as NSString).deletingLastPathComponent)
                : "Files directly in \(Finder.display(path))",
            bytes: item.bytes,
            fraction: Double(item.bytes) / Double(max(categoryBytes, 1)),
            tint: tint,
            folder: item.node,
            // "Files directly in" rows stand for part of a folder: picking the path would take all of it.
            selectable: selectable && item.isWholeFolder
        )
    }
}

/// The Trash button for whatever is picked, on category and folder screens.
struct PickedToolbar: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.toolbar {
            if !model.picked.isEmpty {
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.removePicked()
                    } label: {
                        Label("Move \(model.picked.count) to Trash · \(model.picked.totalBytes.formattedBytes)",
                              systemImage: "trash")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
    }
}

/// Kept for call sites that list category items.
typealias ItemRow = EntryRow

/// The biggest single files anywhere on the disk.
struct LargestFiles: View {
    @Environment(AppModel.self) private var model
    let files: [LocatedFile]
    @State private var limit = 10

    var body: some View {
        let files = files.filter { !model.isTrashed($0.path) }
        if let biggest = files.first?.file.bytes {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeaderBar(title: "Largest files",
                                 detail: "Single files that take the most room. Tick any to move them to the Trash.") {
                    PickAllButtons(candidates: files.prefix(limit).map { PickCandidate(path: $0.path, bytes: $0.file.bytes) })
                }
                VStack(spacing: 2) {
                    ForEach(files.prefix(limit), id: \.path) { located in
                        EntryRow(
                            name: located.file.name,
                            path: located.path,
                            detail: "\(Finder.display(located.directory.path)) · \(located.file.modified.formatted(.relative(presentation: .named)))",
                            bytes: located.file.bytes,
                            fraction: Double(located.file.bytes) / Double(biggest),
                            tint: StorageCategory(kind: located.file.kind).color,
                            folder: nil,
                            selectable: true
                        )
                    }
                    if files.count > limit {
                        Button("Show \(files.count - limit) More") { withAnimation(.snappy) { limit = files.count } }
                            .buttonStyle(.link)
                            .padding(.vertical, 8)
                    }
                }
                .padding(8)
                .background(.background.secondary, in: .rect(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
                }
            }
        }
    }
}
