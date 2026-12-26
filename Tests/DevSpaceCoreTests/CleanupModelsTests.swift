import Foundation
import Testing
@testable import DevSpaceCore

private func folderTarget(_ url: URL, expansion: TargetExpansion) -> CleanupTarget {
    CleanupTarget(id: "downloads", title: "Downloads", explanation: "x", relativePath: "", category: .downloads,
                  defaultSelected: false, safety: .reviewRequired, absolutePath: url.path, expansion: expansion)
}

@Test func expandChildrenListsEachItem() throws {
    let root = try Fixture.makeTree(["a.dmg": 10, "b/": 0, ".DS_Store": 10])
    let children = folderTarget(root, expansion: .children).expanded()
    #expect(children.count == 2)
    #expect(Set(children.map(\.id)) == ["downloads/a.dmg", "downloads/b"])
    #expect(children.allSatisfy { !$0.defaultSelected && $0.safety == .reviewRequired && $0.category == .downloads })
    let a = try #require(children.first { $0.id == "downloads/a.dmg" })
    #expect(a.title == "Downloads · a.dmg")
    #expect(a.absolutePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == root.appending(path: "a.dmg").resolvingSymlinksInPath().path)
}

@Test func expandWholeReturnsSelf() throws {
    let root = try Fixture.makeTree(["a.dmg": 10])
    let whole = folderTarget(root, expansion: .whole).expanded()
    #expect(whole.map(\.id) == ["downloads"])
}

@Test func vmFoldersExpandChildren() {
    let ids: Set<String> = ["parallels-vms", "virtualbox-vms", "vmware-vms"]
    let found = CleanupTarget.defaults.filter { ids.contains($0.id) }
    #expect(found.count == 3)
    #expect(found.allSatisfy { $0.expansion == .children })
    #expect(CleanupTarget.defaults.filter { !ids.contains($0.id) }.allSatisfy { $0.expansion == .whole })
}

@Test func downloadsIsOneReportOnlyItem() throws {
    let downloads = try #require(CleanupTarget.defaults.first { $0.id == "downloads" })
    #expect(downloads.expansion == .whole)
    #expect(downloads.isReportOnly)
    #expect(downloads.defaultSelected == false)
    #expect(CleanupTarget.defaults.filter { $0.id != "downloads" }.allSatisfy { !$0.isReportOnly })
}
