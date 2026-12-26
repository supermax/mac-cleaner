import Foundation
import Testing
@testable import DevSpaceCore

private func target(_ category: CleanupCategory, prefixes: [String]? = nil, checks: [InUseCheck] = []) -> CleanupTarget {
    var t = CleanupTarget(id: UUID().uuidString, title: "t", explanation: "", relativePath: "x", category: category, defaultSelected: true, safety: .regenerable)
    if let prefixes { t.relatedBundleIDPrefixes = prefixes }
    t.inUseChecks = checks
    return t
}

@Test func matcherUsesBundlePrefix() {
    let w = RunningAppMatcher.warnings(for: [target(.ide)], running: [RunningApp(bundleID: "com.jetbrains.rider", name: "Rider")])
    #expect(w == ["JetBrains IDE"])
}

@Test func matcherIgnoresUnrelatedNames() {
    let w = RunningAppMatcher.warnings(for: [target(.browsers)], running: [RunningApp(bundleID: "com.example.chromecast-helper", name: "Chrome Cast Helper")])
    #expect(w == [])
}

@Test func matcherFiltersBySelection() {
    let running = [RunningApp(bundleID: "com.unity3d.UnityEditor5.x", name: "Unity"), RunningApp(bundleID: "com.apple.dt.Xcode", name: "Xcode")]
    #expect(RunningAppMatcher.warnings(for: [target(.xcode)], running: running) == ["Xcode"])
    #expect(RunningAppMatcher.warnings(for: [], running: running) == [])
}

@Test func targetPrefixOverrideWins() {
    let t = target(.downloads, prefixes: ["com.unity3d.UnityEditor"])
    let w = RunningAppMatcher.warnings(for: [t], running: [RunningApp(bundleID: "com.unity3d.UnityEditor5.x", name: "Unity 6")])
    #expect(w == ["Unity"])
}

@Test func unknownAppUsesRunningName() {
    let t = target(.downloads, prefixes: ["com.example.foo"])
    #expect(RunningAppMatcher.warnings(for: [t], running: [RunningApp(bundleID: "com.example.foo", name: "Foo")]) == ["Foo"])
    #expect(RunningAppMatcher.warnings(for: [t], running: [RunningApp(bundleID: "com.example.foo", name: nil)]) == ["com.example.foo"])
}

@Test func openUnityProjectWarns() {
    let t = target(.unity, checks: [.unityProjectOpen(projectRoot: "/Users/x/Git/Game")])
    let w = RunningAppMatcher.warnings(for: [t], running: [], fileExists: { $0 == "/Users/x/Git/Game/Temp/UnityLockfile" })
    #expect(w.contains("Unity project Game is open"))
}

@Test func defaultPrefixesComeFromCategory() {
    #expect(target(.xcode).relatedBundleIDPrefixes == RunningAppMatcher.prefixes(for: .xcode))
    #expect(RunningAppMatcher.prefixes(for: .xcode).contains("com.apple.dt.Xcode"))
}
