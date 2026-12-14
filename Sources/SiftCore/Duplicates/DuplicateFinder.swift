import CryptoKit
import Foundation

/// One copy of a duplicated file.
public struct DuplicateFile: Sendable, Identifiable, Hashable {
    public let path: String
    public let modified: Date
    public let kind: FileKind
    /// Space this copy alone uses. An APFS clone shares its blocks, so deleting it frees little.
    public let privateBytes: UInt64
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

/// Files with identical contents. The first file is the suggested one to keep.
public struct DuplicateGroup: Sendable, Identifiable {
    public let id: String
    /// Size of one copy.
    public let bytes: UInt64
    public internal(set) var files: [DuplicateFile]

    public var kind: FileKind { files[0].kind }
    public var name: String { files[0].name }
    /// What removing every copy but the first frees.
    public var reclaimableBytes: UInt64 { files.dropFirst().reduce(0) { $0 + $1.privateBytes } }
    public var extraCopies: ArraySlice<DuplicateFile> { files.dropFirst() }

    /// The same group with only these copies.
    public func keeping(_ files: [DuplicateFile]) -> DuplicateGroup {
        DuplicateGroup(id: id, bytes: bytes, files: files)
    }
}

/// Finds identical files among the scan's individually listed files (1 MB and up).
///
/// Three passes, each cheaper than the next: equal size, then a hash of the first and last
/// 64 KB, then a full SHA-256. Only files that survive a pass are read by the next one.
public struct DuplicateFinder: Sendable {
    public let home: String
    public var minimumBytes: UInt64 = 1 << 20

