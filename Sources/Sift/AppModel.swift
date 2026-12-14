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

        Task {
            let result = await scanner.scan(path: "/")
            poller.cancel()
            let (breakdown, largest, developer) = await Task.detached(priority: .userInitiated) {
                let developer = DeveloperAnalyzer(result: result).analyze()
                var rules = CategoryRules()
                rules.add(paths: developer.projectPaths, as: .developer)
                return (StorageBreakdown.compute(for: result, rules: rules),
                        result.root.largestFiles(limit: 30), developer)
            }.value
            withAnimation(.smooth(duration: 0.5)) {
                self.result = result
                self.breakdown = breakdown
                self.largestFiles = largest
                self.developer = developer
                self.developerIndex = Self.index(developer.targets)
                self.devSelection = developer.defaultSelection
                self.progress = scanner.progress.snapshot
                self.lastScanDate = .now
                self.phase = .finished
            }
            self.scanner = nil
        }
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
        let targets = removableSelection.sorted { $0.bytes > $1.bytes }
        guard !targets.isEmpty else { return }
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
        store(record)
        volume = VolumeInfo.of(path: "/")
        withAnimation(.smooth) { cleanupState = .finished(record) }
    }

    func putBack(_ record: CleanupRecord) {
        Task {
            let updated = await Task.detached { Cleaner().putBack(record) }.value
            self.store(updated)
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
}

/// A folder pushed onto the navigation stack. DirNode is a class, so identity is the key.
struct FolderRoute: Hashable {
    let node: DirNode
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.node === rhs.node }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(node)) }
}
