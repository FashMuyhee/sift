// Benchmark and sanity-check the scanner from the terminal:
//   swift run -c release sift-scan [path] [--threads=N] [--top=N]
import Foundation
import SiftCore

let arguments = CommandLine.arguments.dropFirst()
func flag(_ name: String) -> Int? {
    arguments.first { $0.hasPrefix("--\(name)=") }.flatMap { Int($0.split(separator: "=").last ?? "") }
}

let path = arguments.first { !$0.hasPrefix("--") } ?? NSHomeDirectory()
var options = ScanOptions.standard
if let threads = flag("threads") { options.threadCount = threads }
let top = flag("top") ?? 12

let watchSince = ChangeWatcher.now
let result = DiskScanner(options: options).scanBlocking(path: path)
let seconds = Double(result.duration.components.seconds)
    + Double(result.duration.components.attoseconds) / 1e18

print("Scanned \(result.rootPath) with \(options.threadCount) threads")
print(String(format: "  %.2f s · %@ files · %@ folders · %@",
             seconds,
             result.fileCount.formatted(),
             result.directoryCount.formatted(),
             result.totalBytes.formattedBytes))
print("  bytes (exact): \(result.totalBytes)")
if result.restrictedDirectories > 0 {
    print("  \(result.restrictedDirectories) folders could not be read (Full Disk Access?)")
}

print("\nLargest folders")
for child in result.root.children.prefix(top) {
    print("  \(child.totalBytes.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0)) \(child.name)")
}

print("\nCategories")
for (category, bytes) in StorageBreakdown.compute(for: result).sorted {
    print("  \(bytes.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0)) \(category.title)")
}

print("\nLargest files")
for located in result.root.largestFiles(limit: top) {
    print("  \(located.file.bytes.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0)) \(located.path)")
}

if arguments.contains("--dev") {
    let report = DeveloperAnalyzer(result: result).analyze()
    print("\nDeveloper: \(report.totalBytes.formattedBytes) · regenerable \(report.bytes(for: .regenerable).formattedBytes) · review \(report.bytes(for: .review).formattedBytes) · careful \(report.bytes(for: .careful).formattedBytes)")
    for (group, targets, bytes) in report.groups {
        print("  \(bytes.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0)) \(group.title)")
        for target in targets {
            print("      \(target.bytes.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0)) \(target.title) [\(target.maxRisk)] \(target.detail ?? "")")
        }
    }
}

func pad(_ bytes: UInt64) -> String { bytes.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0) }

if arguments.contains("--apps") {
    let inventory = AppInventory()
    let start = ContinuousClock.now
    let apps = inventory.apps(in: result)
    let orphans = inventory.orphans(installed: apps, in: result)
    print("\nApps (\(apps.count), \(ContinuousClock.now - start))")
    for app in apps.prefix(top) {
        print("  \(pad(app.totalBytes)) \(app.name) · app \(app.appBytes.formattedBytes), leftovers \(app.leftoverBytes.formattedBytes) in \(app.leftovers.count)")
    }
    print("\nLeftovers of removed apps (\(orphans.count))")
    for orphan in orphans.prefix(top) {
        print("  \(pad(orphan.bytes)) \(orphan.bundleID): \(orphan.leftovers.map(\.place).joined(separator: ", "))")
    }
}

if arguments.contains("--dups") {
    let start = ContinuousClock.now
    let finder = DuplicateFinder()
    let candidates = finder.candidates(in: result)
    let sameSize = Dictionary(grouping: candidates) { $0.file.bytes }.values.filter { $0.count > 1 }
    print("\nCandidates \(candidates.count), in same-size groups \(sameSize.reduce(0) { $0 + $1.count })")
    let groups = finder.find(in: result)
    let total = groups.reduce(0) { $0 + $1.reclaimableBytes }
    print("\nDuplicates: \(groups.count) groups, \(total.formattedBytes) reclaimable (\(ContinuousClock.now - start))")
    for group in groups.prefix(top) {
        print("  \(pad(group.reclaimableBytes)) \(group.files.count)× \(group.name)")
        for file in group.files { print("        \(file.path)") }
    }
}

if let seconds = flag("watch") {
    let watcher = ChangeWatcher(root: result.rootPath, since: watchSince)
    watcher.start()
    print("\nWatching for \(seconds) s…")
    Thread.sleep(forTimeInterval: Double(seconds))
    let changes = watcher.take()
    watcher.stop()
    let before = result.totalBytes
    let start = ContinuousClock.now
    if let patches = IncrementalScan.scan(changes, in: result, options: options) {
        let updated = IncrementalScan.apply(patches, to: result, duration: ContinuousClock.now - start)
        print("Refreshed \(changes.folders.count) folders (+\(changes.subtrees.count) subtrees) → \(patches.count) re-reads in \(ContinuousClock.now - start)")
        print("Total \(before.formattedBytes) → \(updated.totalBytes.formattedBytes), \(updated.fileCount) files")
    } else {
        print("Needs a full scan (\(changes.count) changes, lost: \(changes.needsFullScan))")
    }
}
