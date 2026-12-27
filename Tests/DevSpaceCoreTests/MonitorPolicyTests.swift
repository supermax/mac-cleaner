import Foundation
import Testing
@testable import DevSpaceCore

private let GB: Int64 = 1_000_000_000
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let thresholds = StorageThresholds()

/// Drives the policy like the app does: evaluate, then record delivery (or failure) when it says to notify.
private struct Driver {
    var state = MonitorState()
    var sent: [StoragePressure.Level] = []

    @discardableResult
    mutating func check(_ available: Int64, at minutes: Double, deliver: Bool = true) -> StoragePressure.Level? {
        let now = t0.addingTimeInterval(minutes * 60)
        let (notify, next) = MonitorPolicy.evaluate(available: available, state: state, thresholds: thresholds, now: now)
        state = next
        if let notify {
            if deliver {
                state = MonitorPolicy.recordDelivered(notify, at: now, state: state)
                sent.append(notify)
            } else {
                state = MonitorPolicy.recordFailed(level: notify, reason: "denied", at: now, state: state)
            }
        }
        return notify
    }
}

@Test func normalNeverNotifies() {
    var d = Driver()
    #expect(d.check(100 * GB, at: 0) == nil)
    #expect(d.check(41 * GB, at: 60 * 24) == nil)
}

@Test func firstWarningNotifies() {
    var d = Driver()
    #expect(d.check(38 * GB, at: 0) == .warning)
}

@Test func escalationNotifiesImmediately() {
    var d = Driver()
    d.check(38 * GB, at: 0)
    #expect(d.check(15 * GB, at: 1) == .urgent)
}

@Test func sameWarningWithin12hSilent() {
    var d = Driver()
    d.check(38 * GB, at: 0)
    #expect(d.check(38 * GB, at: 11 * 60) == nil)
}

@Test func sameWarningAfter12hRepeats() {
    var d = Driver()
    d.check(38 * GB, at: 0)
    #expect(d.check(38 * GB, at: 12 * 60) == .warning)
}

@Test func urgentRepeatsAfter2h() {
    var d = Driver()
    d.check(15 * GB, at: 0)
    #expect(d.check(15 * GB, at: 119) == nil)
    #expect(d.check(15 * GB, at: 120) == .urgent)
}

@Test func recoveryThenWarningNotifies() {
    var d = Driver()
    #expect(d.check(15 * GB, at: 0) == .urgent)
    #expect(d.check(45 * GB, at: 10) == nil)
    #expect(d.state.observedLevel == .normal)
    #expect(d.check(38 * GB, at: 20) == .warning)
}

@Test func urgentWarningUrgentNotifiesTwice() {
    var d = Driver()
    #expect(d.check(15 * GB, at: 0) == .urgent)
    #expect(d.check(25 * GB, at: 10) == nil)
    #expect(d.state.observedLevel == .warning)
    #expect(d.check(15 * GB, at: 20) == .urgent)
    #expect(d.sent == [.urgent, .urgent])
}

@Test func hoveringAtWarningDoesNotStorm() {
    var d = Driver()
    for i in 0..<24 { d.check(i % 2 == 0 ? 39_500_000_000 : 40_500_000_000, at: Double(i * 5)) }
    #expect(d.sent == [.warning])
}

@Test func hoveringAtUrgentDoesNotStorm() {
    var d = Driver()
    for i in 0..<24 { d.check(i % 2 == 0 ? 19_500_000_000 : 20_500_000_000, at: Double(i * 5)) }
    #expect(d.sent == [.urgent])
}

@Test func policyZeroAvailableIsUrgent() {
    var d = Driver()
    #expect(d.check(0, at: 0) == .urgent)
}

@Test func failedPostDoesNotConsumeCooldown() {
    var d = Driver()
    #expect(d.check(38 * GB, at: 0, deliver: false) == .warning)
    #expect(d.state.lastWarningNotification == nil)
    #expect(d.check(38 * GB, at: 16) == .warning)
}

@Test func failureBacksOff15Min() {
    var d = Driver()
    d.check(38 * GB, at: 0, deliver: false)
    #expect(d.check(38 * GB, at: 5, deliver: false) == nil)
    #expect(d.check(38 * GB, at: 16) == .warning)
}

@Test func escalationRecoveredAfterFailedPost() {
    var d = Driver()
    #expect(d.check(38 * GB, at: 0) == .warning)
    #expect(d.check(15 * GB, at: 10, deliver: false) == .urgent)
    #expect(d.check(15 * GB, at: 26) == .urgent)
}

@Test func deliveredStartsCooldown() {
    var d = Driver()
    d.check(38 * GB, at: 0)
    #expect(d.check(38 * GB, at: 60) == nil)
}

@Test func failedReescalationRetriesDespiteCooldown() {
    var d = Driver()
    #expect(d.check(15 * GB, at: 0) == .urgent)
    #expect(d.check(25 * GB, at: 10) == nil)
    #expect(d.check(15 * GB, at: 20, deliver: false) == .urgent)
    #expect(d.check(15 * GB, at: 36) == .urgent)
    #expect(d.check(15 * GB, at: 40) == nil)
}

@Test func pendingRetrySurvivesPersistence() throws {
    var d = Driver()
    d.check(15 * GB, at: 0, deliver: false)
    let decoded = try JSONDecoder().decode(MonitorState.self, from: JSONEncoder().encode(d.state))
    #expect(decoded.pendingLevel == .urgent)
    #expect(decoded == d.state)
}

@Test func pendingDroppedOnRecovery() {
    var d = Driver()
    d.check(15 * GB, at: 0, deliver: false)
    #expect(d.check(45 * GB, at: 16) == nil)
    #expect(d.state.pendingLevel == nil)
}

@Test func improvementNeverNotifies() {
    var d = Driver()
    #expect(d.check(15 * GB, at: 0) == .urgent)
    #expect(d.check(25 * GB, at: 1) == nil)
}

@Test func deliveryClearsFailureFields() {
    var d = Driver()
    d.check(38 * GB, at: 0, deliver: false)
    #expect(d.state.lastFailureReason == "denied")
    d.check(38 * GB, at: 16)
    #expect(d.state.lastFailedAttempt == nil)
    #expect(d.state.lastFailureReason == nil)
    #expect(d.state.pendingLevel == nil)
}

// PR #2: an escalation held back by the failure back-off must stay owed.
@Test func escalationDuringBackoffStaysPending() {
    var d = Driver()
    d.check(15 * GB, at: 0)                       // urgent, delivered
    d.check(30 * GB, at: 10)                      // recovers past margin -> warning
    d.check(30 * GB, at: 20)                      // same level, nothing
    var state = d.state
    state = MonitorPolicy.recordFailed(level: .warning, reason: "x", at: t0.addingTimeInterval(25 * 60), state: state)
    let (notify, next) = MonitorPolicy.evaluate(available: 15 * GB, state: state, thresholds: thresholds, now: t0.addingTimeInterval(30 * 60))
    #expect(notify == nil)                        // still inside the back-off
    #expect(next.pendingLevel == .urgent)
}

@Test func recentUrgentAlertCoversWarning() {
    var d = Driver()
    #expect(d.check(15 * GB, at: 0) == .urgent)
    #expect(d.check(30 * GB, at: 10) == nil)      // improves to warning, silent
    #expect(d.check(30 * GB, at: 20) == nil)      // the urgent alert 20 minutes ago covers the warning
    #expect(d.check(30 * GB, at: 12 * 60 + 1) == .warning) // the warning cooldown runs from the urgent alert
}
