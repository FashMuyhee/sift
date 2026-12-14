import Foundation

/// The groups the disk is split into on the Overview.
public enum StorageCategory: String, CaseIterable, Sendable, Identifiable {
    case apps, developer, movies, images, music, documents, archives, caches, systemData, cloud, trash, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .apps: "Apps"
        case .developer: "Developer"
        case .movies: "Movies"
        case .images: "Images"
        case .music: "Music & Audio"
        case .documents: "Documents"
        case .archives: "Archives & Installers"
        case .caches: "Caches & Logs"
        case .systemData: "System & Data"
        case .cloud: "iCloud & Cloud Drives"
        case .trash: "Trash"
        case .other: "Other"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .developer: "hammer"
        case .movies: "film"
        case .images: "photo"
        case .music: "music.note"
        case .documents: "doc.text"
        case .archives: "archivebox"
        case .caches: "tray.full"
        case .systemData: "gearshape.2"
        case .cloud: "icloud"
        case .trash: "trash"
        case .other: "questionmark.folder"
        }
    }

    /// Category for a loose file that sits outside any categorized folder.
    public init(kind: FileKind) {
        switch kind {
        case .video: self = .movies
        case .image: self = .images
        case .audio: self = .music
        case .document: self = .documents
        case .archive: self = .archives
        case .other: self = .other
        }
    }
}

/// Folder rules that decide a whole subtree's category before file extensions are looked at,
/// so the PNGs inside an app bundle count as Apps, not Images.
public struct CategoryRules: Sendable {
    private var pathRules: [String: StorageCategory]
    /// Every ancestor of a ruled path. A categorized folder in this set still has to be
    /// walked, because something deeper overrides its category.
    private var ancestorsOfRules: Set<String>

    public init(home: String = NSHomeDirectory()) {
        let byCategory: [StorageCategory: [String]] = [
            .developer: [
                "~/Library/Developer", "~/Library/Android", "~/.android", "~/.gradle", "~/.m2",
                "~/.npm", "~/.yarn", "~/Library/Caches/Yarn", "~/Library/pnpm", "~/.pnpm-store", "~/.bun",
                "~/.cocoapods", "~/Library/Caches/CocoaPods", "~/.cargo", "~/.rustup", "~/.pub-cache",
                "~/.expo", "~/Library/Caches/Homebrew", "~/Library/Caches/org.swift.swiftpm", "~/.swiftpm",
                "~/Library/Containers/com.docker.docker", "~/.docker", "~/.nvm", "~/.pyenv", "~/.conda",
                "~/miniconda3", "~/anaconda3", "~/go/pkg", "~/Library/Caches/pip", "~/.gem",
                "~/Library/Caches/JetBrains", "~/Library/Application Support/JetBrains",
                "~/.vscode", "~/Library/Application Support/Code",
                "/Library/Developer", "/opt/homebrew", "/usr/local", "/Library/Java",
            ],
            .caches: [
                "~/Library/Caches", "~/Library/Logs", "~/.cache",
                "/Library/Caches", "/Library/Logs", "/private/var/log", "/private/var/folders",
            ],
            .apps: [
                "~/Library/Application Support", "~/Library/Containers", "~/Library/Group Containers",
                "/Library/Application Support",
            ],
            .systemData: [
                "/System", "/bin", "/sbin", "/usr/bin", "/usr/lib", "/usr/libexec", "/usr/sbin",
                "/usr/share", "/usr/standalone", "/private/var/db", "/private/var/vm", "/Library/Apple",
                "/Library/Updates", "/cores", "~/Library/Mail", "~/Library/Messages",
                "~/Library/Application Support/MobileSync",
            ],
            .cloud: ["~/Library/Mobile Documents", "~/Library/CloudStorage"],
            .trash: ["~/.Trash"],
        ]

        var rules: [String: StorageCategory] = [:]
        var ancestors = Set<String>()
        for (category, paths) in byCategory {
            for raw in paths {
                let path = raw.hasPrefix("~") ? home + raw.dropFirst() : raw
                rules[path] = category
                var parent = (path as NSString).deletingLastPathComponent
                while parent != "/" && !parent.isEmpty {
                    ancestors.insert(parent)
                    parent = (parent as NSString).deletingLastPathComponent
                }
                ancestors.insert("/")
            }
        }
        self.pathRules = rules
        self.ancestorsOfRules = ancestors
    }

