import Foundation

/// Capacity of the volume that holds a path, as Finder and System Settings report it.
public struct VolumeInfo: Sendable {
    public let name: String
    public let totalBytes: UInt64
    /// Free space including purgeable space macOS can reclaim on demand.
    public let availableBytes: UInt64

    public var usedBytes: UInt64 { totalBytes > availableBytes ? totalBytes - availableBytes : 0 }

    public static func of(path: String = "/") -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity else { return nil }
        return VolumeInfo(
            name: values.volumeLocalizedName ?? "Macintosh HD",
            totalBytes: UInt64(max(0, total)),
            availableBytes: UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? 0))
        )
    }
}

extension UInt64 {
    /// "12.4 GB", using decimal units like Finder.
    public var formattedBytes: String {
        Int64(clamping: self).formatted(.byteCount(style: .file))
    }
}
