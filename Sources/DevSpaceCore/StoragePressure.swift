import Foundation

public struct StorageThresholds: Sendable, Codable, Equatable {
    public var warningBytes: Int64 = 40_000_000_000
    public var urgentBytes: Int64 = 20_000_000_000
    public var recoveryMarginBytes: Int64 = 2_000_000_000

    public init() {}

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
}
