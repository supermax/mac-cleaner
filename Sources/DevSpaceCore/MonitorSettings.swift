import Foundation

/// User settings for background monitoring, stored as JSON in UserDefaults.
public struct MonitorSettings: Codable, Sendable, Equatable {
    public var thresholds = StorageThresholds()
    public var checkIntervalMinutes = 15
    public var dailyFullScan = true
    public var launchAtLogin = false
    public var projectRoots: [String] = []

    public static let key = "monitorSettings"
    public static let stateKey = "monitorState"
    public static let intervalRange = 5...240

    public init() {}

    public static func load(from defaults: UserDefaults) -> MonitorSettings {
        guard let data = defaults.data(forKey: key),
              var settings = try? JSONDecoder().decode(MonitorSettings.self, from: data) else { return MonitorSettings() }
        settings.checkIntervalMinutes = min(max(settings.checkIntervalMinutes, intervalRange.lowerBound), intervalRange.upperBound)
        return settings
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
