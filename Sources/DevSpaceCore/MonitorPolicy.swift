import Foundation

/// What the monitor remembers between checks. Persisted by the app.
public struct MonitorState: Codable, Sendable, Equatable {
    /// The level after hysteresis. Updated by `MonitorPolicy.evaluate`.
    public var observedLevel: StoragePressure.Level = .normal
    /// Set only by `recordDelivered`, after a notification was actually posted.
    public var lastWarningNotification: Date?
    public var lastUrgentNotification: Date?
    /// A notification that is owed because posting it failed. Retried on its own schedule,
    /// ignoring the level's cooldown.
    public var pendingLevel: StoragePressure.Level?
    public var lastFailedAttempt: Date?
    public var lastFailureReason: String?

    public init() {}

    /// Missing keys keep their defaults, so adding a field never resets the monitor.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        observedLevel = try c.decodeIfPresent(StoragePressure.Level.self, forKey: .observedLevel) ?? .normal
        lastWarningNotification = try c.decodeIfPresent(Date.self, forKey: .lastWarningNotification)
        lastUrgentNotification = try c.decodeIfPresent(Date.self, forKey: .lastUrgentNotification)
        pendingLevel = try c.decodeIfPresent(StoragePressure.Level.self, forKey: .pendingLevel)
        lastFailedAttempt = try c.decodeIfPresent(Date.self, forKey: .lastFailedAttempt)
        lastFailureReason = try c.decodeIfPresent(String.self, forKey: .lastFailureReason)
    }
}

/// Decides when to notify about low storage. Pure: no clock, no I/O.
public enum MonitorPolicy {
    public static let warningRepeat: TimeInterval = 12 * 3600
    public static let urgentRepeat: TimeInterval = 2 * 3600
    /// Wait this long after a failed post before trying again.
    public static let failureRetry: TimeInterval = 15 * 60

    public static func evaluate(
        available: Int64,
        state: MonitorState,
        thresholds: StorageThresholds,
        now: Date
    ) -> (notify: StoragePressure.Level?, state: MonitorState) {
        var state = state
        let raw = thresholds.level(forAvailable: available)
        let previous = state.observedLevel
        // Improve only once free space is past the threshold by the recovery margin, so hovering doesn't flap.
        let level = raw >= previous
            ? raw
            : min(previous, thresholds.level(forAvailable: available - thresholds.recoveryMarginBytes))

        var notify: StoragePressure.Level?
        if level > previous {
            notify = level
        } else if level == previous, level != .normal {
            // An urgent alert also covers the warning level, so recovering from urgent to warning doesn't
            // send a warning right away; its cooldown runs from whichever alert came last.
            let last = level == .urgent
                ? state.lastUrgentNotification
                : [state.lastWarningNotification, state.lastUrgentNotification].compactMap { $0 }.max()
            let repeatAfter = level == .urgent ? urgentRepeat : warningRepeat
            if last.map({ now.timeIntervalSince($0) >= repeatAfter }) ?? true { notify = level }
        }
        // An improvement never notifies.

        if let pending = state.pendingLevel {
            if level < pending {
                state.pendingLevel = nil
            } else {
                notify = max(notify ?? pending, pending)
            }
        }
        if let held = notify, let failed = state.lastFailedAttempt, now.timeIntervalSince(failed) < failureRetry {
            // Held back by the failure back-off: keep it owed, so the retry sends the highest level.
            state.pendingLevel = max(state.pendingLevel ?? held, held)
            notify = nil
        }
        state.observedLevel = level
        return (notify, state)
    }

    /// Call after a notification was posted successfully. Starts that level's cooldown.
    public static func recordDelivered(_ level: StoragePressure.Level, at date: Date, state: MonitorState) -> MonitorState {
        var state = state
        switch level {
        case .urgent: state.lastUrgentNotification = date
        case .warning: state.lastWarningNotification = date
        case .normal: break
        }
        if let pending = state.pendingLevel, level >= pending { state.pendingLevel = nil }
        state.lastFailedAttempt = nil
        state.lastFailureReason = nil
        return state
    }

    /// Call after posting failed. Never consumes a cooldown; the notification stays owed.
    public static func recordFailed(level: StoragePressure.Level, reason: String, at date: Date, state: MonitorState) -> MonitorState {
        var state = state
        state.pendingLevel = max(state.pendingLevel ?? level, level)
        state.lastFailedAttempt = date
        state.lastFailureReason = reason
        return state
    }
}
