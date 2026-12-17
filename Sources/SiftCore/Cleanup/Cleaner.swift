import Foundation

/// How an item is removed.
public enum CleanupMethod: Sendable, Equatable {
    /// Moved to the Trash: can be put back until the Trash is emptied.
    case trash
    /// Removed by the tool that owns it (e.g. `xcrun simctl delete`). Cannot be put back.
    case tool(executable: String, arguments: [String])
    /// A command run through the login shell, so tools on the user's PATH are found.
    case shell(String)
    /// Sift does not remove it; the text says where to do it.
    case manual(String)

    public var canPutBack: Bool { self == .trash }

    public var summary: String {
        switch self {
        case .trash: "Moves to the Trash"
        case .tool(_, let arguments) where arguments.first == "simctl": "Deleted by Xcode's simulator tool"
        case .tool(let executable, _): "Removed by \((executable as NSString).lastPathComponent)"
        case .shell(let command): "Runs \(command)"
        case .manual(let text): text
        }
    }
}

/// Anything Sift can remove: a developer item, a duplicate copy, an app with its leftovers.
public struct CleanupItem: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let bytes: UInt64
    public let paths: [String]
    public let method: CleanupMethod

    public init(id: String, title: String, bytes: UInt64, paths: [String], method: CleanupMethod = .trash) {
        self.id = id
        self.title = title
        self.bytes = bytes
        self.paths = paths
        self.method = method
    }
}

extension DevTarget {
    public var cleanupItem: CleanupItem {
        CleanupItem(id: id, title: title, bytes: bytes, paths: paths, method: method)
    }
}

/// What happened to one item in a cleanup.
public struct CleanupEntry: Codable, Sendable, Identifiable {
    public enum Outcome: Codable, Sendable, Equatable {
        case removed
        case failed(String)
        case skipped(String)
        case restored
        case purged
    }

    /// Where a path went in the Trash.
    public struct Move: Codable, Sendable, Equatable {
        public let original: String
        public let trashed: String
    }

    public let id: String
    public let title: String
    public let bytes: UInt64
    public let method: String
    public var moves: [Move]
    public var outcome: Outcome
}

/// One cleanup run, kept in the undo log.
public struct CleanupRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let date: Date
    public var entries: [CleanupEntry]

    /// Items moved to the Trash and still there.
    public var inTrash: [CleanupEntry] {
        entries.filter { $0.outcome == .removed && !$0.moves.isEmpty }
    }

    public var trashBytes: UInt64 { inTrash.reduce(0) { $0 + $1.bytes } }

    /// Items their own tool removed (no Trash involved).
    public var removedByTools: [CleanupEntry] {
        entries.filter { $0.outcome == .removed && $0.moves.isEmpty }
    }

    public var failures: [CleanupEntry] {
        entries.filter { if case .failed = $0.outcome { true } else { false } }
    }

    public var removedBytes: UInt64 {
        entries.filter { $0.outcome == .removed || $0.outcome == .purged }.reduce(0) { $0 + $1.bytes }
    }
}

/// Paths Sift refuses to touch, whatever a rule says.
public enum CleanupSafety {
    /// Why a path must not be removed, or nil when it may be.
    public static func refusal(for path: String, home: String) -> String? {
        // No ".", ".." or "//" tricks. (standardizingPath would also rewrite /private/var → /var.)
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return "The path isn't a plain absolute path."
        }

        let protected = ([
            "/", "/System", "/Library", "/Applications", "/Users", "/usr", "/bin", "/sbin", "/private", "/opt",
            home, home + "/Library", home + "/Documents", home + "/Desktop", home + "/Downloads",
            home + "/Pictures", home + "/Movies", home + "/Music", home + "/Applications",
            home + "/Library/Developer", home + "/Library/Android", home + "/Library/Android/sdk",
            home + "/Library/Application Support", home + "/Library/Caches", home + "/.android", home + "/.gradle",
        ] as Set<String>).union(AppLeftovers.libraryFolders.map { home + "/Library/" + $0 })
        if protected.contains(path) { return "Sift never removes this folder." }

        if path.hasPrefix(home + "/") {
            let depth = path.dropFirst(home.count + 1).split(separator: "/").count
            if depth < 2 { return "Too close to the top of your home folder." }
            return nil
        }
        if path.hasPrefix("/Library/Developer/") { return nil }
        // An app bundle directly in /Applications or one folder down (/Applications/Utilities).
        if path.hasPrefix("/Applications/"), path.hasSuffix(".app"),
           path.dropFirst("/Applications/".count).split(separator: "/").count <= 2 {
            return nil
        }
        return "Outside your home folder."
    }
}

/// Removes developer items and undoes removals.
public struct Cleaner: Sendable {
    let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    /// Removes each item by its method. Blocking; call off the main thread.
    public func clean(_ items: [CleanupItem], progress: @Sendable (Int, CleanupItem) -> Void = { _, _ in }) -> CleanupRecord {
        var entries: [CleanupEntry] = []
        for (index, item) in items.enumerated() {
            progress(index, item)
            entries.append(clean(item))
        }
        return CleanupRecord(id: UUID(), date: .now, entries: entries)
    }

    public func clean(_ targets: [DevTarget]) -> CleanupRecord {
        clean(targets.map(\.cleanupItem))
    }