    /// Folders whose files belong to an app or a library, where removing a copy breaks it.
    static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "kext", "xpc", "appex",
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle",
        "logicx", "band", "xcarchive", "xcodeproj", "xcworkspace", "sparsebundle", "photolibrary",
    ]
    /// A folder holding any of these is a code project or a site.
    static let projectMarkers: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", "vendor", "wp-includes", "wp-content",
        ".venv", "venv", "Pods", ".idea", ".vscode", ".gradle", "src",
    ]
    /// Databases and their journals: two identical ones are still two databases.
    static let dataExtensions: Set<String> = [
        "ibd", "frm", "myd", "myi", "sqlite", "sqlite3", "db", "wal", "shm", "realm", "mdf", "ldf", "lock",
    ]
    static let skippedFolders: Set<String> = ["node_modules", "Pods", "DerivedData", "Library", "build", "target"]

    public init(home: String = NSHomeDirectory(), minimumBytes: UInt64 = 1 << 20) {
        self.home = home
        self.minimumBytes = minimumBytes
    }

    /// Candidates: files in your own folders, never inside ~/Library, packages, code projects,
    /// hidden or build folders, and never databases.
    public func candidates(in result: ScanResult) -> [LocatedFile] {
        guard let start = result.node(at: home) else { return [] }
        var files: [LocatedFile] = []
        var stack = [start]
        while let node = stack.popLast() {
            for file in node.largeFiles where file.bytes >= minimumBytes && !file.name.hasPrefix(".")
                && !Self.dataExtensions.contains((file.name as NSString).pathExtension.lowercased()) {
                files.append(LocatedFile(file: file, directory: node))
            }
            for child in node.children where Self.shouldEnter(child.name) {
                // A project's files belong to the project, even when two are identical.
                if child.children.contains(where: { Self.projectMarkers.contains($0.name) }) { continue }
                stack.append(child)
            }
        }
        return files
    }

    static func shouldEnter(_ name: String) -> Bool {
        if name.hasPrefix(".") || skippedFolders.contains(name) { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty || !packageExtensions.contains(ext)
    }

    /// Runs all three passes. `progress` gets 0...1 by bytes read; `isCancelled` is polled.
    public func find(in result: ScanResult,
                     progress: @Sendable (Double) -> Void = { _ in },
                     isCancelled: @Sendable () -> Bool = { false }) -> [DuplicateGroup] {
        // Pass 1: same size.
        let bySize = Dictionary(grouping: candidates(in: result)) { $0.file.bytes }
            .values.filter { $0.count > 1 }
        let sameSize = bySize.flatMap { $0 }
        guard !sameSize.isEmpty else { progress(1); return [] }

        // Pass 2: first and last 64 KB.
        let partial = Self.hashAll(sameSize.map(\.path), isCancelled: isCancelled, using: Self.partialHash)
        progress(0.15)
        var survivors: [[LocatedFile]] = []
        for group in bySize {
            let split = Dictionary(grouping: group) { partial[$0.path] }
            for (key, files) in split where key != nil && files.count > 1 { survivors.append(files) }
        }

        // Pass 3: whole file.
        let toRead = survivors.flatMap { $0 }
        let totalBytes = max(1, toRead.reduce(0) { $0 + $1.file.bytes })
        let counter = ByteCounter()
        let full = Self.hashAll(toRead.map(\.path), isCancelled: isCancelled) { path in
            Self.fullHash(path) { read in
                let done = counter.add(read)
                progress(0.15 + 0.85 * Double(done) / Double(totalBytes))
            }
        }
        if isCancelled() { return [] }

        var groups: [DuplicateGroup] = []
        for files in survivors {
            for (hash, same) in Dictionary(grouping: files, by: { full[$0.path] }) where hash != nil && same.count > 1 {
                let copies = same.map { located in
                    DuplicateFile(path: located.path, modified: located.file.modified, kind: located.file.kind,
                                  privateBytes: Self.privateSize(located.path) ?? located.file.bytes)
                }
                var group = DuplicateGroup(id: hash!, bytes: same[0].file.bytes, files: copies)
                group.files = keeperFirst(group.files)
                if group.reclaimableBytes > 0 { groups.append(group) }
            }
        }
        progress(1)
        return groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    /// Keep the copy that looks most deliberate: not in Downloads or Desktop, the oldest, the shortest path.
    func keeperFirst(_ files: [DuplicateFile]) -> [DuplicateFile] {
        let transient = ["/Downloads/", "/Desktop/", "/.Trash/"].map { home + $0 }
        func score(_ file: DuplicateFile) -> Int { transient.contains { file.path.hasPrefix($0) } ? 1 : 0 }
        return files.sorted {
            if score($0) != score($1) { return score($0) < score($1) }
            if $0.modified != $1.modified { return $0.modified < $1.modified }
            return $0.path.count < $1.path.count
        }
    }

    // MARK: Hashing

    private static func hashAll(_ paths: [String], isCancelled: @Sendable () -> Bool,
                                using hash: @Sendable (String) -> String?) -> [String: String] {
        let results = UnsafeResults(count: paths.count)
        DispatchQueue.concurrentPerform(iterations: paths.count) { index in
            if isCancelled() { return }
            results.set(index, hash(paths[index]))
        }
        var map: [String: String] = [:]
        for (index, path) in paths.enumerated() {
            if let value = results.get(index) { map[path] = value }
        }
        return map
    }

    static func partialHash(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let chunk = 64 * 1024
        var hasher = SHA256()
        guard let head = try? handle.read(upToCount: chunk) else { return nil }
        hasher.update(data: head)
        if let end = try? handle.seekToEnd(), end > UInt64(chunk * 2) {
            try? handle.seek(toOffset: end - UInt64(chunk))
            if let tail = try? handle.read(upToCount: chunk) { hasher.update(data: tail) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fullHash(_ path: String, onRead: (UInt64) -> Void = { _ in }) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // read(upToCount:) throws on a read error and returns nil (not empty data) at the end.
            let chunk: Result<Data?, Error> = autoreleasepool { Result { try handle.read(upToCount: 1 << 20) } }
            guard case .success(let data) = chunk else { return nil }
            guard let data, !data.isEmpty else { break }
            hasher.update(data: data)
            onRead(UInt64(data.count))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Bytes that only this file uses (APFS `ATTR_CMNEXT_PRIVATESIZE`); nil if the volume can't say.
    static func privateSize(_ path: String) -> UInt64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(0x8000_0000) // ATTR_CMN_RETURNED_ATTRS
        list.forkattr = attrgroup_t(0x0000_0008)   // ATTR_CMNEXT_PRIVATESIZE (forkattr with the flag below)
        var buffer = [UInt8](repeating: 0, count: 64)
        let status = buffer.withUnsafeMutableBytes { raw in
            getattrlist(path, &list, raw.baseAddress, raw.count, UInt32(0x20)) // FSOPT_ATTR_CMN_EXTENDED
        }
        guard status == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            let returned = raw.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            guard returned.forkattr & 0x8 != 0 else { return nil }
            let value = raw.loadUnaligned(fromByteOffset: 4 + MemoryLayout<attribute_set_t>.size, as: Int64.self)
            return UInt64(max(0, value))
        }
    }
}

/// Write-once slots filled from concurrentPerform; each index is written by one thread only.
private final class UnsafeResults: @unchecked Sendable {
    private var values: [String?]
    private let lock = NSLock()
    init(count: Int) { values = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ value: String?) { lock.withLock { values[index] = value } }
    func get(_ index: Int) -> String? { lock.withLock { values[index] } }
}

private final class ByteCounter: @unchecked Sendable {
    private var total: UInt64 = 0
    private let lock = NSLock()
    func add(_ bytes: UInt64) -> UInt64 { lock.withLock { total += bytes; return total } }
}