    /// Adds folders found at run time, such as project build output from DeveloperAnalyzer.
    public mutating func add(paths: [String], as category: StorageCategory) {
        for path in paths {
            pathRules[path] = category
            var parent = (path as NSString).deletingLastPathComponent
            while parent != "/" && !parent.isEmpty {
                ancestorsOfRules.insert(parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
            ancestorsOfRules.insert("/")
        }
    }

    public func category(forPath path: String) -> StorageCategory? { pathRules[path] }

    func hasDeeperRules(_ path: String) -> Bool { ancestorsOfRules.contains(path) }

    private static let developerApps: Set<String> = ["Android Studio.app", "Docker.app", "Simulator.app"]
    private static let developerFolders: Set<String> = [
        "node_modules", "Pods", "DerivedData", ".gradle", ".build", ".dart_tool", ".venv", "venv",
        "__pycache__", ".next", ".expo", ".turbo", "Carthage",
    ]

    /// Package folders that hold one kind of media, so a Photos library counts as one item
    /// instead of thousands of small folders.
    private static let libraryPackages: [(suffix: String, category: StorageCategory)] = [
        (".photoslibrary", .images), (".imovielibrary", .movies), (".fcpbundle", .movies),
        (".tvlibrary", .movies), (".musiclibrary", .music), (".xcarchive", .developer),
    ]

    /// Rules that apply to a folder by name, wherever it is.
    public static func category(forFolderNamed name: String) -> StorageCategory? {
        if name.hasSuffix(".app") {
            return name.hasPrefix("Xcode") || developerApps.contains(name) ? .developer : .apps
        }
        if developerFolders.contains(name) { return .developer }
        return libraryPackages.first { name.hasSuffix($0.suffix) }?.category
    }
}

/// A folder that contributes to a category.
public struct CategoryItem: Sendable, Identifiable {
    public let node: DirNode
    public let bytes: UInt64
    /// True when the whole folder belongs to the category; false when only some of the files
    /// directly inside it do (the videos in Downloads, say).
    public let isWholeFolder: Bool
    public var id: ObjectIdentifier { node.id }
}

/// Bytes per category for a finished scan.
public struct StorageBreakdown: Sendable {
    public private(set) var bytes: [StorageCategory: UInt64] = [:]
    /// The largest contributing folders per category, largest first.
    public private(set) var items: [StorageCategory: [CategoryItem]] = [:]

    public static let itemLimit = 200

    public init() {}

    public subscript(category: StorageCategory) -> UInt64 { bytes[category, default: 0] }

    public var total: UInt64 { bytes.values.reduce(0, +) }

    /// Non-empty categories, largest first.
    public var sorted: [(category: StorageCategory, bytes: UInt64)] {
        bytes.filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .map { (category: $0.key, bytes: $0.value) }
    }

    private mutating func add(_ category: StorageCategory, _ node: DirNode, _ amount: UInt64, whole: Bool) {
        guard amount > 0 else { return }
        bytes[category, default: 0] += amount
        items[category, default: []].append(CategoryItem(node: node, bytes: amount, isWholeFolder: whole))
    }

    public static func compute(for result: ScanResult, rules: CategoryRules = CategoryRules()) -> StorageBreakdown {
        var breakdown = StorageBreakdown()
        var stack: [(node: DirNode, path: String, category: StorageCategory?)] =
            [(result.root, result.rootPath, rules.category(forPath: result.rootPath))]

        while let item = stack.popLast() {
            let (node, path, inherited) = item
            // A categorized folder with no overriding rule below it counts as one block.
            if let category = inherited, !rules.hasDeeperRules(path) {
                breakdown.add(category, node, node.totalBytes, whole: true)
                continue
            }
            if let category = inherited {
                breakdown.add(category, node, node.ownBytes, whole: false)
            } else {
                for kind in FileKind.allCases {
                    breakdown.add(StorageCategory(kind: kind), node, node.ownKinds[kind], whole: false)
                }
            }
            let prefix = path == "/" ? "/" : path + "/"
            for child in node.children {
                let childPath = prefix + child.name
                let category = rules.category(forPath: childPath)
                    ?? inherited
                    ?? CategoryRules.category(forFolderNamed: child.name)
                stack.append((child, childPath, category))
            }
        }
        for (category, list) in breakdown.items {
            breakdown.items[category] = Array(list.sorted { $0.bytes > $1.bytes }.prefix(itemLimit))
        }
        return breakdown
    }
}
