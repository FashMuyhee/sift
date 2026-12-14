import Foundation
import Testing
@testable import SiftCore

@Suite struct DeveloperTests {
    private func analyze(_ fx: Fixture) -> (ScanResult, DeveloperReport) {
        let result = DiskScanner(options: ScanOptions()).scanBlocking(path: fx.root)
        let report = DeveloperAnalyzer(result: result, home: fx.root, minimumBytes: 1, querySimulators: false).analyze()
        return (result, report)
    }

    @Test func findsProjectNodeModulesAndBuildOutput() throws {
        let fx = try Fixture()
        try fx.file("Code/shop/package.json", bytes: 100)
        try fx.file("Code/shop/node_modules/react/index.js", bytes: 50_000)
        try fx.file("Code/shop/node_modules/react/node_modules/x/y.js", bytes: 10_000) // nested: not separate
        try fx.file("Code/shop/android/app/build.gradle", bytes: 100)
        try fx.file("Code/shop/android/app/build/out.apk", bytes: 80_000)
        try fx.file("Code/shop/ios/Podfile", bytes: 100)
        try fx.file("Code/shop/ios/build/App.app.dSYM", bytes: 40_000)
        try fx.file("Code/shop/ios/Pods/Lib/lib.a", bytes: 30_000)
        try fx.file("Code/notes/build/readme.txt", bytes: 30_000) // no marker: not a build folder
        try fx.file("Library/thing/node_modules/a.js", bytes: 30_000) // ~/Library is skipped

        let (_, report) = analyze(fx)

        let modules = try #require(report.targets.first { $0.id == "js:node_modules" })
        #expect(modules.children.map(\.title) == ["shop"])

        let builds = try #require(report.targets.first { $0.id == "projects:builds" })
        #expect(Set(builds.children.map(\.title)) == ["shop · android/app/build", "shop · ios/build", "shop · ios/Pods"])
        #expect(builds.children.first { $0.title.hasSuffix("Pods") }?.risk == .review)
        #expect(report.projectPaths.contains(fx.root + "/Code/shop/ios/build"))
        #expect(!report.projectPaths.contains(fx.root + "/Code/notes/build"))
    }

    @Test func projectBuildOutputCountsAsDeveloper() throws {
        let fx = try Fixture()
        try fx.file("Code/app/android/app/build.gradle", bytes: 100)
        try fx.file("Code/app/android/app/build/intermediates/big.bin", bytes: 90_000)

        let (result, report) = analyze(fx)
        var rules = CategoryRules(home: fx.root)
        rules.add(paths: report.projectPaths, as: .developer)
        let breakdown = StorageBreakdown.compute(for: result, rules: rules)

        #expect(breakdown[.developer] == (try fx.allocatedSize("Code/app/android/app/build/intermediates/big.bin")))
    }

    @Test func derivedDataUsesWorkspaceNames() throws {
        let fx = try Fixture()
        let folder = fx.root + "/Library/Developer/Xcode/DerivedData/Tally-abcdef"
        try fx.file("Library/Developer/Xcode/DerivedData/Tally-abcdef/Build/out.o", bytes: 60_000)
        let plist: NSDictionary = ["WorkspacePath": "/nowhere/Tally.xcworkspace",
                                   "LastAccessedDate": Date(timeIntervalSinceNow: -30 * 86_400)]
        plist.write(toFile: folder + "/info.plist", atomically: true)
        try fx.file("Library/Developer/Xcode/DerivedData/Active-xyz/Build/out.o", bytes: 30_000)
        let active: NSDictionary = ["WorkspacePath": fx.root + "/Active.xcworkspace", "LastAccessedDate": Date()]
        active.write(toFile: fx.root + "/Library/Developer/Xcode/DerivedData/Active-xyz/info.plist", atomically: true)

        let (_, report) = analyze(fx)

        let derived = try #require(report.targets.first { $0.id == "xcode:derived" })
        let tally = try #require(derived.children.first { $0.title == "Tally" })
        #expect(tally.detail == "Project no longer exists")
        #expect(tally.selectedByDefault, "built a month ago: pre-ticked")
        let activeItem = try #require(derived.children.first { $0.title == "Active" })
        #expect(!activeItem.selectedByDefault, "built today: left alone")
    }

    @Test func androidImagesKnowWhichEmulatorUsesThem() throws {
        let fx = try Fixture()
        try fx.file(".android/avd/Pixel_8.avd/userdata.img", bytes: 50_000)
        try "image.sysdir.1=system-images/android-35/google_apis/arm64-v8a/\n"
            .write(toFile: fx.root + "/.android/avd/Pixel_8.avd/config.ini", atomically: true, encoding: .utf8)
        try fx.file("Library/Android/sdk/system-images/android-35/google_apis/arm64-v8a/system.img", bytes: 70_000)
        try fx.file("Library/Android/sdk/system-images/android-33/default/arm64-v8a/system.img", bytes: 70_000)

        let (_, report) = analyze(fx)

        let images = try #require(report.targets.first { $0.id == "android:images" })
        let used = try #require(images.children.first { $0.title == "Android 15 (API 35)" })
        let unused = try #require(images.children.first { $0.title == "Android 13 (API 33)" })
        #expect(used.risk == .review && !used.selectedByDefault)
        #expect(unused.risk == .regenerable && unused.selectedByDefault)
        #expect(report.targets.first { $0.id == "android:avds" }?.children.first?.title == "Pixel 8")
    }

    @Test func keepsNewestBuildTools() throws {
        let fx = try Fixture()
        for version in ["33.0.1", "34.0.0", "35.0.0", "9.0.0"] {
            try fx.file("Library/Android/sdk/build-tools/\(version)/aapt", bytes: 20_000)
        }
        let (_, report) = analyze(fx)
        let old = try #require(report.targets.first { $0.id == "android:buildtools" })
        #expect(Set(old.children.map(\.title)) == ["33.0.1", "9.0.0"])
    }
}
