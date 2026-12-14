import CoreServices
import Foundation

/// An installed app and everything it left in ~/Library.
public struct InstalledApp: Sendable, Identifiable {
    public let path: String
    public let bundleID: String
    public let name: String
    public let version: String?
    public let appBytes: UInt64
    public let lastUsed: Date?
    public let fromAppStore: Bool
    public internal(set) var leftovers: [Leftover]

    public var id: String { path }
    public var leftoverBytes: UInt64 { leftovers.reduce(0) { $0 + $1.bytes } }
    public var totalBytes: UInt64 { appBytes + leftoverBytes }

    /// The app and its leftovers as one cleanup item.
    public func cleanupItem(includingLeftovers: Set<String>? = nil) -> CleanupItem {
        let kept = leftovers.filter { includingLeftovers?.contains($0.path) ?? true }
        return CleanupItem(id: "app:" + path, title: name, bytes: appBytes + kept.reduce(0) { $0 + $1.bytes },
                           paths: [path] + kept.map(\.path))
    }
}

/// A file or folder an app keeps outside its bundle.
public struct Leftover: Sendable, Identifiable, Hashable {
    public let path: String
    public let bytes: UInt64
    /// Where it lives, in words: "Preferences", "Caches", "Sandbox container"…
    public let place: String
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

/// Leftovers of an app that is no longer installed.
public struct OrphanGroup: Sendable, Identifiable {
    public let bundleID: String
    public let leftovers: [Leftover]
    public var id: String { bundleID }
    public var bytes: UInt64 { leftovers.reduce(0) { $0 + $1.bytes } }

    public var cleanupItem: CleanupItem {
        CleanupItem(id: "orphan:" + bundleID, title: bundleID, bytes: bytes, paths: leftovers.map(\.path))
    }
}

/// Where apps keep their data, and how to recognise it.
public enum AppLeftovers {
    /// Folders inside ~/Library searched for an app's files.
    static let libraryFolders = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers",
        "Saved Application State", "HTTPStorages", "WebKit", "Logs", "LaunchAgents",
        "Application Scripts", "Cookies", "Preferences/ByHost",
    ]

    static func place(_ folder: String) -> String {
        switch folder {
        case "Containers": "Sandbox container"
        case "Group Containers": "Shared container"
        case "Saved Application State": "Window state"
        case "HTTPStorages", "Cookies": "Web data"
        case "WebKit": "Web cache"
        case "LaunchAgents": "Background helper"
        case "Application Scripts": "Scripts"
        case "Preferences/ByHost": "Preferences"
        default: folder
        }
    }

    /// Does `entry` (a name inside one of `libraryFolders`) belong to this app?
    /// Matches the bundle id exactly, as a prefix ("id.plist", "id.savedState", "id.helper"),
    /// or a group container ("TEAMID.id"). Matches the app's name only as a whole folder name.
    static func matches(_ entry: String, bundleID: String, name: String?) -> Bool {
        let lower = entry.lowercased()
        let id = bundleID.lowercased()
        if lower == id || lower.hasPrefix(id + ".") { return true }
        if lower.hasSuffix("." + id) || lower.contains("." + id + ".") { return true }
        if let name, name.count >= 4, lower == name.lowercased() { return true }
        return false
    }
}

public struct AppInventory: Sendable {
    public let home: String
    public let applicationFolders: [String]

    public init(home: String = NSHomeDirectory(), applicationFolders: [String]? = nil) {
        self.home = home
        self.applicationFolders = applicationFolders ?? ["/Applications", "/Applications/Utilities", home + "/Applications"]
    }

    /// Installed apps, largest first. Apple's own apps are left out: macOS protects and restores them.
    public func apps(in result: ScanResult?) -> [InstalledApp] {
        let fm = FileManager.default
        let library = libraryEntries()
        var apps: [InstalledApp] = []
        for folder in applicationFolders {
            guard let names = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for name in names where name.hasSuffix(".app") {
                let path = folder + "/" + name
                guard let app = describe(path, result: result, library: library) else { continue }
                apps.append(app)
            }
        }
        return apps.sorted { $0.totalBytes > $1.totalBytes }
    }

