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
