import Foundation
import Testing
@testable import DevSpaceCore

private let GB: Int64 = 1_000_000_000

/// Holds callers until released.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private actor Recorder {
    var posts: [StoragePressure.Level] = []
    var reads = 0
    var saved: [MonitorState] = []
    func post(_ level: StoragePressure.Level) { posts.append(level) }
    func read() { reads += 1 }
    func save(_ state: MonitorState) { saved.append(state) }
}

private func makeRunner(recorder: Recorder, gate: Gate? = nil, result: Result<Void, MonitorPostFailure> = .success(()), available: Int64 = 38 * GB) -> MonitorRunner {
    MonitorRunner(
        state: MonitorState(),
        thresholds: { StorageThresholds() },
        readAvailable: { await recorder.read(); return available },
        post: { level, _ in
            await recorder.post(level)
            await gate?.wait()
            return result
        },
        save: { await recorder.save($0) },
        now: { Date(timeIntervalSince1970: 1_800_000_000) })
}

@Test func concurrentChecksPostOnce() async throws {
    let recorder = Recorder()
    let gate = Gate()
    let runner = makeRunner(recorder: recorder, gate: gate)
    async let first = runner.check(ignoreBackoff: false)
    // Wait until the first check is inside post, then start two more while it is held.
    while await recorder.posts.isEmpty { await Task.yield() }
    async let second = runner.check(ignoreBackoff: false)
    async let third = runner.check(ignoreBackoff: true)
    try await Task.sleep(for: .milliseconds(100))
    await gate.release()
    let outcomes = await [first, second, third]
    #expect(await recorder.posts == [.warning])
    #expect(outcomes[0] == outcomes[1] && outcomes[1] == outcomes[2])
    #expect(outcomes[0].posted == .warning)
    let saved = await recorder.saved
    #expect(saved.count == 1)
    #expect(saved.first?.lastWarningNotification != nil)
}

@Test func checkAfterInFlightFinishesRunsAgain() async {
    let recorder = Recorder()
    let runner = makeRunner(recorder: recorder)
    _ = await runner.check(ignoreBackoff: false)
    let second = await runner.check(ignoreBackoff: false)
    #expect(await recorder.reads == 2)
    #expect(second.posted == nil) // inside the warning cooldown
}

@Test func failedPostRecordsPending() async {
    let recorder = Recorder()
    let runner = makeRunner(recorder: recorder, result: .failure(MonitorPostFailure(reason: "denied")))
    let outcome = await runner.check(ignoreBackoff: false)
    #expect(outcome.failure == "denied")
    #expect(outcome.posted == nil)
    let saved = await recorder.saved.last
    #expect(saved?.pendingLevel == .warning)
    #expect(saved?.lastWarningNotification == nil)
}

@Test func checkNowIgnoresBackoffAfterFailure() async {
    let recorder = Recorder()
    let failing = makeRunner(recorder: recorder, result: .failure(MonitorPostFailure(reason: "denied")))
    _ = await failing.check(ignoreBackoff: false)
    // Same clock: a timer check is inside the 15-minute back-off, "Check now" is not.
    #expect(await failing.check(ignoreBackoff: false).failure == nil)
    #expect(await recorder.posts.count == 1)
    #expect(await failing.check(ignoreBackoff: true).failure == "denied")
    #expect(await recorder.posts.count == 2)
}

@Test func unreadableFreeSpaceDoesNothing() async {
    let recorder = Recorder()
    let runner = MonitorRunner(state: MonitorState(), thresholds: { StorageThresholds() }, readAvailable: { nil },
                               post: { level, _ in await recorder.post(level); return .success(()) },
                               save: { await recorder.save($0) })
    let outcome = await runner.check(ignoreBackoff: true)
    #expect(outcome.available == nil && outcome.level == nil && outcome.posted == nil)
    #expect(await recorder.posts.isEmpty)
}

// PR #2 round 2: with alerts turned off, checks still track the level (so recovery is seen) but never post,
// and a held-back alert is neither delivered nor owed.
@Test func mutedCheckTracksLevelWithoutPosting() async {
    let recorder = Recorder()
    let runner = MonitorRunner(
        state: MonitorState(),
        thresholds: { StorageThresholds() },
        readAvailable: { 15 * GB },
        post: { level, _ in await recorder.post(level); return .success(()) },
        save: { await recorder.save($0) },
        isMuted: { true },
        now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let outcome = await runner.check(ignoreBackoff: false)
    #expect(outcome.posted == nil)
    #expect(outcome.level == .urgent)
    #expect(await recorder.posts.isEmpty)
    let state = await runner.currentState
    #expect(state.observedLevel == .urgent)
    #expect(state.lastUrgentNotification == nil)
    #expect(state.pendingLevel == nil)
}
