import Foundation
import Testing
@testable import DevSpaceCore

private func target(_ id: String, _ path: String, safety: CleanupSafety = .regenerable, selected: Bool = true,
                    prefixes: [String] = [], checks: [InUseCheck] = [], category: CleanupCategory = .packages) -> CleanupTarget {
    var t = CleanupTarget(id: id, title: id, explanation: id, relativePath: "", category: category, defaultSelected: selected, safety: safety, absolutePath: path)
    t.relatedBundleIDPrefixes = prefixes
    t.inUseChecks = checks
    return t
}

private func item(_ t: CleanupTarget, bytes: Int64 = 1, shared: [InodeKey: Int64] = [:], truncated: Bool = false) -> ScannedTarget {
    ScannedTarget(target: t, bytes: bytes, lastModified: nil, sharedInodes: shared, sharedInodesTruncated: truncated)
}

@Test func samePathMergedOnce() {
    let merged = TargetSet.merge([target("a", "/x/cache"), target("b", "/x/cache/"), target("c", "/x/other")])
    #expect(merged.map(\.id) == ["a", "c"])
}

@Test func mergedSafetyIsStricter() {
    let merged = TargetSet.merge([target("a", "/x/c", safety: .regenerable, selected: true), target("b", "/x/c", safety: .reviewRequired, selected: false)])
    #expect(merged.count == 1)
    #expect(merged[0].safety == .reviewRequired)
    #expect(merged[0].defaultSelected == false)
}

@Test func mergedUnityTargetKeepsInUseCheck() {
    let check = InUseCheck.unityProjectOpen(projectRoot: "/p/Game")
    let project = target("project:/p/Game/Library", "/p/Game/Library", prefixes: ["com.unity3d.UnityEditor"], checks: [check], category: .projects)
    let large = target("large", "/p/Game/Library", safety: .reviewRequired, selected: false, category: .largeFiles)
    let merged = TargetSet.merge([project, large])
    #expect(merged.count == 1)
    #expect(merged[0].inUseChecks == [check])
    #expect(merged[0].relatedBundleIDPrefixes == ["com.unity3d.UnityEditor"])
    #expect(merged[0].safety == .reviewRequired)
}

@Test func siblingPrefixIsNotAncestor() {
    let a = item(target("a", "/x/a")), ab = item(target("ab", "/x/ab"))
    #expect(TargetSet.ancestor(of: ab, in: [a, ab]) == nil)
}

@Test func effectiveDropsDescendants() {
    let d = item(target("d", "/d")), f = item(target("f", "/d/f.dmg"))
    #expect(TargetSet.effective([d, f]).map(\.id) == ["d"])
}

@Test func effectiveKeepsDescendantWhenAncestorUnselected() {
    let f = item(target("f", "/d/f.dmg"))
    #expect(TargetSet.effective([f]).map(\.id) == ["f"])
}

@Test func effectiveNeverIncludesReportOnly() {
    var downloads = target("downloads", "/u/Downloads")
    downloads.isReportOnly = true
    let file = item(target("f", "/u/Downloads/a.dmg"))
    #expect(TargetSet.effective([item(downloads), file]).map(\.id) == ["f"])
}

@Test func totalCountsOutermostOnly() {
    let d = item(target("d", "/d"), bytes: 10_000_000), f = item(target("f", "/d/f"), bytes: 4_000_000)
    #expect(TargetSet.totalBytes([d, f]) == 10_000_000)
}

@Test func hardLinkAcrossItemsCountedOnce() throws {
    let root = try Fixture.makeTree(["a/x.bin": 1_000_000, "b/": 0])
    try FileManager.default.linkItem(at: root.appending(path: "a/x.bin"), to: root.appending(path: "b/x.bin"))
    let a = ScannedTarget(target: target("a", root.appending(path: "a").path), measurement: DiskScanner.measure(of: root.appending(path: "a")))
    let b = ScannedTarget(target: target("b", root.appending(path: "b").path), measurement: DiskScanner.measure(of: root.appending(path: "b")))
    #expect(a.bytes >= 1_000_000 && b.bytes >= 1_000_000)
    #expect(TargetSet.totalBytes([a, b]) < 2_000_000 + 100_000)
    #expect(TargetSet.totalIsApproximate([a, b]) == false)
}

@Test func truncatedSharedInodesMarksTotalApproximate() {
    let a = item(target("a", "/a"), truncated: true)
    #expect(TargetSet.totalIsApproximate([a]))
}

