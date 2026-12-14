import Darwin
import Foundation

public struct ScanOptions: Sendable {
    /// Files at least this large are kept individually; smaller ones only count toward totals.
    public var largeFileThreshold: UInt64 = 1 << 20
    /// Absolute paths never descended into.
    public var excludedPaths: Set<String> = []
    /// Skip mount points whose device is not one of the scanned volumes (external disks, network shares).
    public var stayOnScannedVolumes = true
    public var threadCount = max(2, ProcessInfo.processInfo.activeProcessorCount)

    public init() {}

    /// Defaults for scanning the startup disk. `/System/Volumes` holds the Data volume
    /// (already reached through the firmlinks in `/`), so scanning it would count everything twice.
    public static var standard: ScanOptions {
        var options = ScanOptions()
        options.excludedPaths = ["/System/Volumes", "/Volumes", "/dev", "/net", "/home", "/Network"]
        return options
    }
}

public struct ScanResult: Sendable {
    public let root: DirNode
    public let rootPath: String
    public let duration: Duration
    /// Directories that could not be opened, usually for lack of Full Disk Access.
    public let restrictedDirectories: Int
    public let wasCancelled: Bool

    public var totalBytes: UInt64 { root.totalBytes }
    public var fileCount: UInt64 { root.totalFiles }
    public var directoryCount: UInt64 { root.totalDirs + 1 }
}

/// Live counters a UI can poll while a scan runs.
public final class ScanProgress: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var files: UInt64 = 0
        public var directories: UInt64 = 0
        public var bytes: UInt64 = 0
        public var currentPath = ""
        public init() {}
    }

    private let lock = NSLock()
    private var state = Snapshot()

    public var snapshot: Snapshot { lock.withLock { state } }

    func reset() { lock.withLock { state = Snapshot() } }

    func add(files: UInt64, directories: UInt64, bytes: UInt64, currentPath: String) {
        lock.withLock {
            state.files += files
            state.directories += directories
            state.bytes += bytes
            state.currentPath = currentPath
        }
    }
}

/// Parallel disk scanner built on `getattrlistbulk(2)`, which returns the name, type and
/// allocated size of many directory entries in one system call.
public final class DiskScanner: @unchecked Sendable {
    public let options: ScanOptions
    public let progress = ScanProgress()

    private let jobLock = NSLock()
    private var currentJob: ScanJob?

    public init(options: ScanOptions = .standard) {
        self.options = options
    }

    public func cancel() {
        jobLock.withLock { currentJob }?.cancel()
    }

