import Foundation

public struct StorageThresholds: Sendable, Codable, Equatable {
    public var warningBytes: Int64 = 40_000_000_000
    public var urgentBytes: Int64 = 20_000_000_000
    public var recoveryMarginBytes: Int64 = 2_000_000_000

    public init() {}

    /// Missing keys keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StorageThresholds()
        warningBytes = try c.decodeIfPresent(Int64.self, forKey: .warningBytes) ?? d.warningBytes
        urgentBytes = try c.decodeIfPresent(Int64.self, forKey: .urgentBytes) ?? d.urgentBytes
        recoveryMarginBytes = try c.decodeIfPresent(Int64.self, forKey: .recoveryMarginBytes) ?? d.recoveryMarginBytes
    }

    public func level(forAvailable available: Int64) -> StoragePressure.Level {
        if available < urgentBytes { return .urgent }
        if available < warningBytes { return .warning }
        return .normal
    }
}

public struct StoragePressure: Sendable {
    public enum Level: Int, Comparable, Codable, Sendable {
        case normal, warning, urgent
        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let availableBytes: Int64
    public let totalBytes: Int64
    public let thresholds: StorageThresholds

    public init(availableBytes: Int64, totalBytes: Int64, thresholds: StorageThresholds = StorageThresholds()) {
        self.availableBytes = availableBytes
        self.totalBytes = totalBytes
        self.thresholds = thresholds
    }

    public var level: Level { thresholds.level(forAvailable: availableBytes) }

    /// Builds a pressure reading from raw volume values.
    /// Returns nil only when the total is missing or not positive, or when both available values are missing.
    /// Zero available is a valid reading and is urgent.
    public static func make(importantAvailable: Int64?, available: Int?, total: Int?, thresholds: StorageThresholds) -> StoragePressure? {
        guard let total, total > 0 else { return nil }
        guard let free = importantAvailable ?? available.map(Int64.init) else { return nil }
        return StoragePressure(availableBytes: max(0, free), totalBytes: Int64(total), thresholds: thresholds)
    }
}
