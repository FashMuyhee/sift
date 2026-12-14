import Foundation
import Testing
@testable import SiftCore

@Suite struct DuplicateTests {
    @Test func findsRealCopiesAndKeepsTheOldest() throws {
        let fx = try Fixture()
        let original = try fx.file("Projects/talk.mov", bytes: 2_500_000)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400 * 30)],
                                              ofItemAtPath: original)
        let data = try Data(contentsOf: URL(fileURLWithPath: original))
        try FileManager.default.createDirectory(atPath: fx.root + "/Downloads", withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: fx.root + "/Downloads/talk copy.mov"), options: [])
        // Same size, different contents: must not match.
        try fx.file("Projects/other.mov", bytes: 2_500_000)
        // A copy inside an app bundle or ~/Library is never offered.
        try FileManager.default.createDirectory(atPath: fx.root + "/Library", withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: fx.root + "/Library/cached.mov"))
        // Nor inside a code repository.
        try FileManager.default.createDirectory(atPath: fx.root + "/Code/site/.git", withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: fx.root + "/Code/site/promo.mov"))

        let result = DiskScanner().scanBlocking(path: fx.root)
        let groups = DuplicateFinder(home: fx.root).find(in: result)

        try #require(groups.count == 1)
        let group = groups[0]
        #expect(group.files.count == 2)
        #expect(group.files[0].path == original, "the older copy outside Downloads is kept")
        #expect(group.extraCopies.first?.path == fx.root + "/Downloads/talk copy.mov")
        #expect(group.reclaimableBytes >= 2_500_000)
    }

    @Test func clonesFreeNothing() throws {
        let fx = try Fixture()
        let original = try fx.file("a/disk.img", bytes: 3_000_000)
        try FileManager.default.copyItem(atPath: original, toPath: fx.root + "/a/disk copy.img")
        // copyItem on APFS makes a clone: same bytes, no extra space.
        let result = DiskScanner().scanBlocking(path: fx.root)
        #expect(DuplicateFinder(home: fx.root).find(in: result).isEmpty)
    }
}

@Suite struct AppTests {
    @Test func matchesLeftoversByBundleID() {
        let id = "com.tinyspeck.slackmacgap"
        #expect(AppLeftovers.matches("com.tinyspeck.slackmacgap", bundleID: id, name: "Slack"))
        #expect(AppLeftovers.matches("com.tinyspeck.slackmacgap.plist", bundleID: id, name: "Slack"))
        #expect(AppLeftovers.matches("com.tinyspeck.slackmacgap.savedState", bundleID: id, name: "Slack"))
        #expect(AppLeftovers.matches("BQR82RBBHL.com.tinyspeck.slackmacgap", bundleID: id, name: "Slack"))
        #expect(AppLeftovers.matches("Slack", bundleID: id, name: "Slack"))
        #expect(!AppLeftovers.matches("com.tinyspeck.slackmacgapfoo", bundleID: id, name: "Slack"))
        #expect(!AppLeftovers.matches("Slack Helper Data", bundleID: id, name: "Slack"))
        #expect(!AppLeftovers.matches("Arc", bundleID: "company.thebrowser.Browser", name: "Arc"), "short names never match")
    }

    @Test func readsBundleIDsFromEntries() {
        #expect(AppInventory.bundleID(fromEntry: "com.foo.Bar.plist") == "com.foo.bar")
        #expect(AppInventory.bundleID(fromEntry: "com.foo.Bar.savedState") == "com.foo.bar")
        #expect(AppInventory.bundleID(fromEntry: "Google") == nil)
        #expect(AppInventory.bundleID(fromEntry: "My Stuff.v2.backup") == nil)
    }

