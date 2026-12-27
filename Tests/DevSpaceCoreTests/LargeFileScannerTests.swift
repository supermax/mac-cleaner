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

@Test func largeFileSearchSkipsHiddenAndBuildFolders() throws {
    let root = try Fixture.makeTree(["Documents/web/.git/pack.bin": 2 * MB, "Documents/web/node_modules/big.bin": 2 * MB,
                                     "Documents/old.mov": 2 * MB])
    for path in ["Documents/web/.git/pack.bin", "Documents/web/node_modules/big.bin", "Documents/old.mov"] {
        try Fixture.touch(root.appending(path: path), daysAgo: 200)
    }
    #expect(scanner(root).scan().map(\.title) == ["old.mov"])
}

@Test func largeFileSearchStopsAtEntryLimit() throws {
    var spec: [String: Int] = [:]
    for i in 0..<20 { spec["Movies/f\(i).bin"] = MB + 1 }
    let root = try Fixture.makeTree(spec)
    for i in 0..<20 { try Fixture.touch(root.appending(path: "Movies/f\(i).bin"), daysAgo: 200) }
    let limited = LargeFileScanner(roots: [root], downloads: root.appending(path: "Downloads"), minimumBytes: Int64(MB),
                                   maxEntries: 5, isOnBootVolume: { _ in true })
    #expect(limited.scan().count <= 5)
}

// PR #2: a root that is itself excluded (a project folder) isn't searched.
@Test func excludedRootIsSkipped() throws {
    let root = try Fixture.makeTree(["Documents/old.mov": 2 * MB])
    try Fixture.touch(root.appending(path: "Documents/old.mov"), daysAgo: 200)
    let docs = root.appending(path: "Documents")
    let s = LargeFileScanner(roots: [docs], downloads: root.appending(path: "Downloads"), excluding: [docs],
                             minimumBytes: Int64(MB), isOnBootVolume: { _ in true })
    #expect(s.scan().isEmpty)
}

// PR #2 round 2: a project folder configured through a symlink, or spelled in another case, is still excluded.
@Test func excludedSymlinkOrRecasedRootIsHonoured() throws {
    let root = try Fixture.makeTree(["Documents/Work/old.mov": 2 * MB, "Documents/Other/keep.mov": 2 * MB])
    try Fixture.touch(root.appending(path: "Documents/Work/old.mov"), daysAgo: 200)
    try Fixture.touch(root.appending(path: "Documents/Other/keep.mov"), daysAgo: 200)
    let link = root.appending(path: "Projects")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "Documents/Work"))
    let docs = root.appending(path: "Documents")
    #expect(scanner(docs, excluding: [link]).scan().map(\.title) == ["keep.mov"])
    #expect(scanner(docs, excluding: [root.appending(path: "documents/WORK")]).scan().map(\.title) == ["keep.mov"])
}
