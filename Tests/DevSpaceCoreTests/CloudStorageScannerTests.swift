import Foundation
import Testing
@testable import DevSpaceCore

private let MB: Int64 = 1_000_000
private let uploaded = CloudStatusRead.cloud(.downloaded(localBytes: MB, upload: .uploaded))
private let unknown = CloudStatusRead.cloud(.downloaded(localBytes: MB, upload: .unknown))
private let pending = CloudStatusRead.cloud(.downloaded(localBytes: MB, upload: .pending))
private let onlineOnly = CloudStatusRead.cloud(.onlineOnly(logicalBytes: 5 * MB))
private let unreadable = CloudStatusRead.unreadable(reason: "test")

/// Status by file name; names not listed are unreadable.
private func statuses(_ map: [String: CloudStatusRead]) -> @Sendable (URL) -> CloudStatusRead {
    { map[$0.lastPathComponent] ?? .unreadable(reason: "not in fixture") }
}

/// Status that changes on the second read of a file (scan read, then the re-check before eviction).
private final class Sequenced: @unchecked Sendable {
    private let lock = NSLock()
    private var reads: [String: Int] = [:]
    private let first: [String: CloudStatusRead]
    private let later: [String: CloudStatusRead]
    init(first: [String: CloudStatusRead], later: [String: CloudStatusRead]) { self.first = first; self.later = later }
    func status(_ url: URL) -> CloudStatusRead {
        let name = url.lastPathComponent
        let n = lock.withLock { () -> Int in reads[name, default: 0] += 1; return reads[name]! }
        return (n == 1 ? first[name] : later[name] ?? first[name]) ?? .unreadable(reason: "not in fixture")
    }
}

private func provider(_ root: URL, name: String = "GoogleDrive") -> CloudProvider {
    CloudProvider(name: name, root: root, hasDatedSuffix: CloudProvider.hasDatedSuffix(root.lastPathComponent))
}

private func report(_ root: URL, _ map: [String: CloudStatusRead], enumerate: CloudEnumerate? = nil) throws -> CloudProviderReport {
    let scanner = CloudStorageScanner(providers: [provider(root)], status: statuses(map),
                                      enumerate: enumerate ?? CloudStorageScanner.defaultEnumerate)
    return try #require(scanner.scan().first)
}

private func evict(_ urls: [URL], status: (URL) -> CloudStatusRead, enumerate: CloudEnumerate = CloudStorageScanner.fullEnumerate) -> (CloudEvictionResult, [String]) {
    var called: [String] = []
    let result = CloudEvictor.evict(urls, status: status, enumerate: enumerate, evict: { called.append($0.lastPathComponent) })
    return (result, called)
}

// MARK: classify

@Test func classifyRequiresBothUploadKeys() {
    func upload(_ up: Bool?, _ uploading: Bool?) -> CloudFileStatus {
        CloudStatusReader.classify(downloading: .current, isUploaded: up, isUploading: uploading, isDataless: false, logicalBytes: 10, localBytes: 10)
    }
    #expect(upload(true, nil) == .downloaded(localBytes: 10, upload: .unknown))
    #expect(upload(true, false) == .downloaded(localBytes: 10, upload: .uploaded))
    #expect(upload(nil, false) == .downloaded(localBytes: 10, upload: .unknown))
    #expect(upload(false, nil) == .downloaded(localBytes: 10, upload: .pending))
    #expect(upload(true, true) == .downloaded(localBytes: 10, upload: .pending))
}

@Test func classifyDatalessIsOnlineOnly() {
    #expect(CloudStatusReader.classify(downloading: nil, isUploaded: true, isUploading: false, isDataless: true, logicalBytes: 7, localBytes: 0)
            == .onlineOnly(logicalBytes: 7))
    #expect(CloudStatusReader.classify(downloading: .notDownloaded, isUploaded: nil, isUploading: nil, isDataless: false, logicalBytes: 7, localBytes: 0)
            == .onlineOnly(logicalBytes: 7))
}

@Test func unknownUploadStateNotEvictable() throws {
    #expect(CloudFileStatus.downloaded(localBytes: MB, upload: .unknown).isEvictable == false)
    let root = try Fixture.makeTree(["a.txt": 1])
    let r = try report(root, ["a.txt": unknown])
    #expect(r.localBytes >= MB)
    #expect(r.evictableBytes == 0)
    #expect(r.unknownCount == 1)
}