    @Test func findsAnAppAndItsLeftovers() throws {
        let fx = try Fixture()
        let app = fx.root + "/Apps/Tally.app/Contents"
        try FileManager.default.createDirectory(atPath: app + "/MacOS", withIntermediateDirectories: true)
        let plist: NSDictionary = ["CFBundleIdentifier": "com.example.tally", "CFBundleName": "Tally",
                                   "CFBundleShortVersionString": "2.1", "CFBundleExecutable": "Tally",
                                   "CFBundlePackageType": "APPL"]
        plist.write(toFile: app + "/Info.plist", atomically: true)
        try fx.file("Apps/Tally.app/Contents/MacOS/Tally", bytes: 2_000_000)
        try fx.file("Library/Application Support/Tally/db.sqlite", bytes: 1_500_000)
        try fx.file("Library/Caches/com.example.tally/cache.bin", bytes: 1_200_000)
        try fx.file("Library/Preferences/com.example.tally.plist", bytes: 600)
        try fx.file("Library/Application Support/Tallyho/keep.txt", bytes: 600)

        let result = DiskScanner().scanBlocking(path: fx.root)
        let apps = AppInventory(home: fx.root, applicationFolders: [fx.root + "/Apps"]).apps(in: result)

        let tally = try #require(apps.first)
        #expect(tally.name == "Tally" && tally.version == "2.1")
        #expect(tally.appBytes >= 2_000_000)
        #expect(Set(tally.leftovers.map(\.place)) == ["Application Support", "Caches", "Preferences"])
        #expect(!tally.leftovers.contains { $0.path.contains("Tallyho") })
        let item = tally.cleanupItem()
        #expect(item.paths.count == 4 && item.bytes >= 4_700_000)
    }

    @Test func refusesLibraryRoots() {
        let home = "/Users/someone"
        for folder in ["Containers", "Preferences", "Group Containers", "Saved Application State"] {
            #expect(CleanupSafety.refusal(for: home + "/Library/" + folder, home: home) != nil)
        }
        #expect(CleanupSafety.refusal(for: home + "/Library/Containers/com.example.tally", home: home) == nil)
    }
}

@Suite(.serialized) struct IncrementalTests {
    @Test func refreshMatchesAFullScan() throws {
        let fx = try Fixture()
        try fx.file("a/one.bin", bytes: 2_000_000)
        try fx.file("a/deep/two.bin", bytes: 300_000)
        try fx.file("c/three.bin", bytes: 1_500_000)
        let result = DiskScanner().scanBlocking(path: fx.root)

        // Change the disk: a new file, a deleted folder, a new folder tree, a grown deep file.
        try fx.file("a/four.bin", bytes: 1_200_000)
        try FileManager.default.removeItem(atPath: fx.root + "/c")
        try fx.file("d/e/five.bin", bytes: 2_200_000)
        try fx.file("a/deep/two.bin", bytes: 900_000)

        var changes = ChangeWatcher.Changes()
        changes.folders = [fx.root + "/a", fx.root + "/c", fx.root, fx.root + "/a/deep"]
        let patches = try #require(IncrementalScan.scan(changes, in: result, options: ScanOptions()))
        let updated = IncrementalScan.apply(patches, to: result, duration: .zero)
        let fresh = DiskScanner().scanBlocking(path: fx.root)

        #expect(updated.totalBytes == fresh.totalBytes)
        #expect(updated.fileCount == fresh.fileCount)
        #expect(updated.directoryCount == fresh.directoryCount)
        #expect(updated.root.child(named: "c") == nil)
        #expect(updated.node(at: fx.root + "/d/e")?.largeFiles.first?.name == "five.bin")
        #expect(updated.root.children.first?.name == "a", "children stay sorted by size")
    }

    @Test func tooManyChangesMeansFullScan() throws {
        let fx = try Fixture()
        let result = DiskScanner().scanBlocking(path: fx.root)
        var changes = ChangeWatcher.Changes()
        changes.needsFullScan = true
        #expect(IncrementalScan.scan(changes, in: result) == nil)
    }

    @Test func watcherSeesNewFiles() async throws {
        let fx = try Fixture()
        let watcher = ChangeWatcher(root: fx.root, since: ChangeWatcher.now)
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try fx.file("new/file.bin", bytes: 10_000)
        // Other events (the fixture folder appearing in its parent) may come first: wait for ours.
        func seen() -> Bool {
            let pending = watcher.pending
            return pending.folders.union(pending.subtrees).contains { $0 == fx.root || $0.hasPrefix(fx.root + "/") }
        }
        for _ in 0..<100 where !seen() { try await Task.sleep(for: .milliseconds(100)) }
        #expect(seen(), "got \(watcher.pending.folders)")
    }
}
