import Foundation

/// How safe something is to remove.
public enum Risk: Int, CaseIterable, Sendable, Comparable {
    /// The tool that made it rebuilds or re-downloads it on its own.
    case regenerable
    /// Comes back, but at a cost (a long download, a reinstall) or it may hold something you want.
    case review
    /// Holds data that does not come back: emulator state, archived builds, container images.
    case careful

    public static func < (lhs: Risk, rhs: Risk) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum DevGroup: String, CaseIterable, Sendable, Identifiable {
    case xcode, simulators, android, javascript, projects, packages, containers, editors

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .xcode: "Xcode"
        case .simulators: "iOS Simulators"
        case .android: "Android"
        case .javascript: "JavaScript"
        case .projects: "Project Build Output"
        case .packages: "Package Caches"
        case .containers: "Docker"
        case .editors: "Editors"
        }
    }

    public var symbol: String {
        switch self {
        case .xcode: "hammer.fill"
        case .simulators: "iphone"
        case .android: "smartphone"
        case .javascript: "curlybraces"
        case .projects: "folder.fill.badge.gearshape"
        case .packages: "shippingbox.fill"
        case .containers: "cube.box.fill"
        case .editors: "chevron.left.forwardslash.chevron.right"
        }
    }

    public var blurb: String {
        switch self {
        case .xcode: "Build data, device support files and archives"
        case .simulators: "Simulator devices, caches and runtimes"
        case .android: "SDK images, emulators, build tools and Gradle"
        case .javascript: "node_modules folders and package manager caches"
        case .projects: "Build folders inside your projects"
        case .packages: "CocoaPods, Homebrew, Swift, Python, Rust, Go and Dart caches"
        case .containers: "Container images, containers and volumes"
        case .editors: "VS Code, Cursor, JetBrains and Android Studio caches"
        }
    }
}

/// Something developer tooling left on disk. Either a leaf (one or more paths removed
/// together) or a container whose children are the selectable leaves.
public struct DevTarget: Identifiable, Sendable {
    public let id: String
    public let group: DevGroup
    public let title: String
    public let detail: String?
    public let risk: Risk
    /// What this is.
    public let about: String
    /// What happens after it is removed.
    public let recovery: String
    /// The tool's own cleanup command, preferred over deleting files directly.
    public let command: String?
    public let paths: [String]
    public let bytes: UInt64
    public let lastUsed: Date?
    public let children: [DevTarget]
    public let selectedByDefault: Bool
    /// How Sift removes it. Most things go to the Trash; a few belong to their tool.
    public internal(set) var method: CleanupMethod = .trash

    public var isContainer: Bool { !children.isEmpty }

    public var leaves: [DevTarget] {
        children.isEmpty ? [self] : children.flatMap(\.leaves)
    }

    /// Highest risk among this item and everything in it.
    public var maxRisk: Risk {
        children.isEmpty ? risk : children.map(\.maxRisk).max() ?? risk
    }
}

public struct DeveloperReport: Sendable {
    public let targets: [DevTarget]
    /// Project folders found by discovery (node_modules, build output). They count as
    /// Developer in the storage breakdown even though their names are generic.
    public let projectPaths: [String]

    public init(targets: [DevTarget], projectPaths: [String]) {
        self.targets = targets
        self.projectPaths = projectPaths
    }

    public var leaves: [DevTarget] { targets.flatMap(\.leaves) }
    public var totalBytes: UInt64 { leaves.reduce(0) { $0 + $1.bytes } }

    public func bytes(for risk: Risk) -> UInt64 {
        leaves.filter { $0.risk == risk }.reduce(0) { $0 + $1.bytes }
    }

    public var groups: [(group: DevGroup, targets: [DevTarget], bytes: UInt64)] {
        DevGroup.allCases.compactMap { group in
            let list = targets.filter { $0.group == group }.sorted { $0.bytes > $1.bytes }
            guard !list.isEmpty else { return nil }
            return (group, list, list.reduce(0) { $0 + $1.bytes })
        }
        .sorted { $0.bytes > $1.bytes }
    }

    public var defaultSelection: Set<String> {
        Set(leaves.filter(\.selectedByDefault).map(\.id))
    }

    /// The report with the given leaves taken out, totals recomputed and emptied containers dropped.
    public func removing(_ ids: Set<String>) -> DeveloperReport {
        DeveloperReport(targets: targets.compactMap { $0.pruned(ids) }, projectPaths: projectPaths)
    }
}

extension DevTarget {
    func pruned(_ ids: Set<String>) -> DevTarget? {
        guard isContainer else { return ids.contains(id) ? nil : self }
        let kept = children.compactMap { $0.pruned(ids) }
        guard !kept.isEmpty else { return nil }
        var copy = DevTarget(id: id, group: group, title: title,
                             detail: "\(kept.count) item\(kept.count == 1 ? "" : "s")",
                             risk: risk, about: about, recovery: recovery, command: command, paths: paths,
                             bytes: kept.reduce(0) { $0 + $1.bytes }, lastUsed: lastUsed, children: kept,
                             selectedByDefault: selectedByDefault)
        copy.method = method
        return copy
    }
}

extension ScanResult {
    /// The scanned folder at an absolute path, if the scan reached it.
    public func node(at path: String) -> DirNode? {
        if path == rootPath { return root }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var node = root
        for part in path.dropFirst(prefix.count).split(separator: "/") {
            guard let next = node.children.first(where: { $0.name == part }) else { return nil }
            node = next
        }
        return node
    }

    /// Size of a folder, or of a file the scan listed individually; 0 if unknown.
    public func size(at path: String) -> UInt64 {
        if let node = node(at: path) { return node.totalBytes }
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        return node(at: parent)?.largeFiles.first { $0.name == name }?.bytes ?? 0
    }
}
