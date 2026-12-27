import Foundation
import Testing
@testable import DevSpaceCore

@Test func childrenTargetListsEachItemInScan() async throws {
    let root = try Fixture.makeTree(["a.dmg": 1_000_000])
    let target = CleanupTarget(id: "vms", title: "VMs", explanation: "x", relativePath: "", category: .virtualMachines,
                               defaultSelected: false, safety: .reviewRequired, absolutePath: root.path, expansion: .children)
    let result = await ScanService(baseTargets: { [target] }).run()
    let item = try #require(result.items.first { $0.id == "vms/a.dmg" })
    #expect(item.bytes >= 1_000_000)
    #expect(!result.items.contains { $0.target.url.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path })
}

@Test func incompleteMeasurementIsNeverPreselected() async throws {
    let root = try Fixture.makeTree(["cache/ok.bin": 10_000, "cache/locked/x.bin": 10])
    let locked = root.appending(path: "cache/locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    let target = CleanupTarget(id: "cache", title: "Cache", explanation: "x", relativePath: "", category: .packages,
                               defaultSelected: true, safety: .regenerable, absolutePath: root.appending(path: "cache").path)
    let result = await ScanService(baseTargets: { [target] }).run()
    let item = try #require(result.items.first)
    #expect(item.isComplete == false)
    #expect(item.target.defaultSelected == false)
}

@Test func zeroByteItemsDroppedAndSortedBySize() async throws {
    let root = try Fixture.makeTree(["small/x": 10_000, "big/x": 100_000, "empty/": 0])
    let targets = ["small", "empty", "big"].map { n in
        CleanupTarget(id: n, title: n, explanation: "", relativePath: "", category: .packages, defaultSelected: true, safety: .regenerable, absolutePath: root.appending(path: n).path)
    }
    let result = await ScanService(baseTargets: { targets }).run()
    #expect(result.items.map(\.id) == ["big", "small"])
}

@Test func scanServiceDropsOtherVolumeTargets() async throws {
    let root = try Fixture.makeTree(["keep/x": 10_000])
    let keep = CleanupTarget(id: "keep", title: "k", explanation: "", relativePath: "", category: .packages, defaultSelected: true, safety: .regenerable, absolutePath: root.appending(path: "keep").path)
    let extOnVolume = CleanupTarget(id: "ext2", title: "e", explanation: "", relativePath: "", category: .packages, defaultSelected: true, safety: .regenerable, absolutePath: "/Volumes/Ext/x")
    let result = await ScanService(baseTargets: { [keep, extOnVolume] }, isOnBootVolume: { $0.path.hasPrefix("/Volumes/") == false }).run()
    #expect(result.items.map(\.id) == ["keep"])
    let none = await ScanService(baseTargets: { [keep] }, isOnBootVolume: { _ in false }).run()
    #expect(none.items.isEmpty)
}

@Test func volumeFilterAcceptsHomeAndRejectsMissing() {
    #expect(VolumeFilter.isOnBootVolume(FileManager.default.homeDirectoryForCurrentUser))
    #expect(VolumeFilter.isOnBootVolume(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == false)
}

@Test func downloadsMeasuredAsOneItem() async throws {
    let root = try Fixture.makeTree(["a.dmg": 1_000_000, "sub/b.zip": 500_000])
    var downloads = try #require(CleanupTarget.defaults.first { $0.id == "downloads" })
    downloads.absolutePath = root.path
    let target = downloads
    let result = await ScanService(baseTargets: { [target] }).run()
    #expect(result.items.map(\.id) == ["downloads"])
    #expect((result.items.first?.bytes ?? 0) >= 1_500_000)
    #expect(result.items.first?.target.isReportOnly == true)
}

@Test func unreadableFolderIsShownNotDropped() async throws {
    let root = try Fixture.makeTree(["cache/x.bin": 10])
    let cache = root.appending(path: "cache")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cache.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.path) }
    let target = CleanupTarget(id: "cache", title: "Cache", explanation: "", relativePath: "", category: .packages,
                               defaultSelected: true, safety: .regenerable, absolutePath: cache.path)
    let result = await ScanService(baseTargets: { [target] }).run()
    let item = try #require(result.items.first { $0.id == "cache" })
    #expect(item.isComplete == false)
    #expect(item.target.defaultSelected == false)
}

