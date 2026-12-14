import CoreServices
import Foundation

/// Collects the folders that changed since a scan, using FSEvents.
///
/// FSEvents reports folders, not files: an event for a folder means its own entries changed.
/// So re-reading just those folders brings the scan up to date, without walking the disk.
public final class ChangeWatcher: @unchecked Sendable {
    public struct Changes: Sendable {
        /// Folders whose own entries changed.
        public var folders: Set<String> = []
        /// Folders whose whole subtree must be re-read (events were coalesced).
        public var subtrees: Set<String> = []
        /// FSEvents lost track (history dropped, root moved): only a full scan is accurate.
        public var needsFullScan = false
        public var isEmpty: Bool { folders.isEmpty && subtrees.isEmpty && !needsFullScan }
        public var count: Int { folders.count + subtrees.count }
    }

    private let lock = NSLock()
    private var changes = Changes()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "sift.watcher")
    private let root: String
    private let since: FSEventStreamEventId
    /// Called on a background queue whenever new changes arrive.
    public var onChange: (@Sendable (Int) -> Void)?

    /// The id to pass as `since`: take it just before a scan starts, so nothing slips between.
    public static var now: FSEventStreamEventId { FSEventsGetCurrentEventId() }

    public init(root: String = "/", since: FSEventStreamEventId) {
        self.root = root
        self.since = since
    }

    deinit { stop() }

    public func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<ChangeWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.record(list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, since, 1.0, flags) else {
            lock.withLock { changes.needsFullScan = true }
            return
        }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    public var pending: Changes { lock.withLock { changes } }

    /// Returns what changed and starts collecting afresh.
    public func take() -> Changes {
        lock.withLock {
            defer { changes = Changes() }
            return changes
        }
    }

    func record(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        let lost = UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                          | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged)
        let rescanSubdirs = UInt32(kFSEventStreamEventFlagMustScanSubDirs)
        let historyDone = UInt32(kFSEventStreamEventFlagHistoryDone)
        let count = lock.withLock {
            for (path, flag) in zip(paths, flags) where flag & historyDone == 0 {
                if flag & lost != 0 { changes.needsFullScan = true; continue }
                let folder = Self.normalize(path)
                if flag & rescanSubdirs != 0 { changes.subtrees.insert(folder) } else { changes.folders.insert(folder) }
            }
            return changes.count
        }
        onChange?(count)
    }

    /// FSEvents may report the data volume's real path; the scan uses the firmlinked one.
    static func normalize(_ path: String) -> String {
        var path = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let data = "/System/Volumes/Data"
        if path.hasPrefix(data + "/") { path = String(path.dropFirst(data.count)) }
        return path
    }
}

/// Brings a finished scan up to date by re-reading only the folders that changed.
public enum IncrementalScan {
    /// More changed folders than this, and a full scan is about as fast.
    public static let limit = 20_000

    /// A folder to re-read, and the fresh copy of it.
    public struct Patch: @unchecked Sendable {
        let node: DirNode
        let fresh: DirNode
        let recursive: Bool
    }