    private func clean(_ target: CleanupItem) -> CleanupEntry {
        var entry = CleanupEntry(id: target.id, title: target.title, bytes: target.bytes,
                                 method: target.method.summary, moves: [], outcome: .removed)
        switch target.method {
        case .manual(let text):
            entry.outcome = .skipped(text)

        case .tool(let executable, let arguments):
            let result = Shell.execute(executable, arguments)
            entry.outcome = result.status == 0 ? .removed : .failed(result.message)

        case .shell(let command):
            let result = Shell.execute("/bin/zsh", ["-lc", command])
            entry.outcome = result.status == 0 ? .removed : .failed(result.message)

        case .trash:
            var problems: [String] = []
            var present = 0
            for path in target.paths {
                var info = stat()
                guard lstat(path, &info) == 0 else { continue } // already gone: nothing to do
                present += 1
                if let reason = CleanupSafety.refusal(for: path, home: home) {
                    problems.append("\((path as NSString).lastPathComponent): \(reason)")
                    continue
                }
                do {
                    var landed: NSURL?
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &landed)
                    if let landed = landed?.path {
                        entry.moves.append(.init(original: path, trashed: landed))
                    }
                } catch {
                    problems.append("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
                }
            }
            if present == 0 {
                entry.outcome = .skipped("Already gone.")
            } else if !problems.isEmpty {
                entry.outcome = .failed(problems.joined(separator: "\n"))
            }
        }
        return entry
    }

    /// Moves everything still in the Trash back where it was.
    public func putBack(_ record: CleanupRecord) -> CleanupRecord {
        var record = record
        let fm = FileManager.default
        for index in record.entries.indices where !record.entries[index].moves.isEmpty {
            var restoredAll = true
            for move in record.entries[index].moves {
                guard fm.fileExists(atPath: move.trashed), !fm.fileExists(atPath: move.original) else {
                    restoredAll = false
                    continue
                }
                do {
                    try fm.createDirectory(atPath: (move.original as NSString).deletingLastPathComponent,
                                           withIntermediateDirectories: true)
                    try fm.moveItem(atPath: move.trashed, toPath: move.original)
                } catch {
                    restoredAll = false
                }
            }
            record.entries[index].outcome = restoredAll
                ? .restored
                : .failed("Some items were no longer in the Trash, or their place was taken.")
        }
        return record
    }

    /// Permanently deletes this run's items from the Trash. Cannot be undone.
    public func deletePermanently(_ record: CleanupRecord) -> CleanupRecord {
        var record = record
        let fm = FileManager.default
        let trash = (try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?.path
        for index in record.entries.indices where record.entries[index].outcome == .removed {
            for move in record.entries[index].moves {
                // Only ever delete inside the Trash.
                guard let trash, move.trashed.hasPrefix(trash + "/") else { continue }
                try? fm.removeItem(atPath: move.trashed)
            }
            if !record.entries[index].moves.isEmpty {
                record.entries[index].outcome = .purged
            }
        }
        return record
    }
}

// MARK: - Emptying the Trash

/// What emptying the Trash did.
public struct EmptyTrashResult: Sendable, Equatable {
    public let removedItems: Int
    public let removedBytes: UInt64
    /// Names of items that could not be deleted, with the reason.
    public let failures: [String]
}

extension Cleaner {
    /// The current user's Trash folder.
    public static var trashFolder: String? {
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?.path
    }

    /// Permanently deletes everything directly inside the Trash folder. Cannot be undone.
    /// Only acts on a folder named `.Trash`, so a wrong path can never wipe anything else.
    public func emptyTrash(at folder: String? = Cleaner.trashFolder) -> EmptyTrashResult {
        guard let folder, (folder as NSString).lastPathComponent == ".Trash" else {
            return EmptyTrashResult(removedItems: 0, removedBytes: 0, failures: ["Couldn't find the Trash."])
        }
        let fm = FileManager.default
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: folder)
        } catch {
            return EmptyTrashResult(removedItems: 0, removedBytes: 0, failures: [error.localizedDescription])
        }
        var removed = 0
        var bytes: UInt64 = 0
        var failures: [String] = []
        for name in names where name != ".DS_Store" {
            let path = folder + "/" + name
            let size = Self.allocatedSize(path)
            do {
                try fm.removeItem(atPath: path)
                removed += 1
                bytes += size
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        try? fm.removeItem(atPath: folder + "/.DS_Store")
        return EmptyTrashResult(removedItems: removed, removedBytes: bytes, failures: failures)
    }

    /// Marks entries whose items are no longer in the Trash as deleted, so Put Back isn't offered.
    public func forgetEmptied(_ record: CleanupRecord) -> CleanupRecord {
        var record = record
        let fm = FileManager.default
        for index in record.entries.indices where record.entries[index].outcome == .removed {
            let moves = record.entries[index].moves
            if !moves.isEmpty, moves.allSatisfy({ !fm.fileExists(atPath: $0.trashed) }) {
                record.entries[index].outcome = .purged
            }
        }
        return record
    }

    /// Space a file or folder takes on disk.
    static func allocatedSize(_ path: String) -> UInt64 {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true || values.isSymbolicLink == true {
            return UInt64(values.totalFileAllocatedSize ?? 0)
        }
        var total: UInt64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        while let item = walker?.nextObject() as? URL {
            total += UInt64((try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

/// Saved cleanup runs, newest first, in Application Support.
public struct CleanupLog: Sendable {
    public let url: URL
    public static let keep = 30

    public init(url: URL = CleanupLog.standardURL) {
        self.url = url
    }

    public static var standardURL: URL {
        URL.applicationSupportDirectory.appending(path: "Sift/cleanups.json")
    }

    public func load() -> [CleanupRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([CleanupRecord].self, from: data)) ?? []
    }

    public func save(_ records: [CleanupRecord]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Array(records.prefix(Self.keep))) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