    /// Scans on dedicated threads, so it never blocks Swift's cooperative thread pool.
    public func scan(path: String) async -> ScanResult {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: self.scanBlocking(path: path)) }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    public func scanBlocking(path: String) -> ScanResult {
        let clock = ContinuousClock()
        let start = clock.now
        let rootPath = Self.resolve(path)
        progress.reset()

        let job = ScanJob(rootPath: rootPath, options: options, progress: progress)
        jobLock.withLock { currentJob = job }
        job.run()
        jobLock.withLock { currentJob = nil }

        job.root.rollUp()
        return ScanResult(
            root: job.root,
            rootPath: rootPath,
            duration: start.duration(to: clock.now),
            restrictedDirectories: job.restrictedCount,
            wasCancelled: job.isCancelled
        )
    }

    static func resolve(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

// MARK: - Scan job

private struct WorkItem {
    let node: DirNode
    let path: String
}

private struct HardlinkKey: Hashable {
    let device: Int32
    let inode: UInt64
}

/// Attribute bits from <sys/attr.h>.
private enum Attr {
    static let cmnName: attrgroup_t = 0x0000_0001
    static let cmnDevID: attrgroup_t = 0x0000_0002
    static let cmnObjType: attrgroup_t = 0x0000_0008
    static let cmnModTime: attrgroup_t = 0x0000_0400
    static let cmnFileID: attrgroup_t = 0x0200_0000
    static let cmnError: attrgroup_t = 0x2000_0000
    static let cmnReturnedAttrs: attrgroup_t = 0x8000_0000
    static let dirMountStatus: attrgroup_t = 0x0000_0004
    static let fileLinkCount: attrgroup_t = 0x0000_0001
    static let fileAllocSize: attrgroup_t = 0x0000_0004

    static let mountStatusMountPoint: UInt32 = 0x1
    static let mountStatusTrigger: UInt32 = 0x2

    static let common = cmnReturnedAttrs | cmnName | cmnDevID | cmnObjType | cmnModTime | cmnFileID | cmnError
    static let file = fileLinkCount | fileAllocSize
    static let dir = dirMountStatus
}

private let vtypeDirectory: UInt32 = 2 // VDIR in <sys/vnode.h>

/// One entry decoded from the getattrlistbulk buffer.
private struct RawEntry {
    var name = UnsafeRawBufferPointer(start: nil, count: 0)
    var device: Int32 = 0
    var objectType: UInt32 = 0
    var modifiedSeconds: Int = 0
    var fileID: UInt64 = 0
    var mountStatus: UInt32 = 0
    var linkCount: UInt32 = 1
    var allocatedSize: UInt64 = 0
    var failed = false

    /// Attributes come in a fixed order: returned-attrs set, error, then common, dir and
    /// file attributes in bit order. An attribute missing from the returned set takes no space.
    @inline(__always)
    init(_ entry: UnsafeRawPointer) {
        var p = entry + MemoryLayout<UInt32>.size // skip the entry length
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size

        let common = returned.commonattr
        if common & Attr.cmnError != 0 {
            failed = p.loadUnaligned(as: UInt32.self) != 0
            p += 4
        }
        if common & Attr.cmnName != 0 {
            let offset = Int(p.loadUnaligned(as: Int32.self))
            let length = Int(p.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            name = UnsafeRawBufferPointer(start: p + offset, count: max(0, length - 1)) // drop NUL
            p += 8
        }
        if common & Attr.cmnDevID != 0 {
            device = p.loadUnaligned(as: Int32.self)
            p += 4
        }
        if common & Attr.cmnObjType != 0 {
            objectType = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if common & Attr.cmnModTime != 0 {
            modifiedSeconds = p.loadUnaligned(as: Int.self) // timespec.tv_sec
            p += MemoryLayout<timespec>.size
        }
        if common & Attr.cmnFileID != 0 {
            fileID = p.loadUnaligned(as: UInt64.self)
            p += 8
        }
        if returned.dirattr & Attr.dirMountStatus != 0 {
            mountStatus = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if returned.fileattr & Attr.fileLinkCount != 0 {
            linkCount = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if returned.fileattr & Attr.fileAllocSize != 0 {
            allocatedSize = UInt64(max(0, p.loadUnaligned(as: Int64.self)))
            p += 8
        }
    }
}

private final class ScanJob: @unchecked Sendable {
    let root: DirNode
    let options: ScanOptions
    let progress: ScanProgress
    private let allowedDevices: Set<Int32>

    // Shared work stack. Depth-first (LIFO) keeps the number of pending folders small.
    private let condition = NSCondition()
    private var stack: [WorkItem] = []
    private var active = 0
    private var cancelled = false
    private var restricted = 0

    private let hardlinkLock = NSLock()
    private var seenHardlinks = Set<HardlinkKey>()

    init(rootPath: String, options: ScanOptions, progress: ScanProgress) {
        self.root = DirNode(name: rootPath, parent: nil)
        self.options = options
        self.progress = progress

        var devices = Set<Int32>()
        if let device = Self.device(of: rootPath) { devices.insert(device) }
        // On the startup disk, "/" is the read-only System volume and user data lives on
        // the Data volume, joined by firmlinks. Both belong to "this disk".
        if rootPath == "/", let data = Self.device(of: "/System/Volumes/Data") { devices.insert(data) }
        self.allowedDevices = devices

        stack.append(WorkItem(node: root, path: rootPath))
    }

    var restrictedCount: Int { condition.withLock { restricted } }
    var isCancelled: Bool { condition.withLock { cancelled } }

    func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    func run() {
        let group = DispatchGroup()
        for _ in 0..<max(1, options.threadCount) {
            group.enter()
            let thread = Thread { [self] in
                work()
                group.leave()
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        group.wait()
    }

    private func next() -> WorkItem? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if cancelled { return nil }
            if let item = stack.popLast() {
                active += 1
                return item
            }
            if active == 0 { return nil } // nothing queued and nobody can add more
            condition.wait()
        }
    }

    private func finish(_ children: [WorkItem], restrictedDelta: Int) {
        condition.lock()
        stack.append(contentsOf: children)
        active -= 1
        restricted += restrictedDelta
        if !children.isEmpty || active == 0 { condition.broadcast() }
        condition.unlock()
    }

    private func work() {
        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        var files: UInt64 = 0, bytes: UInt64 = 0, dirs: UInt64 = 0
        var lastPath = ""

        while let item = next() {
            var restrictedDelta = 0
            let children = read(item, buffer: buffer, bufferSize: bufferSize,
                                files: &files, bytes: &bytes, restricted: &restrictedDelta)
            dirs += 1
            lastPath = item.path
            finish(children, restrictedDelta: restrictedDelta)

            if dirs >= 128 {
                progress.add(files: files, directories: dirs, bytes: bytes, currentPath: lastPath)
                files = 0; bytes = 0; dirs = 0
            }
        }
        progress.add(files: files, directories: dirs, bytes: bytes, currentPath: lastPath)
    }

    /// Reads one directory, records its files on the node and returns its subdirectories.
    private func read(_ item: WorkItem, buffer: UnsafeMutableRawPointer, bufferSize: Int,
                      files: inout UInt64, bytes: inout UInt64, restricted: inout Int) -> [WorkItem] {
        let node = item.node
        let fd = item.path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else {
            node.status = .restricted
            restricted += 1
            return []
        }
        defer { close(fd) }

        var request = attrlist(
            bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0,
            commonattr: Attr.common, volattr: 0, dirattr: Attr.dir, fileattr: Attr.file, forkattr: 0
        )
        let prefix = item.path == "/" ? "/" : item.path + "/"
        let threshold = options.largeFileThreshold
        var subdirectories: [WorkItem] = []

        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                node.status = .partial
                break
            }

            var cursor = UnsafeRawPointer(buffer)
            for _ in 0..<Int(count) {
                let length = Int(cursor.loadUnaligned(as: UInt32.self))
                let entry = RawEntry(cursor)
                cursor += length
                if entry.failed || entry.name.isEmpty { continue }

                if entry.objectType == vtypeDirectory {
                    let name = String(decoding: entry.name, as: UTF8.self)
                    let childPath = prefix + name
                    if options.excludedPaths.contains(childPath) { continue }
                    if entry.mountStatus & Attr.mountStatusTrigger != 0 { continue } // autofs
                    if options.stayOnScannedVolumes, entry.mountStatus & Attr.mountStatusMountPoint != 0,
                       let device = Self.device(of: childPath), !allowedDevices.contains(device) {
                        continue
                    }
                    let child = DirNode(name: name, parent: node)
                    node.children.append(child)
                    subdirectories.append(WorkItem(node: child, path: childPath))
                } else {
                    // Regular files, symlinks and everything else that is not a directory.
                    var size = entry.allocatedSize
                    if entry.linkCount > 1, !firstSighting(device: entry.device, inode: entry.fileID) {
                        size = 0 // another hard link to this file was already counted
                    }
                    let kind = FileKind.classify(nameBytes: entry.name)
                    node.ownBytes += size
                    node.ownFileCount &+= 1
                    node.ownKinds[kind] += size
                    files += 1
                    bytes += size
                    if size >= threshold {
                        node.largeFiles.append(FileEntry(
                            name: String(decoding: entry.name, as: UTF8.self),
                            bytes: size,
                            kind: kind,
                            modified: Date(timeIntervalSince1970: TimeInterval(entry.modifiedSeconds))
                        ))
                    }
                }
            }
        }
        return subdirectories
    }

    private func firstSighting(device: Int32, inode: UInt64) -> Bool {
        hardlinkLock.withLock {
            seenHardlinks.insert(HardlinkKey(device: device, inode: inode)).inserted
        }
    }

    static func device(of path: String) -> Int32? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_dev
    }
}
