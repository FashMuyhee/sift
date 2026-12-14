import Foundation
import Testing
@testable import SiftCore

/// Builds a throwaway folder tree and removes it afterwards.
final class Fixture {
    let root: String

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("sift-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = DiskScanner.resolve(base.path)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    @discardableResult
    func file(_ relative: String, bytes: Int) throws -> String {
        let path = root + "/" + relative
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Random bytes, so APFS compression can't shrink the file below its logical size.
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    func allocatedSize(_ relative: String) throws -> UInt64 {
        let values = try URL(fileURLWithPath: root + "/" + relative)
            .resourceValues(forKeys: [.totalFileAllocatedSizeKey])
        return UInt64(values.totalFileAllocatedSize ?? 0)
    }
}

@Suite struct ScannerTests {
    @Test func totalsMatchAllocatedSizes() throws {
        let fx = try Fixture()
        let files = ["a/one.txt": 10_000, "a/b/two.mov": 3_000_000, "c/three.png": 50_000, "top.zip": 1_500_000]
        var expected: UInt64 = 0
        for (path, size) in files {
            try fx.file(path, bytes: size)
            expected += try fx.allocatedSize(path)
        }

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)

        #expect(result.totalBytes == expected)
        #expect(result.fileCount == 4)
        #expect(result.directoryCount == 4) // root, a, a/b, c
        #expect(result.root.child(named: "a")?.child(named: "b")?.ownFileCount == 1)
    }

    @Test func largeFilesAreKeptAndClassified() throws {
        let fx = try Fixture()
        try fx.file("clip.MOV", bytes: 2_000_000)
        try fx.file("note.txt", bytes: 100)

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)
        let large = result.root.largestFiles(limit: 10)

        #expect(large.map(\.file.name) == ["clip.MOV"])
        #expect(large.first?.file.kind == .video)
        #expect(large.first?.path == fx.root + "/clip.MOV")
    }

    @Test func hardLinksCountOnce() throws {
        let fx = try Fixture()
        let original = try fx.file("original.bin", bytes: 2_000_000)
        try FileManager.default.linkItem(atPath: original, toPath: fx.root + "/link.bin")
        let size = try fx.allocatedSize("original.bin")

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)

        #expect(result.fileCount == 2)
        #expect(result.totalBytes == size)
    }

    @Test func symlinksAreNotFollowed() throws {
        let fx = try Fixture()
        let outside = try Fixture()
        try outside.file("big.bin", bytes: 4_000_000)
        try FileManager.default.createSymbolicLink(atPath: fx.root + "/shortcut", withDestinationPath: outside.root)

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)

        #expect(result.totalBytes < 100_000)
        #expect(result.directoryCount == 1)
    }

    @Test func unreadableFoldersAreReported() throws {
        let fx = try Fixture()
        try fx.file("locked/secret.txt", bytes: 1_000)
        chmod(fx.root + "/locked", 0o000)
        defer { chmod(fx.root + "/locked", 0o755) }

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)

        #expect(result.restrictedDirectories == 1)
        #expect(result.root.child(named: "locked")?.status == .restricted)
    }

    @Test(arguments: [1, 2, 8])
    func threadCountDoesNotChangeResults(threads: Int) throws {
        let fx = try Fixture()
        for i in 0..<40 { try fx.file("d\(i % 7)/e\(i % 3)/f\(i).dat", bytes: 4_096 * (i + 1)) }
        var options = ScanOptions()
        options.threadCount = 1
        let baseline = DiskScanner(options: options).scanBlocking(path: fx.root)
        options.threadCount = threads

        let result = DiskScanner(options: options).scanBlocking(path: fx.root)

        #expect(result.totalBytes == baseline.totalBytes)
        #expect(result.fileCount == 40)
    }
}

@Suite struct CategoryTests {
    @Test func extensionsClassifyCaseInsensitively() {
        #expect(FileKind.classify(name: "Holiday.MP4") == .video)
        #expect(FileKind.classify(name: "scan.heic") == .image)
        #expect(FileKind.classify(name: "Xcode_27.xip") == .archive)
        #expect(FileKind.classify(name: ".zshrc") == .other)
        #expect(FileKind.classify(name: "README") == .other)
        #expect(FileKind.classify(name: "trailingdot.") == .other)
    }

    @Test func foldersOverrideExtensions() throws {
        let fx = try Fixture()
        try fx.file("Tool.app/Contents/Resources/icon.png", bytes: 200_000)
        try fx.file("project/node_modules/pkg/video.mp4", bytes: 200_000)
        try fx.file("Movies/trip.mov", bytes: 300_000)
        try fx.file("cache-home/Library/Caches/com.example/blob", bytes: 100_000)

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)
        let breakdown = StorageBreakdown.compute(for: result, rules: CategoryRules(home: fx.root + "/cache-home"))

        #expect(breakdown[.apps] == (try fx.allocatedSize("Tool.app/Contents/Resources/icon.png")))
        #expect(breakdown[.developer] == (try fx.allocatedSize("project/node_modules/pkg/video.mp4")))
        #expect(breakdown[.movies] == (try fx.allocatedSize("Movies/trip.mov")))
        #expect(breakdown[.caches] == (try fx.allocatedSize("cache-home/Library/Caches/com.example/blob")))
        #expect(breakdown.total == result.totalBytes)
    }

    @Test func itemsNameTheFoldersBehindEachCategory() throws {
        let fx = try Fixture()
        try fx.file("Pictures/Trip.photoslibrary/originals/A/img.heic", bytes: 400_000)
        try fx.file("Pictures/Trip.photoslibrary/originals/B/img.heic", bytes: 400_000)
        try fx.file("Downloads/movie.mp4", bytes: 300_000)
        try fx.file("Downloads/notes.pdf", bytes: 20_000)

        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)
        let breakdown = StorageBreakdown.compute(for: result, rules: CategoryRules(home: fx.root + "/nohome"))

        let images = try #require(breakdown.items[.images])
        #expect(images.map(\.node.name) == ["Trip.photoslibrary"])
        #expect(images.first?.isWholeFolder == true)

        let movies = try #require(breakdown.items[.movies])
        #expect(movies.map(\.node.name) == ["Downloads"])
        #expect(movies.first?.isWholeFolder == false)
        #expect(movies.first?.bytes == (try fx.allocatedSize("Downloads/movie.mp4")))
    }
}
