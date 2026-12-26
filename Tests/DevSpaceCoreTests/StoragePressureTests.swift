import Testing
@testable import DevSpaceCore

private let GB: Int64 = 1_000_000_000

@Test func levelsUseDefaultThresholds() {
    let t = StorageThresholds()
    #expect(t.level(forAvailable: 19_900_000_000) == .urgent)
    #expect(t.level(forAvailable: 39_900_000_000) == .warning)
    #expect(t.level(forAvailable: 40 * GB) == .normal)
}

@Test func customThresholdsApply() {
    var t = StorageThresholds()
    t.warningBytes = 100 * GB
    t.urgentBytes = 50 * GB
    #expect(t.level(forAvailable: 60 * GB) == .warning)
}

@Test func levelsAreOrdered() {
    #expect(StoragePressure.Level.normal < .warning)
    #expect(StoragePressure.Level.warning < .urgent)
}
