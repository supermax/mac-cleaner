import Foundation
import Testing
@testable import DevSpaceCore

@Test func downloadedFileAppearsInScan() async throws {
    let root = try Fixture.makeTree(["a.dmg": 1_000_000])
    let target = CleanupTarget(id: "downloads", title: "Downloads", explanation: "x", relativePath: "", category: .downloads,
                               defaultSelected: false, safety: .reviewRequired, absolutePath: root.path, expansion: .children)
    let result = await ScanService(baseTargets: { [target] }).run()
    let item = try #require(result.items.first { $0.id == "downloads/a.dmg" })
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
