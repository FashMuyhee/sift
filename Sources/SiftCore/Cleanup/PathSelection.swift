import Foundation

/// Files and folders picked for the Trash while browsing, with their sizes.
/// Picking a folder takes in everything below it, so nothing is counted or trashed twice.
public struct PathSelection: Sendable, Equatable {
    public private(set) var bytes: [String: UInt64] = [:]

    public init() {}

    public var isEmpty: Bool { bytes.isEmpty }
    public var count: Int { bytes.count }
    public var totalBytes: UInt64 { bytes.values.reduce(0, +) }

    /// Picked itself (not through a folder above it).
    public func contains(_ path: String) -> Bool { bytes[path] != nil }

    /// A folder above this path is picked, so this path goes with it.
    public func covers(_ path: String) -> Bool {
        bytes.keys.contains { path.hasPrefix($0 + "/") }
    }

    public mutating func toggle(_ path: String, bytes size: UInt64) {
        if bytes[path] != nil {
            bytes[path] = nil
        } else {
            pick(path, bytes: size)
        }
    }

    /// Picks the path unless it is already picked, itself or through a folder above it.
    public mutating func pick(_ path: String, bytes size: UInt64) {
        guard bytes[path] == nil, !covers(path) else { return }
        // The folder now stands for anything picked inside it.
        bytes = bytes.filter { !$0.key.hasPrefix(path + "/") }
        bytes[path] = size
    }

    public mutating func remove(_ paths: some Sequence<String>) {
        for path in paths { bytes[path] = nil }
    }

    public mutating func removeAll() { bytes = [:] }

    /// What to hand the cleaner, largest first.
    public var items: [CleanupItem] {
        bytes.sorted { $0.value > $1.value }.map { path, size in
            CleanupItem(id: Self.id(for: path), title: (path as NSString).lastPathComponent, bytes: size, paths: [path])
        }
    }

    public static let idPrefix = "path:"
    public static func id(for path: String) -> String { idPrefix + path }
}
