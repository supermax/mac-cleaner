import Foundation
import Testing
@testable import DevSpaceCore

@Test func existingFileSelected() throws {
    let root = try Fixture.makeTree(["a.txt": 10])
    let url = root.appending(path: "a.txt")
    #expect(FinderReveal.resolve(url) == .select(url))
}

@Test func existingDirectorySelected() throws {
    let root = try Fixture.makeTree(["dir/": 0])
    let url = root.appending(path: "dir")
    #expect(FinderReveal.resolve(url) == .select(url))
}

@Test func symlinkSelectsLinkNotTarget() throws {
    let root = try Fixture.makeTree(["real/": 0])
    let link = root.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "real"))
    #expect(FinderReveal.resolve(link) == .select(link))
}

@Test func brokenSymlinkStillSelected() throws {
    let root = try Fixture.makeTree(["dir/": 0])
    let link = root.appending(path: "dangling")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent-\(UUID().uuidString)")
    #expect(FinderReveal.resolve(link) == .select(link))
}

@Test func missingItemOpensParent() throws {
    let root = try Fixture.makeTree(["folder/gone.txt": 10])
    let gone = root.appending(path: "folder/gone.txt")
    try FileManager.default.removeItem(at: gone)
    #expect(FinderReveal.resolve(gone) == .openParent(gone.deletingLastPathComponent()))
}

@Test func missingItemAndParentIsMissing() {
    let url = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/child")
    #expect(FinderReveal.resolve(url) == .missing)
}
