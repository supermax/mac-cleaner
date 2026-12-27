import Foundation
import Testing
@testable import DevSpaceCore

private let now = Date()
private func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

/// Makes a minimal .app bundle with the given bundle id.
private func makeApp(_ dir: URL, _ name: String, bundleID: String) throws -> URL {
    let app = dir.appending(path: "\(name).app")
    try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
    let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": name, "CFBundleExecutable": name]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
    try Data(count: 10).write(to: app.appending(path: "Contents/MacOS/\(name)"))
    return app
}

private func scanner(_ dir: URL, lastUsed: [String: Date], running: Set<String> = [],
                     isOnBootVolume: @escaping @Sendable (URL) -> Bool = { _ in true }) -> UnusedAppScanner {
    UnusedAppScanner(directories: [dir], now: now,
                     lastUsed: { url in lastUsed[url.deletingPathExtension().lastPathComponent] },
                     runningBundleIDs: running, isOnBootVolume: isOnBootVolume)
}

@Test func unusedAppFlaggedAfter90Days() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "OldTool", bundleID: "com.example.oldtool")
    let targets = scanner(dir, lastUsed: ["OldTool": daysAgo(120)]).scan()
    let t = try #require(targets.first)
    #expect(targets.count == 1)
    #expect(t.category == .apps)
    #expect(t.safety == .reviewRequired)
    #expect(t.defaultSelected == false)
    #expect(t.relatedBundleIDPrefixes == ["com.example.oldtool"])
    #expect(t.title == "OldTool")
    #expect(t.explanation.contains("does not remove its settings or data in ~/Library"))
}

@Test func recentAppIgnored() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "Fresh", bundleID: "com.example.fresh")
    #expect(scanner(dir, lastUsed: ["Fresh": daysAgo(10)]).scan().isEmpty)
}

@Test func unknownLastUsedIgnored() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "Mystery", bundleID: "com.example.mystery")
    #expect(scanner(dir, lastUsed: [:]).scan().isEmpty)
}

@Test func appleAppSkipped() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "Chess", bundleID: "com.apple.Chess")
    _ = try makeApp(dir, "Xcode", bundleID: "com.apple.dt.Xcode")
    let targets = scanner(dir, lastUsed: ["Chess": daysAgo(400), "Xcode": daysAgo(400)]).scan()
    #expect(targets.map(\.title) == ["Xcode"])
}

@Test func runningAppSkipped() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "Busy", bundleID: "com.example.busy")
    #expect(scanner(dir, lastUsed: ["Busy": daysAgo(400)], running: ["com.example.busy"]).scan().isEmpty)
}

// The app is measured once, by the scan; the size floor is applied to that measurement.
@Test func idleAppCarriesSizeFloor() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "Tiny", bundleID: "com.example.tiny")
    let app = try #require(scanner(dir, lastUsed: ["Tiny": daysAgo(400)]).scan().first)
    #expect(app.minimumBytes == 200_000_000)
}

@Test func appsSkipOtherVolumes() throws {
    let dir = try Fixture.makeTree(["Apps/": 0]).appending(path: "Apps")
    _ = try makeApp(dir, "OnExternal", bundleID: "com.example.ext")
    #expect(scanner(dir, lastUsed: ["OnExternal": daysAgo(400)], isOnBootVolume: { _ in false }).scan().isEmpty)
}
