import QuickLook
import SiftCore
import SwiftUI

// MARK: - Duplicates

struct DuplicatesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("duplicateMinimumMB") private var minimumMB = 1

    var body: some View {
        let groups = model.duplicateGroups
        let leaving = model.duplicatesToRemove()
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(symbol: "doc.on.doc.fill", color: .teal, title: "Duplicates",
                             subtitle: "Identical files in your own folders",
                             bytes: groups.isEmpty ? nil : leaving.reduce(0) { $0 + $1.privateBytes },
                             caption: groups.isEmpty ? "" : "\(leaving.count) extra copies selected")
                switch model.duplicateSearch {
                case .idle:
                    DuplicateIntro()
                case .searching(let fraction):
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Comparing files…").font(.headline)
                        ProgressView(value: fraction)
                        Text("Files with the same size are compared by their first and last bytes, then in full.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                case .found(let groups) where groups.isEmpty:
                    ContentUnavailableView("No duplicates", systemImage: "checkmark.seal",
                                           description: Text("Every file \(max(1, minimumMB)) MB or larger in your folders is one of a kind."))
                        .card()
                case .found(let groups):
                    VStack(alignment: .leading, spacing: 10) {
                        let ids = Set(groups.map(\.id))
                        SectionHeaderBar(title: "\(groups.count) sets of identical files",
                                         detail: "Sift keeps one copy of each. Open a set to choose which.") {
                            SelectAllButtons(allSelected: ids.isSubset(of: model.dupChosen),
                                             noneSelected: ids.isDisjoint(with: model.dupChosen),
                                             selectAll: { model.dupChosen.formUnion(ids) },
                                             deselectAll: { model.dupChosen.subtract(ids) })
                        }
                        VStack(spacing: 0) {
                            ForEach(groups) { group in DuplicateRow(group: group) }
                        }
                        .listPanel()
                    }
                }
            }
            .screenLayout()
        }
        .navigationTitle("Duplicates")
        .toolbar {
            if !groups.isEmpty {
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.removeDuplicates()
                    } label: {
                        Label("Move \(leaving.count) to Trash", systemImage: "trash").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(leaving.isEmpty)
                }
            }
        }
    }
}

private struct DuplicateIntro: View {
    @Environment(AppModel.self) private var model
    @AppStorage("duplicateMinimumMB") private var minimumMB = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Find files you have more than once").font(.title3.bold())
            VStack(alignment: .leading, spacing: 8) {
                Label("Reads files of \(max(1, minimumMB)) MB or more in your home folder.", systemImage: "magnifyingglass")
                Label("Leaves out ~/Library, apps, photo libraries, code projects and databases.", systemImage: "lock.shield")
                Label("Counts only space you'd get back: APFS copies that share their data free nothing.", systemImage: "externaldrive")
            }
            .foregroundStyle(.secondary)
            Button("Find Duplicates") { model.findDuplicates() }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.refreshing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct DuplicateRow: View {
    @Environment(AppModel.self) private var model
    let group: DuplicateGroup

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Remove extra copies of \(group.name)", isOn: chosen)
                .toggleStyle(.checkbox)
                .labelsHidden()
            Button {
                model.path.append(.duplicateGroup(group.id))
            } label: {
                HStack(spacing: 12) {
                    Image(nsImage: Finder.icon(group.files[0].path)).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text("\(group.files.count) copies · keeps \(Finder.display(keptPath))")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Text(group.reclaimableBytes.formattedBytes).font(.headline.monospacedDigit())
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
    }

    private var keptPath: String { model.dupKeep[group.id] ?? group.files[0].path }

    private var chosen: Binding<Bool> {
        Binding { model.dupChosen.contains(group.id) } set: { on in
            if on { model.dupChosen.insert(group.id) } else { model.dupChosen.remove(group.id) }
        }
    }
}

// MARK: - One set of copies

struct DuplicateGroupView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var preview: URL?

    var body: some View {
        ScrollView {
            if let group = model.duplicateGroup(id) {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 18) {
                        Image(nsImage: Finder.icon(group.files[0].path)).resizable().frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.name).font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(2)
                            Text("\(group.files.count) identical copies, \(group.bytes.formattedBytes) each")
                                .font(.title3).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    HStack {
                        Text("Move the extra copies to the Trash")
                        Spacer(minLength: 12)
                        Toggle("Move the extra copies to the Trash", isOn: chosen)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    .card()
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Copies", detail: "Pick the one to keep. The others go to the Trash.")
                        VStack(spacing: 0) {
                            ForEach(group.files) { file in copyRow(file, group: group) }
                        }
                        .listPanel()
                    }
                }
                .screenLayout()
            } else {
                ContentUnavailableView("Already cleaned", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("Duplicates")
        .quickLookPreview($preview)
    }

    private func copyRow(_ file: DuplicateFile, group: DuplicateGroup) -> some View {
        let kept = (model.dupKeep[group.id] ?? group.files[0].path) == file.path
        let going = !kept && model.dupChosen.contains(group.id)
        return HStack(spacing: 12) {
            Button {
                model.dupKeep[group.id] = file.path
            } label: {
                Image(systemName: kept ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(kept ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(kept ? "Kept" : "Keep this copy")
            VStack(alignment: .leading, spacing: 3) {
                // Copies often share a folder ("Report.pdf", "Report 2.pdf"), so lead with the name.
                Text((file.path as NSString).lastPathComponent)
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\(Finder.display((file.path as NSString).deletingLastPathComponent)) · modified \(file.modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            if kept {
                Text("Keeps").font(.caption.weight(.semibold)).foregroundStyle(.green)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(.green.opacity(0.15), in: .capsule)
            } else if going {
                Text("To Trash").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(.orange.opacity(0.15), in: .capsule)
            }
            Button("Quick Look", systemImage: "eye") { preview = URL(fileURLWithPath: file.path) }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            Button("Show in Finder", systemImage: "magnifyingglass") { Finder.reveal(file.path) }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(12)
        .contentShape(.rect)
        .onTapGesture { model.dupKeep[group.id] = file.path }
    }

    private var chosen: Binding<Bool> {
        Binding { model.dupChosen.contains(id) } set: { on in
            if on { model.dupChosen.insert(id) } else { model.dupChosen.remove(id) }
        }
    }
}
