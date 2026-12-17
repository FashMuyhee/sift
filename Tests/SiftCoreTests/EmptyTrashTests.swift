import Foundation
import Testing
@testable import SiftCore

struct EmptyTrashTests {
    @Test func deletesEverythingInsideTheTrashAndKeepsTheFolder() throws {
        let fx = try Fixture()
        try fx.file(".Trash/old.zip", bytes: 40_000)
        try fx.file(".Trash/project/build/a.o", bytes: 20_000)
        let trash = fx.root + "/.Trash"

        let result = Cleaner(home: fx.root).emptyTrash(at: trash)

        #expect(result.removedItems == 2)
        #expect(result.removedBytes >= 60_000)
        #expect(result.failures.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash).isEmpty)
        #expect(FileManager.default.fileExists(atPath: trash))
    }

    @Test func refusesAFolderThatIsNotTheTrash() throws {
        let fx = try Fixture()
        let kept = try fx.file("Documents/notes.txt", bytes: 1_000)

        let result = Cleaner(home: fx.root).emptyTrash(at: fx.root + "/Documents")

        #expect(result.removedItems == 0)
        #expect(!result.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: kept))
    }

    @Test func forgetsPutBackForItemsNoLongerInTheTrash() throws {
        let fx = try Fixture()
        try fx.file("Code/app/node_modules/pkg/index.js", bytes: 5_000)
        let cleaner = Cleaner(home: fx.root)
        let item = CleanupItem(id: "nm", title: "node_modules", bytes: 5_000,
                               paths: [fx.root + "/Code/app/node_modules"])
        let record = cleaner.clean([item])
        let trashed = try #require(record.inTrash.first?.moves.first?.trashed)
        try FileManager.default.removeItem(atPath: trashed)

        let updated = cleaner.forgetEmptied(record)

        #expect(updated.entries.first?.outcome == .purged)
        #expect(updated.inTrash.isEmpty)
    }
}
