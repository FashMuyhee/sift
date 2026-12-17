import Testing
@testable import SiftCore

struct PathSelectionTests {
    @Test func pickingAFolderTakesInWhatWasPickedInsideIt() {
        var selection = PathSelection()
        selection.toggle("/u/Library/Caches/app/blobs", bytes: 300)
        selection.toggle("/u/Library/Caches/other", bytes: 50)

        selection.toggle("/u/Library/Caches/app", bytes: 1_000)

        #expect(selection.count == 2)
        #expect(selection.totalBytes == 1_050)
        #expect(selection.covers("/u/Library/Caches/app/blobs"))
        #expect(!selection.contains("/u/Library/Caches/app/blobs"))
    }

    @Test func coveredPathsCannotBePickedTwice() {
        var selection = PathSelection()
        selection.toggle("/u/Library/Caches/app", bytes: 1_000)

        selection.toggle("/u/Library/Caches/app/blobs", bytes: 300)

        #expect(selection.count == 1)
        #expect(selection.totalBytes == 1_000)
    }

    @Test func siblingsWithASharedPrefixAreNotNested() {
        var selection = PathSelection()
        selection.toggle("/u/Library/Caches/foo", bytes: 10)

        #expect(!selection.covers("/u/Library/Caches/foobar"))
        selection.toggle("/u/Library/Caches/foobar", bytes: 20)
        #expect(selection.count == 2)
    }

    @Test func togglingAgainUnpicksAndItemsAreLargestFirst() {
        var selection = PathSelection()
        selection.toggle("/u/a", bytes: 10)
        selection.toggle("/u/b", bytes: 90)
        selection.toggle("/u/c", bytes: 40)
        selection.toggle("/u/c", bytes: 40)

        #expect(selection.items.map(\.paths) == [["/u/b"], ["/u/a"]])
        #expect(selection.items.first?.id == PathSelection.id(for: "/u/b"))
        #expect(selection.items.first?.title == "b")
    }

    @Test func pickingIsIdempotentAndSkipsCoveredPaths() {
        var selection = PathSelection()
        selection.pick("/u/c/app", bytes: 100)
        selection.pick("/u/c/app", bytes: 100)
        selection.pick("/u/c/app/inner", bytes: 40)

        #expect(selection.count == 1)
        #expect(selection.totalBytes == 100)
    }
}
