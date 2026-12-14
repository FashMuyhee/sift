import Foundation

/// Finds space used by developer tools in a finished scan. Sizes come from the scan tree;
/// the disk is only touched for small marker files (info.plist, config.ini, package.json).
public struct DeveloperAnalyzer: Sendable {
    let result: ScanResult
    let home: String
    /// Items smaller than this are left out to keep lists useful.
    let minimumBytes: UInt64
    let now: Date
    /// Simulator availability via `xcrun simctl`; tests turn it off.
    let querySimulators: Bool

    public init(result: ScanResult, home: String = NSHomeDirectory(), minimumBytes: UInt64 = 10_000_000,
                now: Date = .now, querySimulators: Bool = true) {
        self.result = result
        self.home = home
        self.minimumBytes = minimumBytes
        self.now = now
        self.querySimulators = querySimulators
    }

    public func analyze() -> DeveloperReport {
        let discovery = discoverProjects()
        var targets: [DevTarget] = []
        targets += xcode()
        targets += simulators()
        targets += android()
        targets += javascript(nodeModules: discovery.nodeModules)
        if let builds = container(id: "projects:builds", group: .projects, title: "Build Folders",
                                  risk: .regenerable,
                                  about: "Compiled output inside your projects: Android build and .cxx folders, iOS build folders, Pods, .next and similar.",
                                  recovery: "Your next build or install recreates them. The first build afterwards takes longer.",
                                  children: discovery.builds) {
            targets.append(builds)
        }
        targets += packageCaches()
        targets += docker()
        targets += editors()
        return DeveloperReport(targets: targets, projectPaths: discovery.paths)
    }

    // MARK: Building blocks

    private func expand(_ path: String) -> String {
        path.hasPrefix("~") ? home + path.dropFirst() : path
    }

