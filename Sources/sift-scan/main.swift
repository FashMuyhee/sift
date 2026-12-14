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
