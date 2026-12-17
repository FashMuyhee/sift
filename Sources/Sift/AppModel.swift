import AppKit
import Foundation
import Observation
import SiftCore
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case idle, scanning, finished
    }

    private(set) var phase = Phase.idle
    private(set) var progress = ScanProgress.Snapshot()
    private(set) var result: ScanResult?
    private(set) var breakdown: StorageBreakdown?
    private(set) var largestFiles: [LocatedFile] = []
    private(set) var volume = VolumeInfo.of(path: "/")
    private(set) var hasFullDiskAccess = FullDiskAccess.isGranted
    private(set) var lastScanDate: Date?
    private(set) var developer: DeveloperReport?
    private var developerIndex: [String: DevTarget] = [:]

    /// Developer items picked for cleanup (leaf ids).
    var devSelection: Set<String> = []
    var showingReview = false

    enum CleanupState {
        case reviewing
        case running(done: Int, total: Int, current: String)
        case finished(CleanupRecord)
    }

    private(set) var cleanupState = CleanupState.reviewing
    /// Past cleanups, newest first (the undo log).
    private(set) var history: [CleanupRecord] = []
    private let log = CleanupLog()

    // Phase 5
    private(set) var apps: [InstalledApp] = []
    private(set) var orphans: [OrphanGroup] = []

    enum DuplicateSearch {
        case idle
        case searching(Double)
        case found([DuplicateGroup])
    }

    private(set) var duplicateSearch = DuplicateSearch.idle
    /// Groups whose extra copies are picked for removal.
    var dupChosen: Set<String> = []
    /// The copy each group keeps (group id → path).
    var dupKeep: [String: String] = [:]

    /// Files and folders ticked on category and folder screens.
    var picked = PathSelection()
    /// Moved to the Trash since the tree was last read (path → bytes). Hidden from lists and
    /// taken off folder totals until a rescan catches up.
    private(set) var trashed: [String: UInt64] = [:]
    /// Goes up whenever the tree changes in place, so screens holding a `DirNode` redraw.
    private(set) var treeVersion = 0

    enum EmptyTrashState {
        case idle
        case emptying
        case done(EmptyTrashResult)
    }

    private(set) var emptyTrashState = EmptyTrashState.idle

    /// Folders changed since the last scan, as FSEvents reports them.
    private(set) var pendingChanges = 0
    private(set) var refreshing = false
    private var watcher: ChangeWatcher?

    init() {
        history = log.load()
    }

    /// The screens pushed from the home screen.
    var path: [Route] = []

    private var scanner: DiskScanner?

    /// Space the volume reports as used but the scan could not see: APFS snapshots,
    /// swap, other volumes in the container, and folders macOS kept from us.
    var hiddenBytes: UInt64 {
        guard let volume, let breakdown else { return 0 }
        return volume.usedBytes > breakdown.total ? volume.usedBytes - breakdown.total : 0
    }

    /// How far the scan has got, measured against the disk's used space.
    var scanFraction: Double {
        guard let used = volume?.usedBytes, used > 0 else { return 0 }
        return min(1, Double(progress.bytes) / Double(used))
    }

    func startScan() {
        guard phase != .scanning else { return }
        refreshAccess()
        volume = VolumeInfo.of(path: "/")
        path = []
        picked.removeAll()
        trashed = [:]
        emptyTrashState = .idle

        let scanner = DiskScanner()
        self.scanner = scanner
        progress = .init()
        withAnimation(.smooth) { phase = .scanning }

        let poller = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = scanner.progress.snapshot
                withAnimation(.linear(duration: 0.15)) { self?.progress = snapshot }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }

        // Taken before the scan starts, so changes made while scanning are caught too.
        let since = ChangeWatcher.now
        watcher?.stop()
        watcher = nil
        pendingChanges = 0

        Task {
            let result = await scanner.scan(path: "/")
            poller.cancel()
            let analysis = await Task.detached(priority: .userInitiated) { Self.analyze(result) }.value
            withAnimation(.smooth(duration: 0.5)) {
                self.show(analysis, of: result, keepingSelection: false)
                self.duplicateSearch = .idle
                self.progress = scanner.progress.snapshot
                self.phase = .finished
            }
            self.scanner = nil
            if !result.wasCancelled { startWatching(since: since) }
        }
    }

    /// Everything worked out from a scan. Runs off the main actor.
    private struct Analysis: Sendable {
        let breakdown: StorageBreakdown
        let largest: [LocatedFile]
        let developer: DeveloperReport
        let apps: [InstalledApp]
        let orphans: [OrphanGroup]
    }

    nonisolated private static func analyze(_ result: ScanResult) -> Analysis {
        let developer = DeveloperAnalyzer(result: result).analyze()
        var rules = CategoryRules()
        rules.add(paths: developer.projectPaths, as: .developer)
        let inventory = AppInventory()
        let apps = inventory.apps(in: result)
        return Analysis(breakdown: StorageBreakdown.compute(for: result, rules: rules),
                        largest: result.root.largestFiles(limit: 30), developer: developer,
                        apps: apps, orphans: inventory.orphans(installed: apps, in: result))
    }

    private func show(_ analysis: Analysis, of result: ScanResult, keepingSelection: Bool) {
        self.result = result
        breakdown = analysis.breakdown
        largestFiles = analysis.largest
        developer = analysis.developer
        developerIndex = Self.index(analysis.developer.targets)
        if keepingSelection {
            devSelection.formIntersection(analysis.developer.leaves.map(\.id))
        } else {
            devSelection = analysis.developer.defaultSelection
        }
        apps = analysis.apps
        orphans = analysis.orphans
        lastScanDate = .now
        treeVersion += 1
        volume = VolumeInfo.of(path: "/")
    }

    // MARK: Fast rescans

    private func startWatching(since: UInt64) {
        guard UserDefaults.standard.object(forKey: "watchForChanges") as? Bool ?? true else { return }
        let watcher = ChangeWatcher(since: since)
        watcher.onChange = { [weak self] count in
            Task { @MainActor in self?.pendingChanges = count }
        }
        watcher.start()
        self.watcher = watcher
    }

    /// Re-reads only the folders that changed since the scan; falls back to a full scan
    /// when Sift wasn't watching or FSEvents lost track.
    func rescan() {
        guard phase == .finished, let result, let watcher, !refreshing else { return startScan() }
        if case .searching = duplicateSearch { return } // the search is reading the tree
        let changes = watcher.take()
        // Anything trashed before this point is in the re-read tree once it's applied.
        let caughtUp = Set(trashed.keys)
        refreshing = true
        Task {
            let clock = ContinuousClock()
            let start = clock.now
            let patches = await Task.detached(priority: .userInitiated) { IncrementalScan.scan(changes, in: result) }.value
            guard let patches else {
                refreshing = false
                return startScan()
            }
            let updated = IncrementalScan.apply(patches, to: result, duration: start.duration(to: clock.now))
            let analysis = await Task.detached(priority: .userInitiated) { Self.analyze(updated) }.value
            withAnimation(.smooth) {
                show(analysis, of: updated, keepingSelection: true)
                for path in caughtUp { trashed[path] = nil }
                pruneMissingDuplicates()
                pendingChanges = watcher.pending.count
                refreshing = false
            }
        }
    }

    /// Brings sizes up to date after Sift itself changed the disk. Waits for FSEvents (1 s latency)
    /// to report the change; without the watcher the lists just hide what was trashed.
    private func refreshSoon() {
        guard watcher != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            // rescan() falls back to a full scan when called mid-refresh, so wait for quiet.
            while refreshing || isSearchingDuplicates {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard phase == .finished, watcher != nil else { return }
            rescan()
        }
    }

    private var isSearchingDuplicates: Bool {
        if case .searching = duplicateSearch { true } else { false }
    }

    func isTrashed(_ path: String) -> Bool { trashed[path] != nil }

    /// Bytes trashed from inside this folder that the tree still counts.
    func trashedBytes(under path: String) -> UInt64 {
        let prefix = path == "/" ? "/" : path + "/"
        return trashed.reduce(0) { $1.key.hasPrefix(prefix) ? $0 + $1.value : $0 }
    }

    func refreshVolume() {
        volume = VolumeInfo.of(path: "/")
    }

    func stopWatching() {
        watcher?.stop()
        watcher = nil
        pendingChanges = 0
    }

    // MARK: Duplicates

    func findDuplicates() {
        guard let result, !refreshing else { return }
        let megabytes = max(1, UserDefaults.standard.integer(forKey: "duplicateMinimumMB"))
        let finder = DuplicateFinder(minimumBytes: UInt64(megabytes) << 20)
        duplicateSearch = .searching(0)
        Task {
            let groups = await Task.detached(priority: .userInitiated) {
                finder.find(in: result, progress: { fraction in
                    Task { @MainActor in
                        if case .searching = self.duplicateSearch { self.duplicateSearch = .searching(fraction) }
                    }
                })
            }.value
            dupKeep = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.files[0].path) })
            dupChosen = Set(groups.map(\.id))
            withAnimation(.smooth) { duplicateSearch = .found(groups) }
        }
    }

    var duplicateGroups: [DuplicateGroup] {
        if case .found(let groups) = duplicateSearch { groups } else { [] }
    }

    func duplicateGroup(_ id: String) -> DuplicateGroup? { duplicateGroups.first { $0.id == id } }

    /// The copies that go: every copy but the kept one, in the chosen groups.
    func duplicatesToRemove(in groups: [DuplicateGroup]? = nil) -> [DuplicateFile] {
        (groups ?? duplicateGroups).filter { dupChosen.contains($0.id) }.flatMap { group in
            group.files.filter { $0.path != dupKeep[group.id] }
        }
    }

    func removePicked() {
        runCleanup(picked.items)
    }

    func removeDuplicates() {
        runCleanup(duplicatesToRemove().map {
            CleanupItem(id: "dup:" + $0.path, title: $0.name, bytes: $0.privateBytes, paths: [$0.path])
        })
    }

    private func pruneMissingDuplicates() {
        guard case .found(let groups) = duplicateSearch else { return }
        let fm = FileManager.default
        prune(groups) { fm.fileExists(atPath: $0.path) }
    }

    private func prune(_ groups: [DuplicateGroup], keeping keep: (DuplicateFile) -> Bool) {
        let updated = groups.compactMap { group -> DuplicateGroup? in
            let left = group.files.filter(keep)
            guard left.count > 1 else { return nil }
            if !left.contains(where: { $0.path == dupKeep[group.id] }) { dupKeep[group.id] = left[0].path }
            return group.keeping(left)
        }
        duplicateSearch = .found(updated)
    }

    // MARK: Apps

    func app(at path: String) -> InstalledApp? { apps.first { $0.path == path } }

    func isRunning(_ app: InstalledApp) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
    }

    func quit(_ app: InstalledApp) {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).forEach { $0.terminate() }
    }

    func uninstall(_ app: InstalledApp, leftovers: Set<String>) {
        runCleanup([app.cleanupItem(includingLeftovers: leftovers)])
    }

    func removeOrphans(_ groups: [OrphanGroup]) {
        runCleanup(groups.map(\.cleanupItem))
    }

    func cancelScan() {
        scanner?.cancel()
    }

    // MARK: Developer selection

    func devTarget(_ id: String) -> DevTarget? { developerIndex[id] }

    var selectedLeaves: [DevTarget] {
        developer?.leaves.filter { devSelection.contains($0.id) } ?? []
    }

    func selectedBytes(in target: DevTarget? = nil) -> UInt64 {
        let leaves = target?.leaves ?? developer?.leaves ?? []
        return leaves.filter { devSelection.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    func selectedBytes(in group: DevGroup) -> UInt64 {
        selectedLeaves.filter { $0.group == group }.reduce(0) { $0 + $1.bytes }
    }

    func isSelected(_ id: String) -> Binding<Bool> {
        Binding { self.devSelection.contains(id) } set: { on in
            if on { self.devSelection.insert(id) } else { self.devSelection.remove(id) }
        }
    }

    func setSelection(_ targets: [DevTarget], to on: Bool) {
        let ids = targets.flatMap(\.leaves).map(\.id)
        if on { devSelection.formUnion(ids) } else { devSelection.subtract(ids) }
    }

    // MARK: Cleanup

    /// Selected items Sift can remove itself (manual ones only get instructions).
    var removableSelection: [DevTarget] {
        selectedLeaves.filter { if case .manual = $0.method { false } else { true } }
    }

    func runCleanup() {
        runCleanup(removableSelection.sorted { $0.bytes > $1.bytes }.map(\.cleanupItem))
    }

    /// Removes any items and shows progress and the result in the cleanup sheet.
    func runCleanup(_ targets: [CleanupItem]) {
        guard !targets.isEmpty else { return }
        showingReview = true
        cleanupState = .running(done: 0, total: targets.count, current: targets[0].title)
        Task {
            let record = await Task.detached(priority: .userInitiated) {
                Cleaner().clean(targets) { index, target in
                    Task { @MainActor in
                        self.cleanupState = .running(done: index, total: targets.count, current: target.title)
                    }
                }
            }.value
            finishCleanup(record)
        }
    }

    private func finishCleanup(_ record: CleanupRecord) {
        let removed = Set(record.entries.filter { $0.outcome == .removed }.map(\.id))
        if let developer {
            let updated = developer.removing(removed)
            self.developer = updated
            developerIndex = Self.index(updated.targets)
        }
        devSelection.subtract(removed)
        if case .found(let groups) = duplicateSearch {
            prune(groups) { !removed.contains("dup:" + $0.path) }
        }
        apps.removeAll { removed.contains("app:" + $0.path) }
        orphans.removeAll { removed.contains("orphan:" + $0.bundleID) }
        let trashedNow = record.entries.filter { $0.outcome == .removed && $0.id.hasPrefix(PathSelection.idPrefix) }
        if !trashedNow.isEmpty {
            for entry in trashedNow {
                let path = String(entry.id.dropFirst(PathSelection.idPrefix.count))
                picked.remove([path])
                trashed[path] = entry.bytes
            }
            refreshSoon()
        }
        store(record)
        volume = VolumeInfo.of(path: "/")
        withAnimation(.smooth) { cleanupState = .finished(record) }
    }

    /// Permanently deletes what's in the Trash. The caller confirms first: this can't be undone.
    func emptyTrash() {
        if case .emptying = emptyTrashState { return }
        emptyTrashState = .emptying
        let records = history
        Task {
            let (result, updated) = await Task.detached(priority: .userInitiated) {
                let cleaner = Cleaner()
                let result = cleaner.emptyTrash()
                return (result, records.map(cleaner.forgetEmptied))
            }.value
            history = updated
            log.save(history)
            if result.removedItems > 0, let folder = Cleaner.trashFolder {
                trashed[folder] = result.removedBytes
                refreshSoon()
            }
            volume = VolumeInfo.of(path: "/")
            withAnimation(.smooth) { emptyTrashState = .done(result) }
        }
    }

    func putBack(_ record: CleanupRecord) {
        Task {
            let updated = await Task.detached { Cleaner().putBack(record) }.value
            self.store(updated)
            let restored = updated.entries.filter { $0.outcome == .restored }.flatMap(\.moves).map(\.original)
            if !restored.isEmpty {
                for path in restored { trashed[path] = nil }
                refreshSoon()
            }
            if case .finished(let shown) = cleanupState, shown.id == record.id {
                cleanupState = .finished(updated)
            }
        }
    }

    func deleteFromTrash(_ record: CleanupRecord) {
        Task {
            let updated = await Task.detached { Cleaner().deletePermanently(record) }.value
            self.store(updated)
            volume = VolumeInfo.of(path: "/")
            if case .finished(let shown) = cleanupState, shown.id == record.id {
                cleanupState = .finished(updated)
            }
        }
    }

    func closeReview() {
        showingReview = false
        if case .running = cleanupState { return }
        cleanupState = .reviewing
    }

    /// Inserts or replaces a run in the undo log and saves it.
    private func store(_ record: CleanupRecord) {
        if let index = history.firstIndex(where: { $0.id == record.id }) {
            history[index] = record
        } else {
            history.insert(record, at: 0)
        }
        log.save(history)
    }

    private static func index(_ targets: [DevTarget]) -> [String: DevTarget] {
        var index: [String: DevTarget] = [:]
        var stack = targets
        while let target = stack.popLast() {
            index[target.id] = target
            stack += target.children
        }
        return index
    }

    func refreshAccess() {
        let granted = FullDiskAccess.isGranted
        if granted != hasFullDiskAccess {
            withAnimation(.smooth) { hasFullDiskAccess = granted }
        }
    }
}

/// Every screen that can be pushed. Each list row opens one of these; nothing expands in place.
enum Route: Hashable {
    case category(StorageCategory)
    case folder(FolderRoute)
    case developer
    case devGroup(DevGroup)
    case devTarget(String)
    case duplicates
    case duplicateGroup(String)
    case apps
    case app(String)
    case orphans
}

/// A folder pushed onto the navigation stack. DirNode is a class, so identity is the key.
struct FolderRoute: Hashable {
    let node: DirNode
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.node === rhs.node }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(node)) }
}