@Test func unlistableChildrenFolderIsShownAsOneUnreadableItem() async throws {
    let root = try Fixture.makeTree(["vms/a.pvm": 10])
    let vms = root.appending(path: "vms")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: vms.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: vms.path) }
    let target = CleanupTarget(id: "vms", title: "VMs", explanation: "", relativePath: "", category: .virtualMachines,
                               defaultSelected: false, safety: .reviewRequired, absolutePath: vms.path, expansion: .children)
    let result = await ScanService(baseTargets: { [target] }).run()
    let item = try #require(result.items.first { $0.id == "vms" })
    #expect(item.isComplete == false)
    #expect(item.target.isReportOnly)
}

@Test func missingFolderStillDropped() async {
    let target = CleanupTarget(id: "gone", title: "Gone", explanation: "", relativePath: "", category: .packages,
                               defaultSelected: true, safety: .regenerable, absolutePath: "/nonexistent-\(UUID().uuidString)")
    let result = await ScanService(baseTargets: { [target] }).run()
    #expect(result.items.isEmpty)
}

@Test func itemBelowSizeFloorDropped() async throws {
    let root = try Fixture.makeTree(["small/a.bin": 20_000, "big/b.bin": 200_000])
    func floored(_ name: String) -> CleanupTarget {
        var t = CleanupTarget(id: name, title: name, explanation: name, relativePath: "", category: .apps,
                              defaultSelected: false, safety: .reviewRequired, absolutePath: root.appending(path: name).path)
        t.minimumBytes = 100_000
        return t
    }
    let targets = [floored("small"), floored("big")]
    let result = await ScanService(baseTargets: { targets }, isOnBootVolume: { _ in true }).run()
    #expect(result.items.map(\.id) == ["big"])
}

// Each source waits for the other to start: run one after the other, the first would time out.
@Test func discoverySourcesRunConcurrently() async {
    let a = DispatchSemaphore(value: 0), b = DispatchSemaphore(value: 0)
    let met = Counter()
    let first: @Sendable () -> [CleanupTarget] = { a.signal(); if b.wait(timeout: .now() + 5) == .success { met.increment() }; return [] }
    let second: @Sendable () -> [CleanupTarget] = { b.signal(); if a.wait(timeout: .now() + 5) == .success { met.increment() }; return [] }
    _ = await ScanService(baseTargets: { [] }, extraSources: [first, second]).run()
    #expect(met.value == 2)
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// PR #2: the size floor applies only to complete measurements.
@Test func incompleteItemKeptDespiteSizeFloor() async throws {
    let root = try Fixture.makeTree(["app/locked/a.bin": 1_000])
    let locked = root.appending(path: "app/locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    var t = CleanupTarget(id: "app", title: "app", explanation: "", relativePath: "", category: .apps,
                          defaultSelected: false, safety: .reviewRequired, absolutePath: root.appending(path: "app").path)
    t.minimumBytes = 100_000_000
    let targets = [t]
    let result = await ScanService(baseTargets: { targets }, isOnBootVolume: { _ in true }).run()
    #expect(result.items.map(\.id) == ["app"])
}

@Test func trashMeasuredOnceAndShared() async {
    let calls = Counter()
    let service = ScanService(baseTargets: { [] }, trash: { calls.increment(); return .bytes(5_000_000_000) })
    let result = await service.run()
    #expect(calls.value == 1)
    #expect(result.trash == .bytes(5_000_000_000))
    #expect(result.insights.contains { $0.id == "trash" })
}

@Test func noTrashMeasurementMeansNoTrashInsight() async {
    let result = await ScanService(baseTargets: { [] }).run()
    #expect(result.trash == nil)
    #expect(!result.insights.contains { $0.id == "trash" })
}
