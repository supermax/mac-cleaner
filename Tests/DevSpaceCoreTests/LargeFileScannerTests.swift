import Foundation
import Testing
@testable import DevSpaceCore

private let MB = 1_000_000

private func scanner(_ root: URL, downloads: URL? = nil, excluding: [URL] = [],
                     isOnBootVolume: @escaping @Sendable (URL) -> Bool = { _ in true }) -> LargeFileScanner {
    LargeFileScanner(roots: [root], downloads: downloads ?? root.appending(path: "Downloads"), excluding: excluding,
                     minimumBytes: Int64(MB), minimumIdleDays: 90, installerMinimumBytes: Int64(MB / 2),
                     isOnBootVolume: isOnBootVolume)
}

@Test func oldLargeFileFlagged() throws {
    let root = try Fixture.makeTree(["Movies/old.mov": 2 * MB])
    try Fixture.touch(root.appending(path: "Movies/old.mov"), daysAgo: 200)
    let targets = scanner(root).scan()
    let t = try #require(targets.first)
    #expect(targets.count == 1)
    #expect(t.category == .largeFiles)
    #expect(t.safety == .reviewRequired)
    #expect(t.defaultSelected == false)
    #expect(t.title == "old.mov")
}

@Test func recentLargeFileIgnored() throws {
    let root = try Fixture.makeTree(["Movies/new.mov": 2 * MB])
    #expect(scanner(root).scan().isEmpty)
}

@Test func recentlyOpenedLargeFileIgnored() throws {
    let root = try Fixture.makeTree(["Movies/watched.mov": 2 * MB])
    try Fixture.touch(root.appending(path: "Movies/watched.mov"), daysAgo: 200, accessDaysAgo: 5)
    #expect(scanner(root).scan().isEmpty)
}

@Test func installerInDownloadsFlaggedRegardlessOfAge() throws {
    let root = try Fixture.makeTree(["Downloads/Tool.dmg": MB, "Downloads/notes.txt": MB])
    let targets = scanner(root).scan()
    #expect(targets.map(\.title) == ["Tool.dmg"])
}

@Test func skipsCloudStorageAndPackages() throws {
    let root = try Fixture.makeTree([
        "Library/CloudStorage/GoogleDrive-x/big.bin": 2 * MB,
        "Library/Mobile Documents/com~apple~CloudDocs/big.bin": 2 * MB,
        "Documents/Thing.app/Contents/big.bin": 2 * MB,
    ])
    for path in ["Library/CloudStorage/GoogleDrive-x/big.bin", "Library/Mobile Documents/com~apple~CloudDocs/big.bin", "Documents/Thing.app/Contents/big.bin"] {
        try Fixture.touch(root.appending(path: path), daysAgo: 200)
    }
    #expect(scanner(root).scan().isEmpty)
}

@Test func excludedRootsSkipped() throws {
    let root = try Fixture.makeTree(["Documents/Git/big.bin": 2 * MB])
    try Fixture.touch(root.appending(path: "Documents/Git/big.bin"), daysAgo: 200)
    #expect(scanner(root, excluding: [root.appending(path: "Documents/Git")]).scan().isEmpty)
}

@Test func largeFilesSkipOtherVolumes() throws {
    let root = try Fixture.makeTree(["Documents/ext/big.bin": 2 * MB, "Documents/local/big.bin": 2 * MB])
    try Fixture.touch(root.appending(path: "Documents/ext/big.bin"), daysAgo: 200)
    try Fixture.touch(root.appending(path: "Documents/local/big.bin"), daysAgo: 200)
    let targets = scanner(root, isOnBootVolume: { !$0.path.contains("/ext") }).scan()
    #expect(targets.count == 1)
    #expect(targets.first?.url.path.contains("/local/") == true)
}

@Test func largeFileInsideDownloadsIsSelectableAndNotDoubleCounted() async throws {
    let root = try Fixture.makeTree(["Downloads/Tool.dmg": MB, "Downloads/small.txt": 10_000])
    var downloads = try #require(CleanupTarget.defaults.first { $0.id == "downloads" })
    downloads.absolutePath = root.appending(path: "Downloads").path
    let base = downloads
    let files = scanner(root).scan()
    let result = await ScanService(baseTargets: { [base] }, extraSources: [{ files }]).run()
    let file = try #require(result.items.first { $0.target.title == "Tool.dmg" })
    #expect(file.target.isReportOnly == false)
    #expect(file.target.safety == .reviewRequired)
    let selectable = result.items.filter { !$0.target.isReportOnly }
    #expect(TargetSet.totalBytes(selectable) == file.bytes)
}
