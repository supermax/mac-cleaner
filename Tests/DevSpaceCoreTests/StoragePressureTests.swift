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

@Test func zeroAvailableIsUrgent() {
    let p = StoragePressure.make(importantAvailable: 0, available: 0, total: Int(500 * GB), thresholds: StorageThresholds())
    #expect(p != nil)
    #expect(p?.level == .urgent)
}

@Test func missingMetadataIsNil() {
    #expect(StoragePressure.make(importantAvailable: nil, available: nil, total: Int(500 * GB), thresholds: StorageThresholds()) == nil)
    #expect(StoragePressure.make(importantAvailable: 5 * GB, available: nil, total: nil, thresholds: StorageThresholds()) == nil)
    #expect(StoragePressure.make(importantAvailable: 5 * GB, available: nil, total: 0, thresholds: StorageThresholds()) == nil)
}

@Test func fallsBackToPlainAvailable() {
    let p = StoragePressure.make(importantAvailable: nil, available: Int(5 * GB), total: Int(500 * GB), thresholds: StorageThresholds())
    #expect(p?.availableBytes == 5 * GB)
}
