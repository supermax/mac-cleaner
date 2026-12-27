import Foundation
import Testing
@testable import DevSpaceCore

@Test func measuresSingleFile() throws {
    let root = try Fixture.makeTree(["big.bin": 1_000_000])
    let m = DiskScanner.measure(of: root.appending(path: "big.bin"))
    #expect(m.bytes >= 1_000_000)
    #expect(m.lastModified != nil)
}

@Test func symlinkRootNotFollowed() throws {
    let root = try Fixture.makeTree(["real/big.bin": 1_000_000])
    let link = root.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "real"))
    #expect(DiskScanner.measure(of: link).bytes == 0)
}

@Test func lastModifiedUsesNewestDescendant() throws {
    let root = try Fixture.makeTree(["dir/sub/new.txt": 10])
    let dir = root.appending(path: "dir")
    try Fixture.touch(dir.appending(path: "sub"), daysAgo: 100)
    try Fixture.touch(dir, daysAgo: 100)
    let m = DiskScanner.measure(of: dir)
    let last = try #require(m.lastModified)
    #expect(abs(last.timeIntervalSinceNow) < 60)
}

@Test func unreadableSubfolderMarksIncomplete() throws {
    let root = try Fixture.makeTree(["dir/ok.txt": 10, "dir/locked/secret.txt": 10])
    let locked = root.appending(path: "dir/locked")
    #expect(DiskScanner.measure(of: root.appending(path: "dir")).isComplete)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    #expect(DiskScanner.measure(of: root.appending(path: "dir")).isComplete == false)
}

@Test func measureIncludesHiddenFiles() throws {
    let root = try Fixture.makeTree(["dir/.hidden/big.bin": 1_000_000])
    #expect(DiskScanner.measure(of: root.appending(path: "dir")).bytes >= 1_000_000)
}

@Test func measureCountsHardLinkOnce() throws {
    let root = try Fixture.makeTree(["dir/a.bin": 1_000_000])
    try FileManager.default.linkItem(at: root.appending(path: "dir/a.bin"), to: root.appending(path: "dir/b.bin"))
    let bytes = DiskScanner.measure(of: root.appending(path: "dir")).bytes
    #expect(bytes >= 1_000_000)
    #expect(bytes < 2_000_000)
}

@Test func measureRecordsSharedInodes() throws {
    let root = try Fixture.makeTree(["dir/a.bin": 1_000_000, "dir/solo.bin": 1_000])
    try FileManager.default.linkItem(at: root.appending(path: "dir/a.bin"), to: root.appending(path: "outside.bin"))
    let m = DiskScanner.measure(of: root.appending(path: "dir"))
    #expect(m.sharedInodes.count == 1)
    #expect((m.sharedInodes.values.first ?? 0) >= 1_000_000)
    #expect(m.sharedInodesTruncated == false)
}

@Test func trashSizeMeasuresFixture() throws {
    let root = try Fixture.makeTree(["Trash/a.bin": 1_000_000, "Trash/.hidden.bin": 10_000])
    guard case .bytes(let bytes) = DiskScanner.trashSize(at: root.appending(path: "Trash")) else {
        Issue.record("expected bytes"); return
    }
    #expect(bytes >= 1_010_000)
}

@Test func trashSizeUnreadableForMissingDir() {
    #expect(DiskScanner.trashSize(at: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == .unreadable)
}

@Test func trashSizeUnreadableWithoutPermission() throws {
    let root = try Fixture.makeTree(["Trash/a.bin": 10])
    let trash = root.appending(path: "Trash")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: trash.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash.path) }
    #expect(DiskScanner.trashSize(at: trash) == .unreadable)
}

// PR #2: a partly unreadable Trash isn't an exact total.
@Test func trashSizeUnreadableWhenPartlyLocked() throws {
    let root = try Fixture.makeTree(["Trash/a.bin": 1_000, "Trash/locked/b.bin": 1_000])
    let locked = root.appending(path: "Trash/locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    #expect(DiskScanner.trashSize(at: root.appending(path: "Trash")) == .unreadable)
}
