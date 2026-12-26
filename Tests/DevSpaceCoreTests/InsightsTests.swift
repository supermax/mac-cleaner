import Foundation
import Testing
@testable import DevSpaceCore

private let runtimesJSON = Data("""
{
  "AAA": { "identifier": "AAA", "version": "18.6", "platformIdentifier": "com.apple.platform.iphonesimulator",
           "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-6", "sizeBytes": 8838255185,
           "deletable": true, "state": "Ready", "lastUsedAt": "2026-08-04T21:05:13Z" },
  "BBB": { "identifier": "BBB", "version": "27.0", "platformIdentifier": "com.apple.platform.iphonesimulator",
           "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0", "sizeBytes": 8067000161,
           "deletable": true, "state": "Ready" },
  "CCC": { "identifier": "CCC", "version": "17.0", "platformIdentifier": "com.apple.platform.iphonesimulator",
           "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-17-0", "sizeBytes": 7000000000,
           "deletable": false, "state": "Ready" }
}
""".utf8)

private let unavailableJSON = Data("""
{ "devices": {
  "com.apple.CoreSimulator.SimRuntime.iOS-16-0": [
    { "name": "iPhone 14", "udid": "U1", "isAvailable": false, "availabilityError": "runtime profile not found" },
    { "name": "iPad Air", "udid": "U2", "isAvailable": false }
  ],
  "com.apple.CoreSimulator.SimRuntime.iOS-18-6": []
} }
""".utf8)

@Test func parsesSimctlRuntimeJSON() {
    let insights = InsightProvider.simulatorRuntimes(json: runtimesJSON)
    #expect(insights.count == 2) // the non-deletable runtime is left out
    let ios18 = insights.first { $0.title.contains("18.6") }
    #expect(ios18?.bytes == 8838255185)
    #expect(ios18?.command == "xcrun simctl runtime delete AAA")
    #expect(insights.first?.bytes == 8838255185) // largest first
}

@Test func runtimeInsightHasDryRunAndWarning() throws {
    let insight = try #require(InsightProvider.simulatorRuntimes(json: runtimesJSON).first)
    #expect(insight.previewCommand?.hasSuffix("--dry-run") == true)
    #expect(insight.warning?.contains("Permanently deletes") == true)
    #expect(insight.warning?.contains("shut down") == true)
}

@Test func unavailableInsightListsDevices() throws {
    let insight = try #require(InsightProvider.unavailableDevices(json: unavailableJSON))
    #expect(insight.detail.contains("iPhone 14"))
    #expect(insight.detail.contains("iPad Air"))
    #expect(insight.command == "xcrun simctl delete unavailable")
    #expect(insight.previewCommand == nil)
    #expect(insight.warning?.contains("including its installed apps, data and settings") == true)
}

@Test func noUnavailableDevicesNoInsight() {
    #expect(InsightProvider.unavailableDevices(json: Data(#"{"devices":{"x":[]}}"#.utf8)) == nil)
}

@Test func malformedJSONGivesEmpty() {
    #expect(InsightProvider.simulatorRuntimes(json: Data("not json".utf8)).isEmpty)
    #expect(InsightProvider.unavailableDevices(json: Data("[]".utf8)) == nil)
}

@Test func smallTrashNoInsight() {
    #expect(InsightProvider.trash(.bytes(500_000_000)) == nil)
    #expect(InsightProvider.trash(.unreadable) == nil)
    #expect(InsightProvider.trash(.bytes(2_000_000_000))?.bytes == 2_000_000_000)
}

@Test func scanServiceIncludesInsights() async {
    let insight = Insight(id: "x", title: "X", detail: "", bytes: 1, command: nil, previewCommand: nil, warning: nil)
    let result = await ScanService(baseTargets: { [] }, insights: { [insight] }).run()
    #expect(result.insights == [insight])
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// Without Xcode, xcrun would show the "install developer tools" prompt: run nothing.
@Test func noDeveloperToolsRunsNoCommand() async {
    let calls = Counter()
    let insights = await InsightProvider.collect(developerDirectory: { nil },
                                                 run: { _ in calls.increment(); return nil },
                                                 trash: { .bytes(0) })
    #expect(calls.value == 0)
    #expect(insights.isEmpty)
}

@Test func commandOutputReturned() async {
    let data = await InsightProvider.runProcess(executable: "/bin/echo", arguments: ["hi"], timeout: 5)
    #expect(data == Data("hi\n".utf8))
}

@Test func commandIgnoringTerminateIsKilled() async {
    let start = Date()
    let data = await InsightProvider.runProcess(executable: "/bin/sh", arguments: ["-c", "trap '' TERM; exec sleep 30"],
                                                timeout: 0.3, grace: 0.3)
    #expect(data == nil)
    #expect(Date().timeIntervalSince(start) < 20) // the command would run 30 s if not killed; loose for a busy test run
}

// PR #2: a command that can't start returns nil (and must not crash).
@Test func missingExecutableReturnsNil() async {
    #expect(await InsightProvider.runProcess(executable: "/nonexistent/tool", arguments: [], timeout: 2) == nil)
}
