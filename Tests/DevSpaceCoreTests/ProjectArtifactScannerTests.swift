import Foundation
import Testing
@testable import DevSpaceCore

/// Sets every file and folder under `root` (and `root`) to `daysAgo`.
private func touchAll(_ root: URL, daysAgo: Int) throws {
    let all = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
    for url in all.reversed() { try Fixture.touch(url, daysAgo: daysAgo) }
    try Fixture.touch(root, daysAgo: daysAgo)
}

private func scan(_ root: URL, maxDepth: Int = 6, isOnBootVolume: @escaping @Sendable (URL) -> Bool = { _ in true }) -> [CleanupTarget] {
    ProjectArtifactScanner(roots: [root], maxDepth: maxDepth, isOnBootVolume: isOnBootVolume).allowingTemporaryRoots().scan()
}

extension ProjectArtifactScanner {
    /// Test fixtures live in the temporary folder, which real project roots may not.
    func allowingTemporaryRoots() -> Self { var s = self; s.allowsTemporaryRoots = true; return s }
}

private func named(_ targets: [CleanupTarget], _ suffix: String) -> CleanupTarget? {
    targets.first { $0.url.path.hasSuffix(suffix) }
}

@Test func findsUnityLibrary() throws {
    let root = try Fixture.makeTree(["Game/Assets/a.txt": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/x.bin": 10])
    let lib = try #require(named(scan(root), "/Game/Library"))
    #expect(lib.safety == .regenerable)
    #expect(lib.category == .projects)
    #expect(lib.title == "Game · Library")
    #expect(lib.id == "project:" + lib.url.path)
    #expect(lib.relatedBundleIDPrefixes.contains("com.unity3d.UnityEditor"))
    guard case .unityProjectOpen(let projectRoot)? = lib.inUseChecks.first, lib.inUseChecks.count == 1 else {
        Issue.record("expected one Unity check"); return
    }
    // The temp folder is reached through the /var → /private/var symlink; compare resolved paths.
    #expect(URL(fileURLWithPath: projectRoot).resolvingSymlinksInPath().path == root.appending(path: "Game").resolvingSymlinksInPath().path)
}

@Test func staleRegenerableSelected() throws {
    let root = try Fixture.makeTree(["Game/Assets/a.txt": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/x.bin": 10])
    try touchAll(root, daysAgo: 40)
    #expect(named(scan(root), "/Game/Library")?.defaultSelected == true)
}

@Test func recentProjectNotSelected() throws {
    let root = try Fixture.makeTree(["Game/Assets/a.txt": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/x.bin": 10])
    #expect(named(scan(root), "/Game/Library")?.defaultSelected == false)
}

@Test func recentLibraryKeepsProjectActive() async throws {
    let root = try Fixture.makeTree(["Game/Assets/a.txt": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/old.bin": 10_000])
    try touchAll(root, daysAgo: 40)
    try Data("new".utf8).write(to: root.appending(path: "Game/Library/new.bin"))
    let targets = scan(root)
    let result = await ScanService(baseTargets: { targets }).run()
    let lib = try #require(result.items.first { $0.target.url.path.hasSuffix("/Game/Library") })
    #expect(lib.target.defaultSelected == false)
}

@Test func unreadableStaleLibraryNotSelected() async throws {
    let root = try Fixture.makeTree(["Game/Assets/a.txt": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/x.bin": 10_000, "Game/Library/locked/y.bin": 10])
    try touchAll(root, daysAgo: 40)
    let locked = root.appending(path: "Game/Library/locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    let targets = scan(root)
    #expect(named(targets, "/Game/Library")?.defaultSelected == true)
    let result = await ScanService(baseTargets: { targets }).run()
    let lib = try #require(result.items.first { $0.target.url.path.hasSuffix("/Game/Library") })
    #expect(lib.target.defaultSelected == false)
}

@Test func unityBuildsNeverSelected() throws {
    let root = try Fixture.makeTree(["Game/Assets/a.txt": 1, "Game/ProjectSettings/p.txt": 1, "Game/Builds/app.ipa": 10])
    try touchAll(root, daysAgo: 400)
    let builds = try #require(named(scan(root), "/Game/Builds"))
    #expect(builds.safety == .reviewRequired)
    #expect(builds.defaultSelected == false)
}

@Test func genericBuildAndDistReviewRequired() throws {
    let root = try Fixture.makeTree([
        "web/package.json": 1, "web/dist/a.js": 1, "web/node_modules/x/i.js": 1,
        "android/build.gradle": 1, "android/build/out.apk": 1,
        "tool/Tool.csproj": 1, "tool/bin/Tool.dll": 1,
    ])
    try touchAll(root, daysAgo: 400)
    let targets = scan(root)
    for suffix in ["/web/dist", "/android/build", "/tool/bin"] {
        let t = try #require(named(targets, suffix), "missing \(suffix)")
        #expect(t.safety == .reviewRequired, "\(suffix)")
        #expect(t.defaultSelected == false, "\(suffix)")
    }
    #expect(named(targets, "/web/node_modules")?.safety == .regenerable)
}

@Test func nestedMonorepoProjectsFound() throws {
    let root = try Fixture.makeTree([
        "repo/package.json": 1, "repo/node_modules/a/i.js": 1,
        "repo/packages/web/package.json": 1, "repo/packages/web/node_modules/b/i.js": 1,
    ])
    let modules = scan(root).filter { $0.url.lastPathComponent == "node_modules" }
    #expect(modules.count == 2)
}

@Test func unityInsideNodeRepo() throws {
    let root = try Fixture.makeTree(["repo/package.json": 1, "repo/Game/Assets/a": 1, "repo/Game/ProjectSettings/p": 1, "repo/Game/Library/x": 1])
    #expect(named(scan(root), "/repo/Game/Library") != nil)
}

@Test func doesNotDescendIntoArtifacts() throws {
    let root = try Fixture.makeTree(["repo/package.json": 1, "repo/node_modules/pkg/package.json": 1, "repo/node_modules/pkg/node_modules/dep/i.js": 1])
    let targets = scan(root)
    #expect(targets.count == 1)
    #expect(named(targets, "/repo/node_modules") != nil)
}

@Test func symlinkLoopTerminates() throws {
    let root = try Fixture.makeTree(["repo/package.json": 1, "repo/node_modules/a": 1, "repo/sub/": 0])
    try FileManager.default.createSymbolicLink(at: root.appending(path: "repo/sub/loop"), withDestinationURL: root.appending(path: "repo"))
    #expect(scan(root).count == 1)
}

@Test func skipsOtherVolumes() throws {
    let root = try Fixture.makeTree(["ext/repo/package.json": 1, "ext/repo/node_modules/a": 1, "local/package.json": 1, "local/node_modules/a": 1])
    let targets = scan(root, isOnBootVolume: { !$0.path.contains("/ext") })
    #expect(targets.count == 1)
    #expect(named(targets, "/local/node_modules") != nil)
}

@Test func respectsMaxDepth() throws {
    let root = try Fixture.makeTree(["a/b/c/repo/package.json": 1, "a/b/c/repo/node_modules/x": 1])
    #expect(scan(root, maxDepth: 2).isEmpty)
    #expect(scan(root, maxDepth: 6).count == 1)
}

@Test func csprojInsideUnityIgnored() throws {
    let root = try Fixture.makeTree(["Game/Assets/a": 1, "Game/ProjectSettings/p": 1, "Game/Game.csproj": 1, "Game/obj/x": 1, "Game/bin/y": 1])
    let targets = scan(root)
    #expect(named(targets, "/Game/bin") == nil)
    #expect(named(targets, "/Game/obj")?.safety == .regenerable)
}

@Test func defaultRootsAreExistingDevFolders() {
    let roots = ProjectArtifactScanner.defaultRoots(home: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
    #expect(roots.isEmpty)
}

// A whole home folder, its parents, ~/Library and system folders are never project folders:
// app-managed node_modules there must not be offered as regenerable.
@Test func homeAndLibraryRootsYieldNothing() throws {
    let base = try Fixture.makeTree([
        "home/Library/Application Support/App/ext/package.json": 1,
        "home/Library/Application Support/App/ext/node_modules/m.js": 1,
        "home/Git/web/package.json": 1,
        "home/Git/web/node_modules/m.js": 1,
    ])
    let home = base.appending(path: "home")
    for root in [home, base, home.appending(path: "Library"), home.appending(path: "Library/Application Support")] {
        let found = ProjectArtifactScanner(roots: [root], home: home, isOnBootVolume: { _ in true }).allowingTemporaryRoots().scan()
        #expect(found.isEmpty, "root \(root.path) should be refused")
    }
    let ok = ProjectArtifactScanner(roots: [home.appending(path: "Git")], home: home, isOnBootVolume: { _ in true }).allowingTemporaryRoots().scan()
    #expect(ok.count == 1)
}

@Test func systemFoldersAreRefusedRoots() {
    let home = URL(fileURLWithPath: "/Users/someone")
    for path in ["/", "/opt/homebrew", "/Applications", "/System/Library", "/Library", "/usr/local", "/Users", "/Users/someone", "/Users/someone/Library/Caches"] {
        #expect(ProjectArtifactScanner.refusalReason(for: URL(fileURLWithPath: path), home: home) != nil, "\(path)")
    }
    #expect(ProjectArtifactScanner.refusalReason(for: URL(fileURLWithPath: "/Users/someone/Git"), home: home) == nil)
}

// PR #2: editing an existing source file doesn't touch its folder or .git; it still makes the project active.
@Test func sourceEditKeepsProjectActive() async throws {
    let root = try Fixture.makeTree(["Game/Assets/Scripts/a.cs": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/x.bin": 10])
    try touchAll(root, daysAgo: 40)
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: root.appending(path: "Game/Assets/Scripts/a.cs").path)
    let lib = try #require(named(scan(root), "/Game/Library"))
    let result = await ScanService(baseTargets: { [lib] }, isOnBootVolume: { _ in true }).run()
    #expect(result.items.first?.target.defaultSelected == false)
}

// When the project is too big to check for recent edits, its build output isn't ticked.
@Test func projectTooLargeToCheckIsNotSelected() throws {
    let root = try Fixture.makeTree(["Game/Assets/a": 1, "Game/Assets/b": 1, "Game/Assets/c": 1, "Game/ProjectSettings/p.txt": 1, "Game/Library/x.bin": 10])
    try touchAll(root, daysAgo: 40)
    let found = ProjectArtifactScanner(roots: [root], maxSourceEntries: 2, isOnBootVolume: { _ in true }).allowingTemporaryRoots().scan()
    #expect(named(found, "/Game/Library")?.defaultSelected == false)
}

@Test func caseSensitiveVolumeMatchesExactNames() throws {
    let root = try Fixture.makeTree(["Crate/Cargo.toml": 1, "Crate/Target/main.rs": 1])
    let exact = ProjectArtifactScanner(roots: [root], isCaseSensitive: { _ in true }, isOnBootVolume: { _ in true }).allowingTemporaryRoots().scan()
    #expect(named(exact, "/Crate/Target") == nil)
}

// PR #2: two project kinds claiming one folder keep both kinds' app checks.
@Test func twoKindsClaimingFolderMergeChecks() throws {
    let root = try Fixture.makeTree(["App/package.json": 1, "App/build.gradle": 1, "App/build/x": 1])
    let build = try #require(named(scan(root), "/App/build"))
    #expect(build.safety == .reviewRequired)
    #expect(build.relatedBundleIDPrefixes.contains("com.google.android.studio"))
    #expect(build.relatedBundleIDPrefixes.contains("com.microsoft.VSCode"))
}

// PR #2: the root is resolved, so a symlink into ~/Library or a different spelling is refused.
@Test func symlinkedOrRecasedLibraryRootRefused() throws {
    let base = try Fixture.makeTree(["home/Library/Application Support/x/": 0])
    let home = base.appending(path: "home")
    let link = base.appending(path: "Projects")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home.appending(path: "Library/Application Support"))
    #expect(ProjectArtifactScanner.refusalReason(for: link, home: home, allowsTemporary: true) != nil)
    #expect(ProjectArtifactScanner.refusalReason(for: home.appending(path: "library/Application Support"), home: home, allowsTemporary: true) != nil)
}

// PR #2 round 2: /var, /tmp and the temporary folders hold app-managed files, not projects.
@Test func temporaryAndVarRootsRefused() throws {
    let home = URL(fileURLWithPath: "/Users/someone")
    for path in ["/var", "/var/folders", "/private/var/folders", "/tmp", "/private/tmp", "/etc", NSTemporaryDirectory()] {
        #expect(ProjectArtifactScanner.refusalReason(for: URL(fileURLWithPath: path), home: home) != nil, "\(path)")
    }
    let base = try Fixture.makeTree(["x/": 0])
    let link = base.appending(path: "Projects")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: NSTemporaryDirectory()))
    #expect(ProjectArtifactScanner.refusalReason(for: link, home: home) != nil)
}

// Editing a file in a source folder that shares a build-output name (Rust's src/bin) keeps the project active.
@Test func sourceEditInBinFolderKeepsProjectActive() async throws {
    let root = try Fixture.makeTree(["Crate/Cargo.toml": 1, "Crate/src/bin/main.rs": 1, "Crate/target/x.bin": 10])
    try touchAll(root, daysAgo: 40)
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: root.appending(path: "Crate/src/bin/main.rs").path)
    let target = try #require(named(scan(root), "/Crate/target"))
    let result = await ScanService(baseTargets: { [target] }, isOnBootVolume: { _ in true }).run()
    #expect(result.items.first?.target.defaultSelected == false)
}

// A source folder that can't be read may hide recent edits: the output isn't ticked.
@Test func unreadableSourceFolderKeepsOutputUnticked() throws {
    let root = try Fixture.makeTree(["Crate/Cargo.toml": 1, "Crate/src/locked/a.rs": 1, "Crate/target/x.bin": 10])
    try touchAll(root, daysAgo: 40)
    let locked = root.appending(path: "Crate/src/locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    let target = try #require(named(scan(root), "/Crate/target"))
    #expect(target.defaultSelected == false)
    #expect(target.explanation.contains("Not ticked"))
}
