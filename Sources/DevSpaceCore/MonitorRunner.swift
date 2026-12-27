import Foundation

public struct MonitorPostFailure: Error, Sendable, Equatable {
    public let reason: String
    public init(reason: String) { self.reason = reason }
}

public struct CheckOutcome: Sendable, Equatable {
    public var available: Int64?
    public var level: StoragePressure.Level?
    public var posted: StoragePressure.Level?
    public var failure: String?
}

/// Runs free-space checks one at a time: read → evaluate → post → record → save.
///
/// Actor methods can interleave at `await`, so the actor alone would let a timer check and a manual
/// check both post. Instead a running check is shared: later callers await the same task and get
/// the same outcome.
public actor MonitorRunner {
    private var state: MonitorState
    private let thresholds: @Sendable () -> StorageThresholds
    private let readAvailable: @Sendable () async -> Int64?
    private let post: @Sendable (StoragePressure.Level, Int64) async -> Result<Void, MonitorPostFailure>
    private let save: @Sendable (MonitorState) async -> Void
    private let isMuted: @Sendable () async -> Bool
    private let now: @Sendable () -> Date
    private var inFlight: Task<CheckOutcome, Never>?

    public init(
        state: MonitorState,
        thresholds: @escaping @Sendable () -> StorageThresholds,
        readAvailable: @escaping @Sendable () async -> Int64?,
        post: @escaping @Sendable (StoragePressure.Level, Int64) async -> Result<Void, MonitorPostFailure>,
        save: @escaping @Sendable (MonitorState) async -> Void,
        isMuted: @escaping @Sendable () async -> Bool = { false },
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.isMuted = isMuted
        self.state = state
        self.thresholds = thresholds
        self.readAvailable = readAvailable
        self.post = post
        self.save = save
        self.now = now
    }

    public var currentState: MonitorState { state }

    /// - Parameter ignoreBackoff: true for a manual "Check now": skips the 15-minute wait after a
    ///   failed post. Applies only when this call starts a check itself.
    public func check(ignoreBackoff: Bool) async -> CheckOutcome {
        if let inFlight { return await inFlight.value }
        let task = Task { await self.perform(ignoreBackoff: ignoreBackoff) }
        inFlight = task
        let outcome = await task.value
        inFlight = nil
        return outcome
    }

    private func perform(ignoreBackoff: Bool) async -> CheckOutcome {
        guard let available = await readAvailable() else { return CheckOutcome() }
        var input = state
        if ignoreBackoff { input.lastFailedAttempt = nil }
        let date = now()
        var (notify, next) = MonitorPolicy.evaluate(available: available, state: input, thresholds: thresholds(), now: date)
        if ignoreBackoff { next.lastFailedAttempt = state.lastFailedAttempt }
        var outcome = CheckOutcome(available: available, level: next.observedLevel)
        // Read the live setting right before posting: alerts turned off mid-check send nothing. A held-back
        // alert is neither delivered nor owed, while the level is still tracked so recovery is noticed.
        if notify != nil, await isMuted() {
            state = next
            await save(next)
            return outcome
        }
        if let notify {
            switch await post(notify, available) {
            case .success:
                next = MonitorPolicy.recordDelivered(notify, at: date, state: next)
                outcome.posted = notify
            case .failure(let failure):
                next = MonitorPolicy.recordFailed(level: notify, reason: failure.reason, at: date, state: next)
                outcome.failure = failure.reason
            }
        }
        state = next
        await save(next)
        return outcome
    }
}
