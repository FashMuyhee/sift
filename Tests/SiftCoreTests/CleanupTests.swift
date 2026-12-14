import Foundation
import Testing
@testable import SiftCore

@Suite(.serialized) struct CleanupTests {
    private func target(_ id: String, paths: [String], method: CleanupMethod = .trash, bytes: UInt64 = 1_000) -> DevTarget {
        var target = DevTarget(id: id, group: .projects, title: id, detail: nil, risk: .regenerable,
                               about: "", recovery: "", command: nil, paths: paths, bytes: bytes,
                               lastUsed: nil, children: [], selectedByDefault: true)
        target.method = method
        return target
    }

    @Test func movesToTrashAndPutsBack() throws {
        let fx = try Fixture()
        try fx.file("Code/app/node_modules/pkg/index.js", bytes: 5_000)
        let path = fx.root + "/Code/app/node_modules"
        let cleaner = Cleaner(home: fx.root)

        let record = cleaner.clean([target("nm", paths: [path])])

        #expect(record.entries.first?.outcome == .removed)
        #expect(!FileManager.default.fileExists(atPath: path))
        let trashed = try #require(record.inTrash.first?.moves.first?.trashed)
        #expect(FileManager.default.fileExists(atPath: trashed))

        let restored = cleaner.putBack(record)

        #expect(restored.entries.first?.outcome == .restored)
        #expect(FileManager.default.fileExists(atPath: path + "/pkg/index.js"))
        #expect(restored.inTrash.isEmpty)
    }

    @Test func deletesPermanentlyOnlyInsideTrash() throws {
        let fx = try Fixture()
        try fx.file("Code/app/build/out.bin", bytes: 5_000)
        let cleaner = Cleaner(home: fx.root)
        let record = cleaner.clean([target("b", paths: [fx.root + "/Code/app/build"])])
        let trashed = try #require(record.inTrash.first?.moves.first?.trashed)

        let purged = cleaner.deletePermanently(record)

        #expect(purged.entries.first?.outcome == .purged)
        #expect(!FileManager.default.fileExists(atPath: trashed))
    }

    @Test func refusesProtectedPaths() {
        let home = "/Users/someone"
        for path in [home, home + "/Documents", home + "/Library", home + "/Code", "/System/Library",
                     "/Applications", "/Applications/Utilities", "/Applications/Xcode.app/Contents",
                     home + "/Code/../Documents/x"] {
            #expect(CleanupSafety.refusal(for: path, home: home) != nil, "should refuse \(path)")
        }
        for path in [home + "/Code/app/node_modules", home + "/Library/Developer/Xcode/DerivedData/App-x",
                     "/Library/Developer/CoreSimulator/Volumes/iOS", "/Applications/Slack.app",
                     "/Applications/Utilities/Tool.app"] {
            #expect(CleanupSafety.refusal(for: path, home: home) == nil, "should allow \(path)")
        }
    }

    @Test func refusedPathStaysPut() throws {
        let fx = try Fixture()
        try fx.file("Code/keep.txt", bytes: 100)
        let record = Cleaner(home: fx.root).clean([target("x", paths: [fx.root + "/Code"])])

        guard case .failed = record.entries.first?.outcome else {
            Issue.record("expected a refusal")
            return
        }
        #expect(FileManager.default.fileExists(atPath: fx.root + "/Code/keep.txt"))
    }

    @Test func toolFailuresAreReported() {
        let record = Cleaner(home: "/tmp").clean([
            target("ok", paths: [], method: .tool(executable: "/usr/bin/true", arguments: [])),
            target("bad", paths: [], method: .tool(executable: "/usr/bin/false", arguments: [])),
            target("manual", paths: [], method: .manual("Do it in Xcode.")),
        ])
        #expect(record.entries.map(\.outcome) == [.removed, .failed("Exited with status 1."), .skipped("Do it in Xcode.")])
        #expect(record.removedByTools.map(\.id) == ["ok"])
    }

    @Test func logRoundTrips() throws {
        let fx = try Fixture()
        let log = CleanupLog(url: URL(fileURLWithPath: fx.root + "/log/cleanups.json"))
        let record = CleanupRecord(id: UUID(), date: .now, entries: [
            CleanupEntry(id: "a", title: "A", bytes: 10, method: "Moves to the Trash",
                         moves: [.init(original: "/x", trashed: "/y")], outcome: .removed),
        ])
        log.save([record])
        #expect(log.load().first?.inTrash.first?.moves.first?.trashed == "/y")
    }

    @Test func reportDropsCleanedItems() {
        let a = target("a", paths: ["/a"], bytes: 100)
        let b = target("b", paths: ["/b"], bytes: 50)
        let parent = DevTarget(id: "p", group: .projects, title: "P", detail: nil, risk: .regenerable, about: "",
                               recovery: "", command: nil, paths: [], bytes: 150, lastUsed: nil,
                               children: [a, b], selectedByDefault: false)
        let report = DeveloperReport(targets: [parent], projectPaths: [])

        let after = report.removing(["a"])

        #expect(after.totalBytes == 50)
        #expect(after.targets.first?.children.map(\.id) == ["b"])
        #expect(report.removing(["a", "b"]).targets.isEmpty)
    }
}
