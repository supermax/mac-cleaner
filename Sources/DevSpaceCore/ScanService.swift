import Foundation

/// A report-only finding. Filled in by Task 13.
public struct Insight: Identifiable, Sendable, Equatable {
    public let id: String
}

public struct ScanResult: Sendable {
    public var items: [ScannedTarget]
    public var pressure: StoragePressure?
    public var insights: [Insight]
}

/// Assembles every cleanup target and measures it. Used by the window and by background scans.
public struct ScanService: Sendable {
    public let thresholds: StorageThresholds
    private let baseTargets: @Sendable () -> [CleanupTarget]
    private let extraSources: [@Sendable () -> [CleanupTarget]]

    public init(
        thresholds: StorageThresholds = .init(),
        baseTargets: @escaping @Sendable () -> [CleanupTarget] = { CleanupTarget.defaults + CleanupTarget.temporaryBuildArtifacts() },
        extraSources: [@Sendable () -> [CleanupTarget]] = []
    ) {
        self.thresholds = thresholds
        self.baseTargets = baseTargets
        self.extraSources = extraSources
    }

    public func run() async -> ScanResult {
        let targets = (baseTargets() + extraSources.flatMap { $0() }).flatMap { $0.expanded() }
        let items = targets.compactMap { target -> ScannedTarget? in
            let measurement = DiskScanner.measure(of: target.url)
            guard measurement.bytes > 0 else { return nil }
            var target = target
            // A partly unreadable item may be newer or larger than it looks: never tick it for the user.
            if !measurement.isComplete { target.defaultSelected = false }
            return ScannedTarget(target: target, bytes: measurement.bytes, lastModified: measurement.lastModified, isComplete: measurement.isComplete)
        }
        .sorted { $0.bytes > $1.bytes }
        return ScanResult(items: items, pressure: DiskScanner.storagePressure(thresholds: thresholds), insights: [])
    }
}
