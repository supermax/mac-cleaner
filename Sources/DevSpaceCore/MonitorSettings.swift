import Foundation

/// User settings for background monitoring, stored as JSON in UserDefaults.
public struct MonitorSettings: Codable, Sendable, Equatable {
    public var thresholds = StorageThresholds()
    public var checkIntervalMinutes = 15
    public var dailyFullScan = true
    public var launchAtLogin = false
    public var projectRoots: [String] = []
    /// When false, checks still run and the menu bar still updates, but nothing is posted.
    public var notificationsEnabled = true

    public static let key = "monitorSettings"
    public static let stateKey = "monitorState"
    public static let intervalRange = 5...240

    public init() {}

    /// Missing keys keep their defaults, so adding a field never wipes saved settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MonitorSettings()
        thresholds = try c.decodeIfPresent(StorageThresholds.self, forKey: .thresholds) ?? d.thresholds
        checkIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .checkIntervalMinutes) ?? d.checkIntervalMinutes
        dailyFullScan = try c.decodeIfPresent(Bool.self, forKey: .dailyFullScan) ?? d.dailyFullScan
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        projectRoots = try c.decodeIfPresent([String].self, forKey: .projectRoots) ?? d.projectRoots
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled
    }

    /// Smallest recovery margin. With no margin, free space hovering at a threshold would notify every check.
    public static let minimumRecoveryMargin: Int64 = 1_000_000_000

    /// Settings that could break the alert rules are corrected.
    public func validated() -> MonitorSettings {
        var s = self
        s.checkIntervalMinutes = min(max(s.checkIntervalMinutes, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
        s.thresholds.recoveryMarginBytes = max(s.thresholds.recoveryMarginBytes, Self.minimumRecoveryMargin)
        if s.thresholds.urgentBytes >= s.thresholds.warningBytes { s.thresholds.urgentBytes = s.thresholds.warningBytes / 2 }
        return s
    }

    public static func load(from defaults: UserDefaults) -> MonitorSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(MonitorSettings.self, from: data) else { return MonitorSettings() }
        return settings.validated()
    }

    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    public static func loadState(from defaults: UserDefaults) -> MonitorState {
        guard let data = defaults.data(forKey: stateKey),
              let state = try? JSONDecoder().decode(MonitorState.self, from: data) else { return MonitorState() }
        return state
    }

    public static func saveState(_ state: MonitorState, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: stateKey) }
    }
}
