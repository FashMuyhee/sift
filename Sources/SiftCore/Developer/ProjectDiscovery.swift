import Foundation

/// A kind of project folder that is safe to rebuild, recognized by its name plus a marker
/// file next to it. "build" alone could be anything; "build" beside build.gradle is not.
private struct BuildRule {
    let name: String
    /// Any of these in the parent folder confirms the match. Empty: the name is enough.
    let markers: [String]
    /// Alternatively the parent folder's name (RN/Expo projects keep `ios/build`).
    var parentNamed: String? = nil
    let label: String
    var risk: Risk = .regenerable
    var recovery = "Your next build recreates it. That build takes longer."
}

private let buildRules: [BuildRule] = [
    BuildRule(name: "build", markers: ["build.gradle", "build.gradle.kts"], label: "Android build"),
    BuildRule(name: "build", markers: ["Podfile"], parentNamed: "ios", label: "iOS build"),
    BuildRule(name: ".cxx", markers: ["build.gradle", "build.gradle.kts"], label: "Android native build"),
    BuildRule(name: ".gradle", markers: ["gradlew", "settings.gradle", "settings.gradle.kts"], label: "Gradle project cache"),
    BuildRule(name: "Pods", markers: ["Podfile"], label: "CocoaPods", risk: .review,
              recovery: "Run pod install to get them back. That can take a while."),
    BuildRule(name: ".next", markers: ["package.json"], label: "Next.js build"),
    BuildRule(name: ".turbo", markers: ["package.json", "turbo.json"], label: "Turborepo cache"),
    BuildRule(name: ".expo", markers: ["package.json"], label: "Expo cache"),
    BuildRule(name: ".dart_tool", markers: ["pubspec.yaml"], label: "Dart tool cache"),
    BuildRule(name: ".build", markers: ["Package.swift"], label: "Swift package build"),
    BuildRule(name: "target", markers: ["Cargo.toml"], label: "Rust build"),
    BuildRule(name: "DerivedData", markers: [], label: "Xcode build data"),
    BuildRule(name: ".venv", markers: ["pyproject.toml", "requirements.txt", "setup.py"], label: "Python environment",
              risk: .review, recovery: "Recreate it and reinstall the project's packages."),
    BuildRule(name: "venv", markers: ["pyproject.toml", "requirements.txt", "setup.py"], label: "Python environment",
              risk: .review, recovery: "Recreate it and reinstall the project's packages."),
]

private let ruleNames = Set(buildRules.map(\.name))

extension DeveloperAnalyzer {
    struct Discovery {
        var nodeModules: [DevTarget] = []
        var builds: [DevTarget] = []
        var paths: [String] = []
    }

    /// Walks the home folder (minus ~/Library and hidden tool folders) for project
    /// node_modules and build output.
    func discoverProjects() -> Discovery {
        var found = Discovery()
        guard let homeNode = result.node(at: home) else { return found }
        let fm = FileManager.default

        var stack: [(node: DirNode, path: String)] = homeNode.children
            .filter { $0.name != "Library" && !$0.name.hasPrefix(".") }
            .map { ($0, home + "/" + $0.name) }

        while let (node, path) = stack.popLast() {
            let name = node.name
            if name.hasSuffix(".app") { continue }
            let parent = (path as NSString).deletingLastPathComponent

            if name == "node_modules" {
                // Only a project's own node_modules, never one nested inside another.
                if fm.fileExists(atPath: parent + "/package.json"),
                   let target = projectTarget(node: node, path: path, label: "node_modules", risk: .regenerable,
                                              about: "Packages installed for this project.",
                                              recovery: "Run npm install, yarn or pnpm install in the project.",
                                              staleDays: 30) {
                    found.nodeModules.append(target)
                    found.paths.append(path)
                }
                continue
            }

            if ruleNames.contains(name) {
                let parentName = (parent as NSString).lastPathComponent
                let rule = buildRules.first { rule in
                    rule.name == name && (rule.markers.isEmpty
                        || (rule.parentNamed.map { $0 == parentName } ?? true)
                        && rule.markers.contains { fm.fileExists(atPath: parent + "/" + $0) })
                }
                if let rule {
                    if let target = projectTarget(node: node, path: path, label: rule.label, risk: rule.risk,
                                                  about: "\(rule.label) output for this project.",
                                                  recovery: rule.recovery, staleDays: 14) {
                        found.builds.append(target)
                        found.paths.append(path)
                    }
                    continue
                }
            }

            if name.hasPrefix(".") { continue } // .git and other tool folders
            for child in node.children {
                stack.append((child, path + "/" + child.name))
            }
        }
        return found
    }

    private func projectTarget(node: DirNode, path: String, label: String, risk: Risk, about: String,
                               recovery: String, staleDays: Double) -> DevTarget? {
        guard node.totalBytes >= minimumBytes else { return nil }
        let root = projectRoot(for: path)
        let project = (root as NSString).lastPathComponent
        let inside = String(path.dropFirst(root.count + 1))
        let changed = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        let when = changed.map { "changed " + $0.formatted(.relative(presentation: .named, unitsStyle: .wide)) }
        return DevTarget(
            id: path, group: label == "node_modules" ? .javascript : .projects,
            title: label == "node_modules" ? project : "\(project) · \(inside)",
            detail: [label == "node_modules" ? nil : label, when].compactMap { $0 }.joined(separator: " · "),
            risk: risk, about: about, recovery: recovery, command: nil, paths: [path],
            bytes: node.totalBytes, lastUsed: changed, children: [],
            selectedByDefault: risk == .regenerable && changed.map { now.timeIntervalSince($0) > staleDays * 86_400 } ?? true
        )
    }

    /// Nearest ancestor that looks like a project root (.git or package.json), else the parent.
    private func projectRoot(for path: String) -> String {
        let fm = FileManager.default
        var candidate = (path as NSString).deletingLastPathComponent
        var fallback: String?
        for _ in 0..<5 {
            if fm.fileExists(atPath: candidate + "/.git") { return candidate }
            if fallback == nil, fm.fileExists(atPath: candidate + "/package.json") { fallback = candidate }
            let up = (candidate as NSString).deletingLastPathComponent
            if up == home || up == candidate { break }
            candidate = up
        }
        return fallback ?? (path as NSString).deletingLastPathComponent
    }
}