    private func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    private func olderThan(_ days: Double, _ date: Date?) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) > days * 86_400
    }

    private func relative(_ date: Date?) -> String? {
        date.map { $0.formatted(.relative(presentation: .named, unitsStyle: .wide)) }
    }

    /// A leaf for one or more paths removed together. nil when too small to list.
    private func leaf(id: String? = nil, group: DevGroup, title: String, detail: String? = nil,
                      risk: Risk, about: String, recovery: String, command: String? = nil,
                      paths rawPaths: [String], lastUsed: Date? = nil, selected: Bool? = nil,
                      method: CleanupMethod = .trash) -> DevTarget? {
        let paths = rawPaths.map(expand)
        let bytes = paths.reduce(UInt64(0)) { $0 + result.size(at: $1) }
        guard bytes >= minimumBytes else { return nil }
        return DevTarget(id: id ?? paths[0], group: group, title: title, detail: detail, risk: risk,
                         about: about, recovery: recovery, command: command, paths: paths, bytes: bytes,
                         lastUsed: lastUsed, children: [], selectedByDefault: selected ?? (risk == .regenerable),
                         method: method)
    }

    /// A container over its children; nil when it has none. The container's risk is its children's highest.
    private func container(id: String, group: DevGroup, title: String, detail: String? = nil, risk: Risk,
                           about: String, recovery: String, command: String? = nil,
                           children: [DevTarget]) -> DevTarget? {
        guard !children.isEmpty else { return nil }
        let sorted = children.sorted { $0.bytes > $1.bytes }
        return DevTarget(id: id, group: group, title: title,
                         detail: detail ?? "\(children.count) item\(children.count == 1 ? "" : "s")",
                         risk: max(risk, sorted.map(\.risk).max() ?? risk),
                         about: about, recovery: recovery, command: command, paths: [],
                         bytes: sorted.reduce(0) { $0 + $1.bytes }, lastUsed: nil,
                         children: sorted, selectedByDefault: false)
    }

    /// Subfolders of a scanned folder, largest first.
    private func subfolders(_ path: String) -> [(name: String, path: String, node: DirNode)] {
        let full = expand(path)
        guard let node = result.node(at: full) else { return [] }
        return node.children.map { ($0.name, full + "/" + $0.name, $0) }
    }

    // MARK: Xcode

    private func xcode() -> [DevTarget] {
        var targets: [DevTarget] = []

        let derived = subfolders("~/Library/Developer/Xcode/DerivedData").compactMap { item -> DevTarget? in
            let plist = NSDictionary(contentsOfFile: item.path + "/info.plist")
            let workspace = plist?["WorkspacePath"] as? String
            let lastBuilt = plist?["LastAccessedDate"] as? Date ?? modified(item.path)
            var title: String
            var detail = relative(lastBuilt).map { "Last built \($0)" }
            if let workspace {
                title = ((workspace as NSString).lastPathComponent as NSString).deletingPathExtension
                if !exists(workspace) { detail = "Project no longer exists" }
            } else if item.name == "CompilationCache.noindex" {
                title = "Compilation cache"
            } else if item.name == "ModuleCache.noindex" {
                title = "Module cache"
            } else if let dash = item.name.lastIndex(of: "-"), !item.name.hasPrefix("Files-") {
                title = String(item.name[..<dash])
            } else {
                title = "Shared build files"
            }
            return leaf(group: .xcode, title: title, detail: detail, risk: .regenerable,
                        about: "Intermediate build products and indexes for one project.",
                        recovery: "Xcode rebuilds it the next time you build. That build is slower.",
                        paths: [item.path], lastUsed: lastBuilt, selected: olderThan(7, lastBuilt))
        }
        if let c = container(id: "xcode:derived", group: .xcode, title: "DerivedData", risk: .regenerable,
                             about: "Build products, indexes and caches Xcode keeps for every project you have built.",
                             recovery: "Xcode recreates it on the next build. The first build afterwards is slower.",
                             children: derived) { targets.append(c) }

        var support: [DevTarget] = []
        for platform in ["iOS", "watchOS", "tvOS", "visionOS"] {
            for item in subfolders("~/Library/Developer/Xcode/\(platform) DeviceSupport") {
                let used = modified(item.path)
                if let t = leaf(group: .xcode, title: item.name, detail: relative(used).map { "Copied \($0)" },
                                risk: .review,
                                about: "Debug symbols Xcode copied from a \(platform) device so it can debug apps on it.",
                                recovery: "Xcode copies them again when you connect a device on this version. That takes a few minutes.",
                                paths: [item.path], lastUsed: used, selected: olderThan(90, used)) {
                    support.append(t)
                }
            }
        }
        if let c = container(id: "xcode:devicesupport", group: .xcode, title: "Device Support", risk: .review,
                             about: "Symbol files for every device OS version you have debugged on.",
                             recovery: "Copied again from the device when you next debug on that version.",
                             children: support) { targets.append(c) }

        var archives: [DevTarget] = []
        for day in subfolders("~/Library/Developer/Xcode/Archives") {
            for archive in day.node.children where archive.name.hasSuffix(".xcarchive") {
                let path = day.path + "/" + archive.name
                if let t = leaf(group: .xcode, title: (archive.name as NSString).deletingPathExtension,
                                detail: "Archived \(day.name)", risk: .careful,
                                about: "An archived build. Its debug symbols are what turn crash reports from that release into readable stack traces.",
                                recovery: "Does not come back. Keep archives for versions people still run.",
                                paths: [path], lastUsed: modified(path)) {
                    archives.append(t)
                }
            }
        }
        if let c = container(id: "xcode:archives", group: .xcode, title: "Archives", risk: .careful,
                             about: "Builds you archived for TestFlight or the App Store.",
                             recovery: "Removed archives do not come back.",
                             children: archives) { targets.append(c) }

        let caches = [
            leaf(group: .xcode, title: "Xcode cache", risk: .regenerable,
                 about: "Downloaded and computed data Xcode keeps between launches.",
                 recovery: "Xcode fills it again as needed.", paths: ["~/Library/Caches/com.apple.dt.Xcode"]),
            leaf(group: .xcode, title: "SwiftUI previews", risk: .regenerable,
                 about: "Builds made for the preview canvas.",
                 recovery: "Rebuilt the next time a preview runs.", paths: ["~/Library/Developer/Xcode/UserData/Previews"]),
            leaf(group: .xcode, title: "Documentation cache", risk: .regenerable,
                 about: "Downloaded developer documentation.",
                 recovery: "Downloaded again when you open the documentation.", paths: ["~/Library/Developer/Xcode/DocumentationCache"]),
            leaf(group: .xcode, title: "Products", risk: .regenerable,
                 about: "Built products Xcode keeps for previews and testing.",
                 recovery: "Rebuilt when needed.", paths: ["~/Library/Developer/Xcode/Products"]),
        ].compactMap { $0 }
        if let c = container(id: "xcode:caches", group: .xcode, title: "Caches", risk: .regenerable,
                             about: "Smaller caches Xcode rebuilds on its own.",
                             recovery: "Xcode recreates them as needed.", children: caches) { targets.append(c) }
        return targets
    }

    // MARK: Simulators

    private struct SimDevice {
        let name: String
        let runtime: String
        let isAvailable: Bool
        let lastUsed: Date?
    }

    private func simulatorDevices() -> [String: SimDevice] {
        guard querySimulators,
              let data = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let byRuntime = json["devices"] as? [String: [[String: Any]]] else { return [:] }
        let iso = ISO8601DateFormatter()
        var devices: [String: SimDevice] = [:]
        for (runtime, list) in byRuntime {
            // "com.apple.CoreSimulator.SimRuntime.iOS-27-1" → "iOS 27.1"
            let short = runtime.split(separator: ".").last.map {
                $0.replacingOccurrences(of: "-", with: " ", options: [], range: $0.range(of: "-"))
                    .replacingOccurrences(of: "-", with: ".")
            } ?? runtime
            for device in list {
                guard let udid = device["udid"] as? String else { continue }
                devices[udid] = SimDevice(
                    name: device["name"] as? String ?? udid,
                    runtime: short,
                    isAvailable: device["isAvailable"] as? Bool ?? true,
                    lastUsed: (device["lastUsedAt"] as? String).flatMap(iso.date(from:))
                )
            }
        }
        return devices
    }

    private func simulators() -> [DevTarget] {
        var targets: [DevTarget] = []
        let known = simulatorDevices()
        let devices = subfolders("~/Library/Developer/CoreSimulator/Devices").compactMap { item -> DevTarget? in
            guard let device = known[item.name] else {
                return leaf(group: .simulators, title: "Unknown simulator", detail: item.name, risk: .review,
                            about: "A simulator folder Xcode no longer lists.",
                            recovery: "Not used by Xcode.", paths: [item.path], selected: false)
            }
            if !device.isAvailable {
                return leaf(group: .simulators, title: device.name, detail: "\(device.runtime) · runtime removed, can't start",
                            risk: .regenerable,
                            about: "A simulator whose iOS version is no longer installed. It cannot boot.",
                            recovery: "Nothing to recover: it can't run.",
                            command: "xcrun simctl delete \(item.name)", paths: [item.path], lastUsed: device.lastUsed,
                            method: .tool(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", item.name]))
            }
            let used = relative(device.lastUsed).map { " · used \($0)" } ?? " · never used"
            return leaf(group: .simulators, title: device.name, detail: device.runtime + used, risk: .review,
                        about: "A simulator with the apps, data and settings you put on it.",
                        recovery: "Xcode can create a fresh one, but installed apps and their data are lost.",
                        command: "xcrun simctl delete \(item.name)", paths: [item.path], lastUsed: device.lastUsed,
                        selected: false,
                        method: .tool(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", item.name]))
        }
        if let c = container(id: "sim:devices", group: .simulators, title: "Simulator Devices", risk: .review,
                             about: "Every simulator, with its installed apps and data.",
                             recovery: "Deleting a simulator removes its apps and data. You can add simulators again in Xcode.",
                             children: devices) { targets.append(c) }

        if let t = leaf(id: "sim:caches", group: .simulators, title: "Simulator Caches", risk: .regenerable,
                        about: "Shared caches the simulators build on first boot.",
                        recovery: "Rebuilt the next time a simulator starts.",
                        paths: ["~/Library/Developer/CoreSimulator/Caches"]) { targets.append(t) }

        if let t = leaf(id: "sim:runtimes", group: .simulators, title: "Simulator Runtimes", risk: .careful,
                        about: "Installed iOS, watchOS and visionOS versions for the simulator. macOS manages these files.",
                        recovery: "Download them again in Xcode › Settings › Components. Remove them there, not by deleting files.",
                        command: "xcrun simctl runtime delete <runtime>",
                        paths: ["/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime",
                                "/Library/Developer/CoreSimulator/Volumes"],
                        selected: false, method: .manual("Remove in Xcode › Settings › Components.")) { targets.append(t) }
        return targets
    }

    // MARK: Android

    private static let androidVersions: [Int: String] = [
        28: "9", 29: "10", 30: "11", 31: "12", 32: "12L", 33: "13", 34: "14", 35: "15", 36: "16", 37: "17",
    ]

    private func android() -> [DevTarget] {
        var targets: [DevTarget] = []
        let standardSDK = expand("~/Library/Android/sdk")
        let sdk = result.node(at: standardSDK) != nil ? standardSDK
            : ProcessInfo.processInfo.environment["ANDROID_HOME"] ?? standardSDK

        // Which system images emulators use, from each AVD's config.ini.
        var avdImages: [String: [String]] = [:]
        var avdTargets: [DevTarget] = []
        for item in subfolders("~/.android/avd") where item.name.hasSuffix(".avd") {
            let name = (item.name as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
            if let config = try? String(contentsOfFile: item.path + "/config.ini", encoding: .utf8),
               let line = config.split(separator: "\n").first(where: { $0.hasPrefix("image.sysdir.1=") }) {
                let image = line.dropFirst("image.sysdir.1=".count).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                avdImages[image, default: []].append(name)
            }
            let used = modified(item.path)
            if let t = leaf(group: .android, title: name, detail: relative(used).map { "Used \($0)" },
                            risk: .careful,
                            about: "An Android emulator with its apps, data and snapshots.",
                            recovery: "Create a new one in Android Studio's Device Manager. Apps and data on it are lost.",
                            paths: [item.path], lastUsed: used, selected: false) {
                avdTargets.append(t)
            }
        }
        if let c = container(id: "android:avds", group: .android, title: "Emulators", risk: .careful,
                             about: "Android Virtual Devices and their disk images.",
                             recovery: "Deleting one loses its apps and data.", children: avdTargets) { targets.append(c) }

        var images: [DevTarget] = []
        for api in subfolders(sdk + "/system-images") {
            for tag in api.node.children {
                for abi in tag.children {
                    let relativePath = "system-images/\(api.name)/\(tag.name)/\(abi.name)"
                    let users = avdImages[relativePath] ?? []
                    let level = Int(api.name.replacingOccurrences(of: "android-", with: "").split(separator: ".").first ?? "")
                    let version = level.flatMap { Self.androidVersions[$0] }.map { "Android \($0) (API \(level!))" } ?? api.name
                    let detail = "\(tag.name.replacingOccurrences(of: "_", with: " ")) · "
                        + (users.isEmpty ? "no emulator uses it" : "used by \(users.joined(separator: ", "))")
                    if let t = leaf(group: .android, title: version, detail: detail,
                                    risk: users.isEmpty ? .regenerable : .review,
                                    about: "An Android system image that emulators boot from.",
                                    recovery: users.isEmpty
                                        ? "No emulator uses it. Download it again from the SDK Manager if you need it."
                                        : "Emulators that use it stop working until you download it again.",
                                    paths: [sdk + "/" + relativePath], selected: users.isEmpty) {
                        images.append(t)
                    }
                }
            }
        }
        if let c = container(id: "android:images", group: .android, title: "System Images", risk: .regenerable,
                             about: "Operating system images for the emulator, one per Android version and variant.",
                             recovery: "Download again from Android Studio's SDK Manager.", children: images) { targets.append(c) }

        targets += oldVersions(in: sdk + "/build-tools", keep: 2, id: "android:buildtools", title: "Old Build Tools",
                               risk: .regenerable,
                               about: "Older versions of aapt, d8 and the other Android build tools.",
                               recovery: "Gradle downloads the version a project asks for.")
        targets += oldVersions(in: sdk + "/ndk", keep: 1, id: "android:ndk", title: "Old NDK Versions",
                               risk: .review,
                               about: "Older Native Development Kits for C and C++ code.",
                               recovery: "Gradle downloads the version a project pins, which is a large download.")

        let gradle = [
            leaf(group: .android, title: "Gradle caches", risk: .regenerable,
                 about: "Downloaded dependencies and build caches shared by all Gradle projects.",
                 recovery: "Gradle downloads what each project needs on its next build.",
                 paths: ["~/.gradle/caches"]),
            leaf(group: .android, title: "Gradle versions", risk: .regenerable,
                 about: "Gradle distributions downloaded by project wrappers.",
                 recovery: "Each project's wrapper downloads its version again.",
                 paths: ["~/.gradle/wrapper/dists"]),
            leaf(group: .android, title: "Gradle daemon logs", risk: .regenerable,
                 about: "Logs and state from background Gradle processes.",
                 recovery: "Not needed.", paths: ["~/.gradle/daemon"]),
            leaf(group: .android, title: "Android cache", risk: .regenerable,
                 about: "Cached data from Android tools.", recovery: "Rebuilt as needed.",
                 paths: ["~/.android/cache"]),
        ].compactMap { $0 }
        if let c = container(id: "android:gradle", group: .android, title: "Gradle", risk: .regenerable,
                             about: "Gradle's dependency caches and downloaded versions.",
                             recovery: "Gradle downloads them again on the next build.",
                             command: "./gradlew --stop", children: gradle) { targets.append(c) }
        return targets
    }

    /// Every version folder except the newest `keep`, compared numerically.
    private func oldVersions(in path: String, keep: Int, id: String, title: String, risk: Risk,
                             about: String, recovery: String) -> [DevTarget] {
        let versions = subfolders(path).sorted {
            $0.name.compare($1.name, options: .numeric) == .orderedDescending
        }
        let old = versions.dropFirst(keep).compactMap {
            leaf(group: .android, title: $0.name, risk: risk, about: about, recovery: recovery, paths: [$0.path])
        }
        guard let c = container(id: id, group: .android, title: title,
                                detail: "Keeping the newest \(keep == 1 ? "version" : "\(keep) versions")",
                                risk: risk, about: about, recovery: recovery, children: old) else { return [] }
        return [c]
    }

    // MARK: JavaScript

    private func javascript(nodeModules: [DevTarget]) -> [DevTarget] {
        var targets: [DevTarget] = []
        if let c = container(id: "js:node_modules", group: .javascript, title: "node_modules",
                             detail: "\(nodeModules.count) projects", risk: .regenerable,
                             about: "Installed packages inside each JavaScript project.",
                             recovery: "Run npm install, yarn or pnpm install in the project to get them back.",
                             children: nodeModules) { targets.append(c) }
        let caches = [
            leaf(group: .javascript, title: "npm cache", risk: .regenerable,
                 about: "Every package version npm has downloaded.",
                 recovery: "npm downloads packages again when needed.",
                 command: "npm cache clean --force", paths: ["~/.npm/_cacache"]),
            leaf(group: .javascript, title: "Yarn cache", risk: .regenerable,
                 about: "Packages downloaded by Yarn.", recovery: "Yarn downloads them again when needed.",
                 command: "yarn cache clean", paths: ["~/Library/Caches/Yarn"]),
            leaf(group: .javascript, title: "pnpm store", risk: .regenerable,
                 about: "pnpm's shared package store. Projects link to it.",
                 recovery: "Prune it with pnpm so packages still in use stay.",
                 command: "pnpm store prune", paths: ["~/Library/pnpm/store"]),
            leaf(group: .javascript, title: "Bun cache", risk: .regenerable,
                 about: "Packages downloaded by Bun.", recovery: "Bun downloads them again when needed.",
                 command: "bun pm cache rm", paths: ["~/.bun/install/cache"]),
        ].compactMap { $0 }
        if let c = container(id: "js:caches", group: .javascript, title: "Package Manager Caches",
                             risk: .regenerable,
                             about: "Downloads kept by npm, Yarn, pnpm and Bun so installs are faster.",
                             recovery: "Packages are downloaded again on the next install.",
                             children: caches) { targets.append(c) }
        return targets
    }

    // MARK: Package caches, Docker, editors

    private func packageCaches() -> [DevTarget] {
        [
            leaf(group: .packages, title: "CocoaPods", risk: .regenerable,
                 about: "Pod sources downloaded by CocoaPods.", recovery: "Downloaded again on pod install.",
                 command: "pod cache clean --all", paths: ["~/Library/Caches/CocoaPods"]),
            leaf(group: .packages, title: "Swift Package Manager", risk: .regenerable,
                 about: "Package repositories cached by SwiftPM and Xcode.",
                 recovery: "Fetched again when a project resolves packages.",
                 paths: ["~/Library/Caches/org.swift.swiftpm"]),
            leaf(group: .packages, title: "Carthage", risk: .regenerable,
                 about: "Dependencies cached by Carthage.", recovery: "Fetched again on carthage bootstrap.",
                 paths: ["~/Library/Caches/org.carthage.CarthageKit"]),
            leaf(group: .packages, title: "Homebrew downloads", risk: .regenerable,
                 about: "Bottles and source archives Homebrew kept after installing.",
                 recovery: "Not needed by installed formulae.",
                 command: "brew cleanup --prune=all", paths: ["~/Library/Caches/Homebrew"]),
            leaf(group: .packages, title: "pip", risk: .regenerable,
                 about: "Python packages downloaded by pip.", recovery: "Downloaded again when needed.",
                 command: "pip cache purge", paths: ["~/Library/Caches/pip"]),
            leaf(group: .packages, title: "Conda packages", risk: .regenerable,
                 about: "Package archives conda keeps after installing.", recovery: "Downloaded again when needed.",
                 command: "conda clean --all", paths: ["~/miniconda3/pkgs", "~/anaconda3/pkgs", "~/.conda/pkgs"]),
            leaf(group: .packages, title: "Cargo registry", risk: .regenerable,
                 about: "Crates downloaded by Cargo.", recovery: "Downloaded again on the next build.",
                 paths: ["~/.cargo/registry"]),
            leaf(group: .packages, title: "Go modules", risk: .regenerable,
                 about: "Go module downloads and the build cache.", recovery: "Downloaded and rebuilt when needed.",
                 command: "go clean -modcache -cache", paths: ["~/go/pkg/mod", "~/Library/Caches/go-build"]),
            leaf(group: .packages, title: "Dart and Flutter packages", risk: .regenerable,
                 about: "Packages downloaded by pub.", recovery: "Downloaded again on flutter pub get.",
                 command: "flutter pub cache clean", paths: ["~/.pub-cache"]),
        ].compactMap { $0 }
    }

    private func docker() -> [DevTarget] {
        [
            leaf(group: .containers, title: "Docker disk image", risk: .careful,
                 about: "One file holding every Docker image, container and volume. It grows and rarely shrinks.",
                 recovery: "Prune unused images and containers from Docker. Deleting the file loses all of them, volumes included.",
                 command: "docker system prune -a -f",
                 paths: ["~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"], selected: false,
                 method: .shell("docker system prune -a -f")),
        ].compactMap { $0 }
    }

    private func editors() -> [DevTarget] {
        var targets: [DevTarget] = []
        for (app, folder) in [("VS Code", "Code"), ("Cursor", "Cursor")] {
            let base = "~/Library/Application Support/\(folder)"
            if let t = leaf(id: "editor:\(folder)", group: .editors, title: "\(app) caches", risk: .regenerable,
                            about: "Web caches, compiled code and downloaded extension packages.",
                            recovery: "\(app) rebuilds them. Quit it first.",
                            paths: [base + "/Cache", base + "/CachedData", base + "/CachedExtensionVSIXs",
                                    base + "/Service Worker/CacheStorage"]) {
                targets.append(t)
            }
        }
        if let t = leaf(id: "editor:jetbrains", group: .editors, title: "JetBrains caches", risk: .regenerable,
                        about: "Indexes and caches for IntelliJ-based IDEs.",
                        recovery: "Rebuilt when you open a project. Indexing takes a while.",
                        paths: ["~/Library/Caches/JetBrains"]) { targets.append(t) }
        let studio = subfolders("~/Library/Caches/Google").filter { $0.name.hasPrefix("AndroidStudio") }
        if let first = studio.first,
           let t = leaf(id: "editor:androidstudio", group: .editors, title: "Android Studio caches", risk: .regenerable,
                        about: "Indexes and caches for Android Studio.",
                        recovery: "Rebuilt when you open a project. Indexing takes a while.",
                        paths: [first.path] + studio.dropFirst().map(\.path)) {
            targets.append(t)
        }
        return targets
    }
}

/// Runs a command with a timeout and returns its standard output.
enum Shell {
    struct Result {
        let status: Int32
        let output: String

        /// The command's last output lines, or its exit status.
        var message: String {
            let lines = output.split(separator: "\n").suffix(3).joined(separator: "\n")
            return lines.isEmpty ? "Exited with status \(status)." : lines
        }
    }

    /// Runs a command with stdout and stderr merged.
    static func execute(_ executable: String, _ arguments: [String], timeout: TimeInterval = 600) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return Result(status: -1, output: error.localizedDescription) }
        let running = process
        let watchdog = DispatchWorkItem { if running.isRunning { running.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 10) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Watchdog: a hung command is killed, which closes the pipe and ends the read below.
        let running = process
        let watchdog = DispatchWorkItem { if running.isRunning { running.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        // Reading to EOF while the process runs keeps a large output from filling the pipe.
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return process.terminationStatus == 0 ? output : nil
    }
}
