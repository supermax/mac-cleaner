import Foundation
import Testing
@testable import DevSpaceCore

private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: UUID().uuidString)! }

@Test func settingsRoundTrip() {
    let defaults = freshDefaults()
    var settings = MonitorSettings()
    settings.thresholds.warningBytes = 60_000_000_000
    settings.checkIntervalMinutes = 30
    settings.dailyFullScan = false
    settings.launchAtLogin = true
    settings.projectRoots = ["/Users/x/Git"]
    settings.save(to: defaults)
    #expect(MonitorSettings.load(from: defaults) == settings)
}

@Test func settingsDefaultsWhenMissing() {
    let loaded = MonitorSettings.load(from: freshDefaults())
    #expect(loaded == MonitorSettings())
    #expect(loaded.checkIntervalMinutes == 15)
    #expect(loaded.dailyFullScan)
    #expect(loaded.launchAtLogin == false)
}

@Test func intervalClamped() {
    let defaults = freshDefaults()
    var settings = MonitorSettings()
    settings.checkIntervalMinutes = 1
    settings.save(to: defaults)
    #expect(MonitorSettings.load(from: defaults).checkIntervalMinutes == 5)
    settings.checkIntervalMinutes = 1000
    settings.save(to: defaults)
    #expect(MonitorSettings.load(from: defaults).checkIntervalMinutes == 240)
}

@Test func monitorStateRoundTrip() {
    let defaults = freshDefaults()
    var state = MonitorState()
    state.observedLevel = .urgent
    state.pendingLevel = .urgent
    state.lastWarningNotification = Date(timeIntervalSince1970: 1_800_000_000)
    MonitorSettings.saveState(state, to: defaults)
    #expect(MonitorSettings.loadState(from: defaults) == state)
    #expect(MonitorSettings.loadState(from: freshDefaults()) == MonitorState())
}

@Test func settingsWithMissingKeysKeepTheRest() throws {
    let defaults = freshDefaults()
    // Older or newer JSON may lack fields; the ones present must survive.
    let json = #"{"checkIntervalMinutes":30,"launchAtLogin":true}"#
    defaults.set(Data(json.utf8), forKey: MonitorSettings.key)
    let loaded = MonitorSettings.load(from: defaults)
    #expect(loaded.checkIntervalMinutes == 30)
    #expect(loaded.launchAtLogin)
    #expect(loaded.thresholds == StorageThresholds())
    #expect(loaded.dailyFullScan)
}

@Test func stateWithMissingKeysKeepsTheRest() throws {
    let defaults = freshDefaults()
    defaults.set(Data(#"{"observedLevel":2}"#.utf8), forKey: MonitorSettings.stateKey)
    #expect(MonitorSettings.loadState(from: defaults).observedLevel == .urgent)
}

@Test func recoveryMarginNeverBelowOneGB() {
    let defaults = freshDefaults()
    var settings = MonitorSettings()
    settings.thresholds.recoveryMarginBytes = 0
    settings.save(to: defaults)
    #expect(MonitorSettings.load(from: defaults).thresholds.recoveryMarginBytes == 1_000_000_000)
}

@Test func urgentStaysBelowWarning() {
    let defaults = freshDefaults()
    var settings = MonitorSettings()
    settings.thresholds.warningBytes = 30_000_000_000
    settings.thresholds.urgentBytes = 50_000_000_000
    settings.save(to: defaults)
    let loaded = MonitorSettings.load(from: defaults).thresholds
    #expect(loaded.urgentBytes < loaded.warningBytes)
    #expect(loaded.warningBytes == 30_000_000_000)
}

@Test func notificationsEnabledByDefaultAndPersisted() {
    let defaults = freshDefaults()
    #expect(MonitorSettings.load(from: defaults).notificationsEnabled)
    var settings = MonitorSettings()
    settings.notificationsEnabled = false
    settings.save(to: defaults)
    #expect(MonitorSettings.load(from: defaults).notificationsEnabled == false)
}
