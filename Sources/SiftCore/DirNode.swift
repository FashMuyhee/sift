import Foundation

/// A file big enough to be listed on its own (see `ScanOptions.largeFileThreshold`).
public struct FileEntry: Sendable, Hashable {
    public let name: String
    /// Allocated size on disk.
    public let bytes: UInt64
    public let kind: FileKind
    public let modified: Date
}

/// One directory in the scanned tree.
///
/// Files below the large-file threshold are not stored individually: they only add to
/// `ownBytes`, `ownFileCount` and `ownKinds`. That keeps a multi-million-file scan in memory.
///
/// Thread safety: during a scan a node is mutated only by the worker that reads its
/// directory, and it is handed to the next worker through a lock. After the scan the tree
/// is read-only, which is why `@unchecked Sendable` is sound here.
public final class DirNode: @unchecked Sendable, Identifiable {
    public enum Status: UInt8, Sendable {
        case ok
        /// Could not be opened (usually missing Full Disk Access).
        case restricted
        /// Opened, but reading stopped partway through.
        case partial
    }

    public let name: String
    public internal(set) unowned(unsafe) var parent: DirNode?

    public internal(set) var children: [DirNode] = []
    public internal(set) var largeFiles: [FileEntry] = []
    public internal(set) var ownBytes: UInt64 = 0
    public internal(set) var ownFileCount: UInt32 = 0
    public internal(set) var ownKinds = KindTotals()
    public internal(set) var status: Status = .ok

    // Filled in by rollUp() once the scan is complete.
    public internal(set) var totalBytes: UInt64 = 0
    public internal(set) var totalFiles: UInt64 = 0
    public internal(set) var totalDirs: UInt64 = 0

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    init(name: String, parent: DirNode?) {
        self.name = name
        self.parent = parent
    }

    /// Absolute path, rebuilt from the parent chain (the root's name is its full path).
    public var path: String {
        var parts: [String] = []
        var node: DirNode? = self
        while let current = node {
            parts.append(current.name)
            node = current.parent
        }
        parts.reverse()
        guard parts.count > 1 else { return parts[0] }
        let rest = parts.dropFirst().joined(separator: "/")
        return parts[0] == "/" ? "/" + rest : parts[0] + "/" + rest
    }

    public func child(named name: String) -> DirNode? {
        children.first { $0.name == name }
    }

    /// Computes totals bottom-up and sorts children and files largest first.
    /// Iterative, because node_modules trees can nest deeply.
    func rollUp() {
        var order: [DirNode] = []
        var stack: [DirNode] = [self]
        while let node = stack.popLast() {
            order.append(node)
            stack.append(contentsOf: node.children)
        }
        for node in order.reversed() {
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
            node.largeFiles.sort { $0.bytes > $1.bytes }
        }
    }
}

/// A large file together with the folder it lives in.
public struct LocatedFile: Sendable {
    public let file: FileEntry
    public let directory: DirNode
    public var path: String { directory.path + "/" + file.name }
}

extension DirNode {
    /// The `limit` largest individually tracked files anywhere under this node.
    public func largestFiles(limit: Int) -> [LocatedFile] {
        var all: [LocatedFile] = []
        var stack: [DirNode] = [self]
        while let node = stack.popLast() {
            for file in node.largeFiles { all.append(LocatedFile(file: file, directory: node)) }
            stack.append(contentsOf: node.children)
        }
        all.sort { $0.file.bytes > $1.file.bytes }
        return Array(all.prefix(limit))
    }
}