    func describe(_ path: String, result: ScanResult?, library: [(folder: String, name: String)]) -> InstalledApp? {
        guard let bundle = Bundle(path: path), let id = bundle.bundleIdentifier, !id.hasPrefix("com.apple.") else {
            return nil
        }
        let info = bundle.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let leftovers = library.filter { AppLeftovers.matches($0.name, bundleID: id, name: name) }
            .map { leftover(folder: $0.folder, name: $0.name, result: result) }
        return InstalledApp(
            path: path, bundleID: id, name: name,
            version: info["CFBundleShortVersionString"] as? String,
            appBytes: size(of: path, result: result),
            lastUsed: Self.lastUsed(path),
            fromAppStore: FileManager.default.fileExists(atPath: path + "/Contents/_MASReceipt/receipt"),
            leftovers: leftovers.sorted { $0.bytes > $1.bytes })
    }

    /// Leftovers named after bundle ids that no installed app (or app extension) owns.
    public func orphans(installed: [InstalledApp], in result: ScanResult?) -> [OrphanGroup] {
        let known = installed.map { $0.bundleID.lowercased() }
        var byID: [String: [Leftover]] = [:]
        // Only places that are named strictly by bundle id; names in Application Support are too loose.
        for folder in ["Containers", "Saved Application State", "HTTPStorages", "Caches", "Preferences"] {
            for name in entries(of: folder) {
                guard let id = Self.bundleID(fromEntry: name), !id.hasPrefix("com.apple."),
                      !known.contains(where: { id == $0 || id.hasPrefix($0 + ".") }),
                      Self.isUninstalled(id) else { continue }
                byID[id, default: []].append(leftover(folder: folder, name: name, result: result))
            }
        }
        return byID.map { OrphanGroup(bundleID: $0.key, leftovers: $0.value.sorted { $0.bytes > $1.bytes }) }
            .filter { $0.bytes >= 1 << 20 }
            .sorted { $0.bytes > $1.bytes }
    }

    /// "com.foo.bar.plist" → "com.foo.bar"; nil for names that don't look like a bundle id.
    static func bundleID(fromEntry name: String) -> String? {
        var id = name
        for suffix in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(suffix) {
            id = String(id.dropLast(suffix.count))
        }
        let parts = id.split(separator: ".")
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty && !$0.contains(" ") }),
              parts[0].count <= 4, parts[0].allSatisfy(\.isLetter) else { return nil }
        return id.lowercased()
    }

    /// LaunchServices knows no app with this id, anywhere on the Mac.
    static func isUninstalled(_ bundleID: String) -> Bool {
        let urls = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue()
        return urls == nil || CFArrayGetCount(urls) == 0
    }

    // MARK: Helpers

    private func entries(of folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: home + "/Library/" + folder)) ?? []
    }

    private func libraryEntries() -> [(folder: String, name: String)] {
        AppLeftovers.libraryFolders.flatMap { folder in entries(of: folder).map { (folder, $0) } }
    }

    private func leftover(folder: String, name: String, result: ScanResult?) -> Leftover {
        let path = home + "/Library/" + folder + "/" + name
        return Leftover(path: path, bytes: size(of: path, result: result), place: AppLeftovers.place(folder))
    }

    /// From the scan when it has the item; small files the scan only totalled are measured here.
    func size(of path: String, result: ScanResult?) -> UInt64 {
        if let bytes = result?.size(at: path), bytes > 0 { return bytes }
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true { return UInt64(values.totalFileAllocatedSize ?? 0) }
        var total: UInt64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        while let item = walker?.nextObject() as? URL {
            total += UInt64((try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}