@Test func pendingNotEvictable() throws {
    #expect(CloudFileStatus.downloaded(localBytes: MB, upload: .pending).isEvictable == false)
    let root = try Fixture.makeTree(["a.txt": 1])
    let r = try report(root, ["a.txt": pending])
    #expect(r.evictableBytes == 0)
    #expect(r.pendingCount == 1)
}

@Test func readerNeverReportsNotCloudOnError() {
    let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/file.txt")
    guard case .unreadable = CloudStatusReader.status(of: missing) else {
        Issue.record("expected unreadable"); return
    }
}

// MARK: providers

@Test func datedSuffixDetected() {
    #expect(CloudProvider.hasDatedSuffix("GoogleDrive-x (01-03-2026 09:08)"))
    #expect(!CloudProvider.hasDatedSuffix("GoogleDrive-x"))
}

@Test func discoversICloudDrive() throws {
    let home = try Fixture.makeTree([
        "Library/Mobile Documents/com~apple~CloudDocs/": 0,
        "Library/CloudStorage/GoogleDrive-me@example.com/": 0,
        "Library/CloudStorage/GoogleDrive-me@example.com (01-03-2026 09:08)/": 0,
    ])
    let providers = CloudStorageScanner.discoverProviders(home: home)
    #expect(providers.contains { $0.name == "iCloud Drive" && $0.root.lastPathComponent == "com~apple~CloudDocs" })
    #expect(providers.filter { $0.name == "GoogleDrive" }.count == 2)
    #expect(providers.contains { $0.hasDatedSuffix })
}

// MARK: report

@Test func aggregatesPerProvider() throws {
    let root = try Fixture.makeTree(["Docs/a.txt": 1, "Docs/b.txt": 1, "Photos/c.jpg": 1, "d.txt": 1])
    let r = try report(root, ["a.txt": uploaded, "b.txt": pending, "c.jpg": onlineOnly, "d.txt": .notCloud(localBytes: 2 * MB)])
    #expect(r.localBytes == 4 * MB)
    #expect(r.localCount == 3)
    #expect(r.evictableBytes == MB)
    #expect(r.onlineOnlyBytes == 5 * MB)
    #expect(r.onlineOnlyCount == 1)
    #expect(r.pendingCount == 1)
    #expect(r.notCloudCount == 1)
    #expect(r.notCloudBytes == 2 * MB)
    #expect(r.largestLocalFiles.first?.url.lastPathComponent == "d.txt")
}

@Test func folderWithBlockedDescendantBlocked() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/sub/c": 1, "F/sub/d": 1])
    let r = try report(root, ["a": uploaded, "b": uploaded, "c": uploaded, "d": unknown])
    let folder = try #require(r.folders.first { $0.url.lastPathComponent == "F" })
    #expect(folder.blockingCount == 1)
    #expect(folder.evictableCount == 3)
    #expect(r.folders.contains { $0.url.lastPathComponent == "sub" }) // two levels deep
}

@Test func unreadableStatusInFolderBlocks() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/c": 1])
    let map = ["a": uploaded, "b": uploaded, "c": unreadable]
    let folder = try #require(try report(root, map).folders.first)
    #expect(folder.blockingCount == 1)
    let (result, called) = evict([root.appending(path: "F")], status: statuses(map))
    #expect(called.isEmpty)
    #expect(result.skipped.count == 1)
}

@Test func notCloudFilesCountAsLocal() throws {
    let root = try Fixture.makeTree(["a": 1, "b": 1])
    let r = try report(root, ["a": .notCloud(localBytes: MB), "b": .notCloud(localBytes: MB)])
    #expect(r.localBytes >= 2 * MB)
    #expect(r.notCloudCount == 2)
    #expect(r.evictableBytes == 0)
}

@Test func unreadableFilesCountedAndShown() throws {
    let root = try Fixture.makeTree(["a": 50_000])
    let r = try report(root, ["a": unreadable])
    #expect(r.unreadableCount == 1)
    #expect(r.localBytes >= 50_000) // lstat size of the unreadable file
}

@Test func enumerationErrorBlocksFolder() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1])
    let folder = root.appending(path: "F")
    let enumerate: CloudEnumerate = { dir in
        CloudEnumeration(files: [dir.appending(path: "a"), dir.appending(path: "b")].filter { _ in true },
                         errors: [folder.appending(path: "x")])
    }
    let map = ["a": uploaded, "b": uploaded]
    let r = try report(root, map, enumerate: enumerate)
    #expect((r.folders.first { $0.url.lastPathComponent == "F" }?.blockingCount ?? 0) >= 1)
    #expect(r.unreadableCount >= 1)
    let (result, called) = evict([folder], status: statuses(map), enumerate: enumerate)
    #expect(called.isEmpty)
    #expect(result.skipped.count == 1)
}

