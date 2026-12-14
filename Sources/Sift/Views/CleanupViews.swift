import SiftCore
import SwiftUI

/// Review → clean → result, in one sheet.
struct ReviewSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.cleanupState {
            case .reviewing:
                ReviewStep()
            case .running(let done, let total, let current):
                RunningStep(done: done, total: total, current: current)
            case .finished(let record):
                ResultStep(record: record)
            }
        }
        .frame(width: 640, height: 600)
        .animation(.smooth, value: stateKey)
    }

    private var stateKey: Int {
        switch model.cleanupState {
        case .reviewing: 0
        case .running: 1
        case .finished: 2
        }
    }
}

// MARK: - Review

private struct ReviewStep: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        let leaves = model.selectedLeaves.sorted { $0.bytes > $1.bytes }
        let removable = model.removableSelection
        let lasting = removable.filter { $0.risk == .careful || !$0.method.canPutBack }

        VStack(spacing: 0) {
            SheetHeader(title: "Review Cleanup",
                        subtitle: "\(leaves.count) items · \(model.selectedBytes().formattedBytes)")

            if leaves.isEmpty {
                ContentUnavailableView("Nothing selected", systemImage: "checklist",
                                       description: Text("Tick items on the Developer screens to plan a cleanup."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(Risk.allCases.reversed(), id: \.self) { risk in
                        let group = leaves.filter { $0.risk == risk }
                        if !group.isEmpty {
                            Section {
                                ForEach(group) { leaf in ReviewRow(leaf: leaf) }
                            } header: {
                                Label("\(risk.title) · \(group.reduce(0) { $0 + $1.bytes }.formattedBytes)",
                                      systemImage: risk.symbol)
                                    .foregroundStyle(risk.color)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            HStack(spacing: 12) {
                Label("Items go to the Trash. You can put them back until it's emptied.", systemImage: "arrow.uturn.backward.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { model.closeReview() }
                    .keyboardShortcut(.cancelAction)
                Button("Clean Up \(removable.reduce(0) { $0 + $1.bytes }.formattedBytes)") {
                    if lasting.isEmpty { model.runCleanup() } else { confirming = true }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(removable.isEmpty)
            }
            .controlSize(.large)
            .padding(20)
        }
        // Undoable Trash moves need no alert; things that can't be put back do.
        .confirmationDialog(confirmTitle(lasting), isPresented: $confirming, titleVisibility: .visible) {
            Button("Clean Up", role: .destructive) { model.runCleanup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(lasting.map { "• \($0.title): \($0.method.canPutBack ? "holds data that won't rebuild" : $0.method.summary.lowercased() + ", which can't be put back")" }
                .joined(separator: "\n"))
        }
    }

    private func confirmTitle(_ lasting: [DevTarget]) -> String {
        lasting.count == 1 ? "1 item can't simply be rebuilt" : "\(lasting.count) items can't simply be rebuilt"
    }
}

private struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let leaf: DevTarget

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(leaf.title)
                Text(leaf.method.summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(leaf.bytes.formattedBytes).monospacedDigit()
            Button("Leave out", systemImage: "minus.circle") { model.devSelection.remove(leaf.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Leave out of this cleanup")
        }
    }

    private var icon: String {
        switch leaf.method {
        case .trash: "trash"
        case .tool, .shell: "terminal"
        case .manual: "hand.point.right"
        }
    }
}

// MARK: - Running

private struct RunningStep: View {
    let done: Int
    let total: Int
    let current: String

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .progressViewStyle(.circular)
                .controlSize(.large)
            Text("Cleaning up…").font(.title2.bold())
            Text("\(done + 1) of \(total) · \(current)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.numericText())
            Spacer()
        }
        .padding(32)
        .interactiveDismissDisabled()
    }
}

// MARK: - Result

private struct ResultStep: View {
    @Environment(AppModel.self) private var model
    let record: CleanupRecord
    @State private var confirmingDelete = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: record.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(record.failures.isEmpty ? .green : .orange)
                    .symbolEffect(.bounce, value: record.id)
                Text(headline).font(.title.bold()).multilineTextAlignment(.center)
                Text(subline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.top, 32)
            .padding(.horizontal, 32)

            List {
                if !record.failures.isEmpty {
                    Section("Couldn't remove") {
                        ForEach(record.failures) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                if case .failed(let reason) = entry.outcome {
                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("Cleaned") {
                    ForEach(record.entries.filter { [.removed, .purged].contains($0.outcome) }) { entry in
                        HStack {
                            Text(entry.title)
                            Spacer()
                            Text(entry.bytes.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.inset)

            HStack(spacing: 12) {
                if !record.inTrash.isEmpty {
                    Button("Put Back") { model.putBack(record) }
                    Button("Delete from Trash", role: .destructive) { confirmingDelete = true }
                }
                Spacer()
                Button("Done") { model.closeReview() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(20)
        }
        .confirmationDialog("Permanently delete \(record.inTrash.count) items?", isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Delete \(record.trashBytes.formattedBytes)", role: .destructive) { model.deleteFromTrash(record) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes only what this cleanup moved to the Trash. It can't be undone.")
        }
    }

    private var headline: String {
        if record.entries.allSatisfy({ $0.outcome == .restored }) { return "Everything is back" }
        if record.entries.contains(where: { $0.outcome == .purged }) { return "\(record.removedBytes.formattedBytes) freed" }
        return "\(record.removedBytes.formattedBytes) cleaned up"
    }

    private var subline: String {
        var parts: [String] = []
        if !record.inTrash.isEmpty {
            parts.append("\(record.trashBytes.formattedBytes) is in the Trash. The space comes back when the Trash is emptied.")
        }
        let tools = record.removedByTools.reduce(0) { $0 + $1.bytes }
        if tools > 0 { parts.append("\(tools.formattedBytes) was removed by Xcode or Docker.") }
        if !record.failures.isEmpty { parts.append("\(record.failures.count) items couldn't be removed.") }
        return parts.joined(separator: " ")
    }
}

private struct SheetHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title.bold())
                Text(subtitle).foregroundStyle(.secondary).contentTransition(.numericText())
            }
            Spacer()
        }
        .padding(24)
    }
}

// MARK: - Recent cleanups

/// Past runs with items still in the Trash, each with Put Back and Delete from Trash.
struct RecentCleanups: View {
    @Environment(AppModel.self) private var model
    @State private var deleting: CleanupRecord?

    var body: some View {
        let runs = model.history.filter { !$0.inTrash.isEmpty }
        if !runs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Recent cleanups", detail: "Put items back while they're still in the Trash.")
                VStack(spacing: 0) {
                    ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                        if index > 0 { Divider().padding(.leading, 56) }
                        HStack(spacing: 14) {
                            SymbolTile(symbol: "trash", color: .gray, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(run.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                                Text("\(run.inTrash.count) items · \(run.trashBytes.formattedBytes) in the Trash")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Put Back") { model.putBack(run) }
                            Button("Delete from Trash", role: .destructive) { deleting = run }
                        }
                        .padding(12)
                    }
                }
                .listPanel()
            }
            .confirmationDialog("Permanently delete these items?", isPresented: Binding {
                deleting != nil
            } set: { if !$0 { deleting = nil } }, titleVisibility: .visible, presenting: deleting) { run in
                Button("Delete \(run.trashBytes.formattedBytes)", role: .destructive) { model.deleteFromTrash(run) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This removes only what that cleanup moved to the Trash. It can't be undone.")
            }
        }
    }
}
