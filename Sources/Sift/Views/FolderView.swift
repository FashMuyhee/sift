import SiftCore
import SwiftUI

/// Inside one folder: subfolders and big files, largest first, each with its share.
struct FolderView: View {
    @Environment(AppModel.self) private var model
    let node: DirNode

    var body: some View {
        // The node is patched in place by rescans and isn't observable: this redraws with the tree.
        let _ = model.treeVersion
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                SectionHeaderBar(title: "Contents",
                                 detail: "Tick files or folders to move them to the Trash, or open a folder.") {
                    PickAllButtons(candidates: entries.map { PickCandidate(path: $0.path, bytes: $0.bytes) })
                }
                VStack(spacing: 2) {
                    ForEach(entries) { entry in
                        EntryRow(
                            name: entry.name,
                            path: entry.path,
                            detail: entry.detail,
                            bytes: entry.bytes,
                            fraction: Double(entry.bytes) / Double(max(shownBytes, 1)),
                            tint: entry.tint,
                            folder: entry.folder,
                            selectable: true
                        )
                    }
                    if smallFiles.count > 0 {
                        smallFilesRow
                    }
                }
                .padding(8)
                .background(.background.secondary, in: .rect(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
                }
            }
            .frame(maxWidth: 820)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(node.name)
        .modifier(PickedToolbar())
        .toolbar {
            ToolbarItem {
                Button("Show in Finder", systemImage: "folder") { Finder.reveal(node.path) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: Finder.icon(node.path))
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(node.name).font(.system(size: 26, weight: .bold, design: .rounded))
                    .lineLimit(1).truncationMode(.middle)
                Text(Finder.display(node.path)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(shownBytes.formattedBytes)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text(Self.files(node.totalFiles))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
    }

    static func files(_ count: UInt64) -> String {
        count == 1 ? "1 file" : "\(count.formatted()) files"
    }

    /// The total less anything just trashed from inside, until a rescan has the real figure.
    private var shownBytes: UInt64 {
        let gone = model.trashedBytes(under: node.path)
        return node.totalBytes > gone ? node.totalBytes - gone : 0
    }

    private struct Entry: Identifiable {
        let id: String
        let name: String
        let path: String
        let detail: String?
        let bytes: UInt64
        let tint: Color
        let folder: DirNode?
    }

    /// Subfolders and listed files merged into one list, largest first.
    private var entries: [Entry] {
        let prefix = node.path == "/" ? "/" : node.path + "/"
        let folders = node.children.map { child in
            Entry(id: "d:" + child.name, name: child.name, path: prefix + child.name,
                  detail: child.status == .restricted ? "Not readable without Full Disk Access"
                      : Self.files(child.totalFiles),
                  bytes: child.totalBytes, tint: .accentColor,
                  folder: child.status == .restricted ? nil : child)
        }
        let files = node.largeFiles.map { file in
            Entry(id: "f:" + file.name, name: file.name, path: prefix + file.name,
                  detail: file.modified.formatted(.relative(presentation: .named)),
                  bytes: file.bytes, tint: StorageCategory(kind: file.kind).color, folder: nil)
        }
        return (folders + files).filter { !model.isTrashed($0.path) }.sorted { $0.bytes > $1.bytes }
    }

    /// Files under the large-file threshold are only counted, not listed.
    private var smallFiles: (count: Int, bytes: UInt64) {
        let listed = node.largeFiles.reduce(UInt64(0)) { $0 + $1.bytes }
        return (Int(node.ownFileCount) - node.largeFiles.count, node.ownBytes - listed)
    }

    private var smallFilesRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.doc").frame(width: 28).foregroundStyle(.secondary)
            Text("\(smallFiles.count.formatted()) smaller files")
                .foregroundStyle(.secondary)
            Spacer()
            Text(smallFiles.bytes.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }
}