// MARK: possibly-old folders

@Test func datedFolderWithCloudMetadataGetsNoTrashTarget() throws {
    let root = try Fixture.makeTree(["GoogleDrive-me (01-03-2026 09:08)/a": 1, "GoogleDrive-me (01-03-2026 09:08)/b": 1])
    let r = try report(root.appending(path: "GoogleDrive-me (01-03-2026 09:08)"), ["a": uploaded, "b": .notCloud(localBytes: 1)])
    #expect(r.isPossiblyOld)
    #expect(r.possiblyOldTarget == nil)
}

@Test func datedFolderWithEnumerationErrorGetsNoTrashTarget() throws {
    let root = try Fixture.makeTree(["GoogleDrive-me (01-03-2026 09:08)/a": 1])
    let dated = root.appending(path: "GoogleDrive-me (01-03-2026 09:08)")
    let r = try report(dated, ["a": .notCloud(localBytes: 1)], enumerate: { _ in
        CloudEnumeration(files: [dated.appending(path: "a")], errors: [dated.appending(path: "x")])
    })
    #expect(r.possiblyOldTarget == nil)
}

@Test func datedFolderWithUnreadableFileGetsNoTrashTarget() throws {
    let name = "GoogleDrive-me (01-03-2026 09:08)"
    let root = try Fixture.makeTree(["\(name)/a": 1, "\(name)/b": 1, "\(name)/c": 1, "\(name)/d": 1])
    let local = CloudStatusRead.notCloud(localBytes: 1)
    let r = try report(root.appending(path: name), ["a": local, "b": local, "c": local, "d": unreadable])
    #expect(r.possiblyOldTarget == nil)
}

@Test func datedPlainFolderGetsReviewRequiredTarget() throws {
    let name = "GoogleDrive-me (01-03-2026 09:08)"
    let root = try Fixture.makeTree(["\(name)/a": 1, "\(name)/b": 1])
    let local = CloudStatusRead.notCloud(localBytes: 1)
    let r = try report(root.appending(path: name), ["a": local, "b": local])
    let target = try #require(r.possiblyOldTarget)
    #expect(target.safety == .reviewRequired)
    #expect(target.defaultSelected == false)
    #expect(target.category == .cloud)
    #expect(target.title.hasPrefix("Possibly old"))
}

// MARK: eviction

@Test func evictorRechecksStatus() throws {
    let root = try Fixture.makeTree(["a": 1])
    let seq = Sequenced(first: ["a": uploaded], later: ["a": pending])
    let (result, called) = evict([root.appending(path: "a")], status: seq.status)
    #expect(called.isEmpty)
    #expect(result.skipped.count == 1)
}

@Test func evictorRefusesFolderWithBlockedDescendant() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/c": 1])
    let (result, called) = evict([root.appending(path: "F")], status: statuses(["a": uploaded, "b": uploaded, "c": unknown]))
    #expect(result.evicted.isEmpty)
    #expect(result.skipped.map(\.0.lastPathComponent) == ["F"])
    #expect(called.isEmpty)
}

@Test func evictorEvictsFullyUploadedFolder() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/sub/c": 1])
    let (result, called) = evict([root.appending(path: "F")], status: statuses(["a": uploaded, "b": uploaded, "c": uploaded]))
    #expect(result.evicted.count == 3)
    #expect(Set(called) == ["a", "b", "c"])
}

@Test func evictorStopsFolderWhenStatusChangesMidway() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/c": 1])
    let seq = Sequenced(first: ["a": uploaded, "b": uploaded, "c": uploaded], later: ["b": pending])
    let (result, called) = evict([root.appending(path: "F")], status: seq.status)
    #expect(result.evicted.count == 1)
    #expect(called == ["a"])
    #expect(!result.skipped.isEmpty)
}