    /// The tree folders to re-read: for each change, the deepest folder the tree already has.
    /// A folder created since the scan is picked up by re-reading its parent.
    static func targets(for changes: ChangeWatcher.Changes, in result: ScanResult,
                        excluded: Set<String>) -> [(node: DirNode, recursive: Bool)] {
        var picked: [ObjectIdentifier: (node: DirNode, recursive: Bool)] = [:]
        func add(_ path: String, recursive: Bool) {
            // A deleted folder: re-read the nearest folder that still exists.
            var path = path
            var recursive = recursive
            while path.count > 1, !FileManager.default.fileExists(atPath: path) {
                path = (path as NSString).deletingLastPathComponent
                recursive = false
            }
            guard !excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }),
                  let node = deepestNode(for: path, in: result) else { return }
            let exact = node.path == path
            let key = ObjectIdentifier(node)
            picked[key] = (node, (picked[key]?.recursive ?? false) || (recursive && exact))
        }
        changes.folders.forEach { add($0, recursive: false) }
        changes.subtrees.forEach { add($0, recursive: true) }

        // Drop anything inside a folder that is re-read whole.
        let wholes = picked.values.filter(\.recursive).map(\.node)
        return picked.values.filter { entry in
            !wholes.contains { whole in whole !== entry.node && isAncestor(whole, of: entry.node) }
        }
    }

    static func deepestNode(for path: String, in result: ScanResult) -> DirNode? {
        if path == result.rootPath { return result.root }
        let prefix = result.rootPath == "/" ? "/" : result.rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var node = result.root
        for part in path.dropFirst(prefix.count).split(separator: "/") {
            guard let next = node.child(named: String(part)) else { break }
            node = next
        }
        return node
    }

    static func isAncestor(_ ancestor: DirNode, of node: DirNode) -> Bool {
        var current = node.parent
        while let candidate = current {
            if candidate === ancestor { return true }
            current = candidate.parent
        }
        return false
    }

    /// Reads the changed folders again. Safe off the main thread: it only reads the old tree.
    /// Returns nil when a full scan is the better choice.
    public static func scan(_ changes: ChangeWatcher.Changes, in result: ScanResult,
                            options: ScanOptions = .standard) -> [Patch]? {
        if changes.needsFullScan || changes.count > limit { return nil }
        let targets = targets(for: changes, in: result, excluded: options.excludedPaths)
        // A changed root folder with a recursive rescan is a full scan.
        if targets.contains(where: { $0.recursive && $0.node === result.root }) { return nil }

        var patches: [Patch] = []
        for target in targets {
            var shallow = options
            if !target.recursive {
                // Skip the subfolders we already have: their own changes come as their own events.
                shallow.excludedPaths.formUnion(target.node.children.map(\.path))
            }
            shallow.threadCount = target.recursive ? options.threadCount : 1
            let fresh = DiskScanner(options: shallow).scanBlocking(path: target.node.path).root
            patches.append(Patch(node: target.node, fresh: fresh, recursive: target.recursive))
        }
        return patches
    }

    /// Splices the fresh folders into the tree and fixes the totals above them.
    /// Mutates the tree: call it where nothing else reads the tree (the main actor).
    public static func apply(_ patches: [Patch], to result: ScanResult, duration: Duration) -> ScanResult {
        let fm = FileManager.default
        for patch in patches {
            let node = patch.node
            var children = patch.fresh.children
            if !patch.recursive {
                // Old subfolders were excluded from the re-read: keep those that still exist.
                let fresh = Set(children.map(\.name))
                var isDir: ObjCBool = false
                for old in node.children where !fresh.contains(old.name)
                    && fm.fileExists(atPath: old.path, isDirectory: &isDir) && isDir.boolValue {
                    children.append(old)
                }
            }
            for child in children { child.parent = node }
            node.children = children.sorted { $0.totalBytes > $1.totalBytes }
            node.largeFiles = patch.fresh.largeFiles
            node.ownBytes = patch.fresh.ownBytes
            node.ownFileCount = patch.fresh.ownFileCount
            node.ownKinds = patch.fresh.ownKinds
            node.status = patch.fresh.status
        }
        // Totals, deepest first, for every patched folder and everything above it.
        var dirty: [ObjectIdentifier: (node: DirNode, depth: Int)] = [:]
        for patch in patches {
            var current: DirNode? = patch.node
            while let node = current {
                dirty[ObjectIdentifier(node)] = (node, depth(of: node))
                current = node.parent
            }
        }
        for (node, _) in dirty.values.sorted(by: { $0.depth > $1.depth }) {
            var bytes = node.ownBytes
            var files = UInt64(node.ownFileCount)
            var dirs: UInt64 = 0
            for child in node.children {
                bytes += child.totalBytes
                files += child.totalFiles
                dirs += child.totalDirs + 1
            }
            node.totalBytes = bytes
            node.totalFiles = files
            node.totalDirs = dirs
            node.children.sort { $0.totalBytes > $1.totalBytes }
        }
        return ScanResult(root: result.root, rootPath: result.rootPath, duration: duration,
                          restrictedDirectories: result.restrictedDirectories, wasCancelled: false)
    }

    private static func depth(of node: DirNode) -> Int {
        var depth = 0
        var current = node.parent
        while let parent = current { depth += 1; current = parent.parent }
        return depth
    }
}