@Test func coveredKeepsDescendantMetadata() {
    let pack = item(target("pack", "/Downloads/Pack", safety: .reviewRequired))
    let library = item(target("lib", "/Downloads/Pack/Game/Library", selected: false, prefixes: ["com.unity3d.UnityEditor"],
                              checks: [.unityProjectOpen(projectRoot: "/Downloads/Pack/Game")]))
    let other = item(target("other", "/elsewhere"))
    let covered = TargetSet.covered(selected: [pack], all: [pack, library, other])
    #expect(Set(covered.map(\.id)) == ["pack", "lib"])
    let warnings = RunningAppMatcher.warnings(for: covered.map(\.target), running: [RunningApp(bundleID: "com.unity3d.UnityEditor5.x", name: "Unity")], fileExists: { _ in false })
    #expect(warnings == ["Unity"])
    #expect(TargetSet.effective([pack]).map(\.id) == ["pack"])
}

@Test func coveredCountsReviewRequiredDescendants() {
    let pack = item(target("pack", "/D/Pack"))
    let a = item(target("a", "/D/Pack/a", safety: .reviewRequired, selected: false))
    let b = item(target("b", "/D/Pack/b", safety: .reviewRequired, selected: false))
    let covered = TargetSet.covered(selected: [pack], all: [pack, a, b])
    #expect(covered.filter { $0.target.safety == .reviewRequired }.count == 2)
}

@Test func selectedAncestorIsOutermost() {
    let d = item(target("d", "/d")), e = item(target("e", "/d/e")), f = item(target("f", "/d/e/f"))
    #expect(TargetSet.selectedAncestor(of: f, selected: [d, e])?.id == "d")
    #expect(TargetSet.selectedAncestor(of: d, selected: [d, e]) == nil)
}

@Test func probeFindsUnlistedOpenUnityProject() throws {
    let root = try Fixture.makeTree(["Pack/Game/Temp/UnityLockfile": 1, "Pack/Game/Assets/a.txt": 1])
    let result = InUseProbe.openUnityProjects(under: [root.appending(path: "Pack")], isOnBootVolume: { _ in true })
    #expect(result.openProjects == ["Unity project Game is open"])
    #expect(result.incomplete == [])
}

@Test func probeDepthLimitReportsIncomplete() throws {
    let root = try Fixture.makeTree(["Pack/a/b/c/d.txt": 1])
    let pack = root.appending(path: "Pack")
    let result = InUseProbe.openUnityProjects(under: [pack], maxDepth: 2, isOnBootVolume: { _ in true })
    #expect(result.incomplete == [pack])
}

@Test func probeEntryLimitReportsIncomplete() throws {
    var spec: [String: Int] = [:]
    for i in 0..<10 { spec["Pack/f\(i).txt"] = 1 }
    let root = try Fixture.makeTree(spec)
    let pack = root.appending(path: "Pack")
    #expect(InUseProbe.openUnityProjects(under: [pack], maxEntries: 3, isOnBootVolume: { _ in true }).incomplete == [pack])
}