@Test func mixedFolderEvictsOnlyDownloaded() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/c": 1, "F/d": 1, "F/e": 1])
    let map = ["a": uploaded, "b": uploaded, "c": onlineOnly, "d": onlineOnly, "e": .notCloud(localBytes: 1)]
    let folder = try #require(try report(root, map).folders.first { $0.url.lastPathComponent == "F" })
    #expect(folder.blockingCount == 0)
    #expect(folder.evictableCount == 2)
    let (result, called) = evict([root.appending(path: "F")], status: statuses(map))
    #expect(Set(called) == ["a", "b"])
    #expect(result.alreadyOnlineOnly == 2)
    #expect(result.notCloud == 1)
    #expect(result.skipped.isEmpty)
}

@Test func fileTurnedOnlineOnlyAtRecheckIsDone() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1, "F/c": 1])
    let seq = Sequenced(first: ["a": uploaded, "b": uploaded, "c": uploaded], later: ["b": onlineOnly])
    let (result, called) = evict([root.appending(path: "F")], status: seq.status)
    #expect(called == ["a", "c"])
    #expect(result.skipped.isEmpty)
}

@Test func onlineOnlyFolderHasNothingToEvict() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/b": 1])
    let (result, called) = evict([root.appending(path: "F")], status: statuses(["a": onlineOnly, "b": onlineOnly]))
    #expect(called.isEmpty)
    #expect(result.skipped.first?.reason == "Nothing downloaded here")
}

@Test func unreadableOnRecheckSkips() throws {
    let root = try Fixture.makeTree(["a": 1])
    let seq = Sequenced(first: ["a": uploaded], later: ["a": unreadable])
    let (result, called) = evict([root.appending(path: "a")], status: seq.status)
    #expect(called.isEmpty)
    #expect(result.skipped.count == 1)
}

// macOS reports no cloud keys at all (isUbiquitousItem nil, not false) for ordinary files.
@Test func plainFileIsNotCloud() throws {
    let root = try Fixture.makeTree(["a.txt": 5_000])
    guard case .notCloud(let bytes) = CloudStatusReader.status(of: root.appending(path: "a.txt")) else {
        Issue.record("expected notCloud"); return
    }
    #expect(bytes >= 4_096)
}

// Finder's .DS_Store files never upload; they must not block a folder.
@Test func finderFilesDoNotBlockFolders() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/.DS_Store": 1])
    let folder = try #require(try report(root, ["a": uploaded, ".DS_Store": pending]).folders.first)
    #expect(folder.blockingCount == 0)
}

// iCloud tracks a package (an .app, a Keynote file) as one item; files inside it carry no upload state.
@Test func packageCountsAsOneItem() throws {
    let root = try Fixture.makeTree(["F/App.app/Contents/Info.plist": 1, "F/App.app/Contents/PkgInfo": 1])
    let folder = try #require(try report(root, ["App.app": uploaded, "Info.plist": unknown, "PkgInfo": unknown]).folders.first { $0.url.lastPathComponent == "F" })
    #expect(folder.blockingCount == 0)
    #expect(folder.evictableCount == 1)
}

@Test func evictorTreatsPackageAsOneItem() throws {
    let root = try Fixture.makeTree(["App.app/Contents/Info.plist": 1])
    let (result, called) = evict([root.appending(path: "App.app")], status: statuses(["App.app": uploaded, "Info.plist": unknown]))
    #expect(called == ["App.app"])
    #expect(result.skipped.isEmpty)
}

@Test func packageStatusMeasuresContents() throws {
    let root = try Fixture.makeTree(["App.app/Contents/big.bin": 50_000])
    guard case .notCloud(let bytes) = CloudStatusReader.status(of: root.appending(path: "App.app")) else {
        Issue.record("expected notCloud"); return
    }
    #expect(bytes >= 50_000)
}

// A package whose contents can't all be read must not look evictable or local.
@Test func packageWithUnreadableContentsIsUnreadable() throws {
    let root = try Fixture.makeTree(["App.app/Contents/Locked/x.bin": 1_000])
    let locked = root.appending(path: "App.app/Contents/Locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    guard case .unreadable = CloudStatusReader.status(of: root.appending(path: "App.app")) else {
        Issue.record("expected unreadable"); return
    }
}

@Test func packageHiddenFolderIsChecked() throws {
    let root = try Fixture.makeTree(["App.app/.hidden/x.bin": 1_000])
    let pkg = root.appending(path: "App.app")
    // Every file inside a package is read, hidden folders included (a drive's own root skips them).
    #expect(CloudStorageScanner.enumerate(pkg, skipsTopLevelHidden: false).files.map(\.lastPathComponent) == ["x.bin"])
    #expect(CloudStorageScanner.enumerate(pkg, skipsTopLevelHidden: true).files.isEmpty)
    let hidden = pkg.appending(path: ".hidden")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
    guard case .unreadable = CloudStatusReader.status(of: pkg) else {
        Issue.record("expected unreadable"); return
    }
}

@Test func packageChildStatesCombineFailClosed() {
    let up = CloudFileStatus.downloaded(localBytes: 9, upload: .uploaded)
    let childUnknown = CloudStatusRead.cloud(.downloaded(localBytes: 1, upload: .unknown))
    func combine(_ own: CloudStatusRead, _ children: [CloudStatusRead], iCloud: Bool) -> CloudStatusRead {
        CloudStatusReader.combinePackage(own: own, children: children, packageBytes: 9, toleratesStatelessChildren: iCloud)
    }
    // iCloud tracks a package as one item: stateless children are expected.
    #expect(combine(.cloud(up), [childUnknown], iCloud: true) == .cloud(up))
    // Elsewhere, a child that isn't confirmed uploaded makes the package unknown.
    #expect(combine(.cloud(up), [childUnknown], iCloud: false) == .cloud(.downloaded(localBytes: 9, upload: .unknown)))
    // A local file inside a cloud package, or cloud files inside a "local" package, is not a clear answer.
    #expect(combine(.cloud(up), [.notCloud(localBytes: 1)], iCloud: true) == .cloud(.downloaded(localBytes: 9, upload: .unknown)))
    #expect(combine(.notCloud(localBytes: 9), [childUnknown], iCloud: true) == .cloud(.downloaded(localBytes: 9, upload: .unknown)))
    #expect(combine(.notCloud(localBytes: 9), [.notCloud(localBytes: 1)], iCloud: false) == .notCloud(localBytes: 9))
    // Pending or unreadable inside always wins.
    #expect(combine(.cloud(up), [.cloud(.downloaded(localBytes: 1, upload: .pending))], iCloud: true) == .cloud(.downloaded(localBytes: 9, upload: .pending)))
    if case .unreadable = combine(.cloud(up), [.unreadable(reason: "x")], iCloud: true) {} else { Issue.record("expected unreadable") }
}

@Test func packageContentsListLeafFilesOfNestedPackages() throws {
    let root = try Fixture.makeTree(["Outer.app/Contents/Inner.app/Contents/x.bin": 1, "Outer.app/Contents/y.bin": 1])
    let files = CloudStorageScanner.enumerate(root.appending(path: "Outer.app"), skipsTopLevelHidden: false, collapsesPackages: false)
    #expect(Set(files.files.map(\.lastPathComponent)) == ["x.bin", "y.bin"])
}

@Test func iCloudPathIsAnchoredToHome() {
    let home = URL(fileURLWithPath: "/Users/me")
    #expect(CloudStatusReader.isInICloudDrive(URL(fileURLWithPath: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/A.app"), home: home))
    #expect(!CloudStatusReader.isInICloudDrive(URL(fileURLWithPath: "/Users/me/Library/CloudStorage/GoogleDrive-x/My Drive/Library/Mobile Documents/A.app"), home: home))
}

@Test func onlineOnlyPackageWithLocalFileIsUnknown() {
    let r = CloudStatusReader.combinePackage(own: .cloud(.onlineOnly(logicalBytes: 5)), children: [.notCloud(localBytes: 1)],
                                             packageBytes: 9, toleratesStatelessChildren: true)
    #expect(r == .cloud(.downloaded(localBytes: 9, upload: .unknown)))
}

// Google Drive keeps real shared content in hidden folders such as .shortcut-targets-by-id.
@Test func datedFolderWithHiddenContentGetsNoTrashTarget() throws {
    let name = "GoogleDrive-me (01-03-2026 09:08)"
    let root = try Fixture.makeTree(["\(name)/a": 1, "\(name)/.shortcut-targets-by-id/s/f": 1])
    let local = CloudStatusRead.notCloud(localBytes: 1)
    let r = try report(root.appending(path: name), ["a": local, "f": local])
    #expect(r.possiblyOldTarget == nil)
}

@Test func evictorChecksHiddenFoldersToo() throws {
    let root = try Fixture.makeTree(["F/a": 1, "F/.git/p": 1])
    let (result, called) = evict([root.appending(path: "F")], status: statuses(["a": uploaded, "p": pending]))
    #expect(called.isEmpty)
    #expect(result.skipped.count == 1)
}