@Test func probeReadErrorReportsIncomplete() throws {
    let root = try Fixture.makeTree(["Pack/locked/x.txt": 1, "Pack/ok.txt": 1])
    let pack = root.appending(path: "Pack"), locked = pack.appending(path: "locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    #expect(InUseProbe.openUnityProjects(under: [pack], isOnBootVolume: { _ in true }).incomplete == [pack])
}

@Test func probeOtherVolumeReportsIncomplete() throws {
    let root = try Fixture.makeTree(["Pack/mounted/x.txt": 1])
    let pack = root.appending(path: "Pack")
    let result = InUseProbe.openUnityProjects(under: [pack], isOnBootVolume: { $0.lastPathComponent != "mounted" })
    #expect(result.incomplete == [pack])
}

@Test func scanServiceMergesSamePath() async throws {
    let root = try Fixture.makeTree(["c/x.bin": 10_000])
    let path = root.appending(path: "c").path
    let t1 = target("one", path), t2 = target("two", path, safety: .reviewRequired)
    let result = await ScanService(baseTargets: { [t1] }, extraSources: [{ [t2] }]).run()
    #expect(result.items.map(\.id) == ["one"])
    #expect(result.items.first?.target.safety == .reviewRequired)
}

// The open-project probe looks only inside folders whose contents DevSpace doesn't know.
@Test func probeSkipsKnownCaches() {
    #expect(InUseProbe.shouldProbe(target("cache", "/a/DerivedData")) == false)
}

// PR #2: review-required project output (dist, Builds) can hold a whole Unity project, so it's probed;
// app bundles, Xcode archives and simulator data have known contents and aren't.
@Test func probePolicyByKnownContents() {
    #expect(InUseProbe.shouldProbe(target("builds", "/p/Game/Builds", safety: .reviewRequired, category: .projects)) == true)
    #expect(InUseProbe.shouldProbe(target("lib", "/p/Game/Library", category: .projects)) == false)
    #expect(InUseProbe.shouldProbe(target("app", "/Applications/Old.app", safety: .reviewRequired, category: .apps)) == false)
    #expect(InUseProbe.shouldProbe(target("arch", "/u/Archives", safety: .reviewRequired, category: .xcode)) == false)
    #expect(InUseProbe.shouldProbe(target("sim", "/u/CoreSimulator", safety: .reviewRequired, category: .simulators)) == false)
}

// PR #2: a folder at the depth limit that can't be listed isn't "empty".
@Test func probeUnlistableFolderAtDepthLimitReportsIncomplete() throws {
    let root = try Fixture.makeTree(["Pack/locked/x.txt": 1])
    let pack = root.appending(path: "Pack"), locked = pack.appending(path: "locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    #expect(InUseProbe.openUnityProjects(under: [pack], maxDepth: 1, isOnBootVolume: { _ in true }).incomplete == [pack])
}

@Test func probeChecksReviewRequiredFolders() {
    #expect(InUseProbe.shouldProbe(target("vm", "/u/Parallels/Win.pvm", safety: .reviewRequired, category: .virtualMachines)) == true)
}

// Built-in paths use fixed spelling; scanners use the names on disk. Both must compare equal.
@Test func caseDifferenceStillNested() throws {
    let root = try Fixture.makeTree(["Docs/VM/a.bin": 1])
    let outer = item(target("o", root.appending(path: "docs").path))
    let inner = item(target("i", root.appending(path: "Docs/VM").path))
    #expect(TargetSet.effective([outer, inner]).map(\.id) == ["o"])
}

@Test func pathThroughLinkedFolderStillNested() throws {
    let root = try Fixture.makeTree(["real/inner/sub/a.bin": 1])
    try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: root.appending(path: "real"))
    let outer = item(target("o", root.appending(path: "link/inner").path))
    let inner = item(target("i", root.appending(path: "real/inner/sub").path))
    #expect(TargetSet.effective([outer, inner]).map(\.id) == ["o"])
}

// Moving a symlink moves only the link, so a link is never treated as containing its target's contents.
@Test func symlinkItselfDoesNotContainTarget() throws {
    let root = try Fixture.makeTree(["real/sub/a.bin": 1])
    try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: root.appending(path: "real"))
    let link = item(target("l", root.appending(path: "link").path))
    let sub = item(target("s", root.appending(path: "real/sub").path))
    #expect(Set(TargetSet.effective([link, sub]).map(\.id)) == ["l", "s"])
}

@Test func planMovesOnlyOutermostSelected() {
    let outer = item(target("o", "/u/a"), bytes: 10)
    let inner = item(target("i", "/u/a/b"), bytes: 4)
    let plan = CleanupPlan.make(selected: [outer, inner], all: [outer, inner], running: [], probe: { _ in ProbeResult() })
    #expect(plan.items.map(\.id) == ["o"])
    #expect(plan.bytes == 10)
}

@Test func planProbesOnlyUnknownFolders() throws {
    let root = try Fixture.makeTree(["cache/x": 1, "vm/y": 1])
    let cache = item(target("cache", root.appending(path: "cache").path))
    let vm = item(target("vm", root.appending(path: "vm").path, safety: .reviewRequired, category: .virtualMachines))
    var probed: [String] = []
    let plan = CleanupPlan.make(selected: [cache, vm], all: [cache, vm], running: [], probe: { dirs in
        probed = dirs.map(\.lastPathComponent)
        return ProbeResult(openProjects: ["Unity project X is open"], incomplete: dirs)
    })
    #expect(probed == ["vm"])
    #expect(plan.uncheckedTitles == ["vm"])
    #expect(plan.warnings == ["Unity project X is open"])
    #expect(plan.needsMoveAnyway)
}

@Test func planCountsCoveredReviewRequired() {
    let outer = item(target("o", "/u/a"))
    let inner = item(target("i", "/u/a/b", safety: .reviewRequired, selected: false))
    let plan = CleanupPlan.make(selected: [outer], all: [outer, inner], running: [], probe: { _ in ProbeResult() })
    #expect(plan.reviewRequiredCount == 1)
    #expect(plan.needsMoveAnyway == false)
}
