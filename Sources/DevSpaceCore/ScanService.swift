import Foundation

public struct ScanResult: Sendable {
    public var items: [ScannedTarget]
    public var pressure: StoragePressure?
    public var insights: [Insight]
    /// Measured once per scan and shared with the Trash insight. Nil when the scan doesn't measure it.
    public var trash: TrashSize? = nil
}

/// Assembles every cleanup target and measures it. Used by the window and by background scans.
public struct ScanService: Sendable {
    public let thresholds: StorageThresholds
    private let baseTargets: @Sendable () -> [CleanupTarget]
    private let extraSources: [@Sendable () -> [CleanupTarget]]
    private let isOnBootVolume: @Sendable (URL) -> Bool
    private let insights: @Sendable () async -> [Insight]
    private let trash: @Sendable () -> TrashSize?

    /// Most measurements running at once.
    static let concurrency = 4

    public init(
        thresholds: StorageThresholds = .init(),
        baseTargets: @escaping @Sendable () -> [CleanupTarget] = { CleanupTarget.defaults + CleanupTarget.temporaryBuildArtifacts() },
        extraSources: [@Sendable () -> [CleanupTarget]] = [],
        isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume,
        insights: @escaping @Sendable () async -> [Insight] = { [] },
        trash: @escaping @Sendable () -> TrashSize? = { nil }
    ) {
        self.isOnBootVolume = isOnBootVolume
        self.insights = insights
        self.trash = trash
        self.thresholds = thresholds
        self.baseTargets = baseTargets
        self.extraSources = extraSources
    }

    /// The full scan used by the window and the daily background scan: built-in locations plus discovery
    /// (project build output, unused apps, large old files). `runningBundleIDs` keeps open apps out of the list.
    /// `includeInsights` is false for the background scan, which only needs reclaimable bytes.
    public static func standard(settings: MonitorSettings, runningBundleIDs: Set<String> = [], includeInsights: Bool = true) -> ScanService {
        let configured = settings.projectRoots.isEmpty
            ? ProjectArtifactScanner.defaultRoots()
            : settings.projectRoots.map { URL(fileURLWithPath: $0) }
        // A refused root (the home folder, ~/Library, a system folder) is neither scanned nor excluded
        // from the large-file search.
        let roots = ProjectArtifactScanner(roots: configured).acceptedRoots
        return ScanService(
            thresholds: settings.thresholds,
            extraSources: [
                { ProjectArtifactScanner(roots: roots).scan() },
                { UnusedAppScanner(runningBundleIDs: runningBundleIDs).scan() },
                { LargeFileScanner(excluding: roots).scan() },
                // Dated cloud folders that hold no cloud files at all, offered for review (they are small).
                { CloudStorageScanner.discoverProviders().compactMap { CloudStorageScanner.possiblyOldTarget(for: $0) } },
            ],
            insights: { includeInsights ? await InsightProvider.collect(includesTrash: false) : [] },
            // The window shows the Trash size; the background scan doesn't need it.
            trash: { includeInsights ? DiskScanner.trashSize() : nil })
    }

    public func run() async -> ScanResult {
        async let insightList = insights()
        async let trashSize = Task.detached(priority: .utility) { [trash] in trash() }.value
        // Discovery sources walk different folders, so they run side by side; results keep source order.
        let sources = [baseTargets] + extraSources
        let found = await withTaskGroup(of: (Int, [CleanupTarget]).self) { group in
            for (index, source) in sources.enumerated() { group.addTask { (index, source()) } }
            var bySource: [Int: [CleanupTarget]] = [:]
            for await (index, targets) in group { bySource[index] = targets }
            return sources.indices.flatMap { bySource[$0] ?? [] }
        }
        let targets = TargetSet.merge(found.flatMap { $0.expanded() })
            // Final guard: nothing off the internal boot volume is ever offered.
            .filter { isOnBootVolume($0.url) }
        let measured = await withTaskGroup(of: ScannedTarget?.self) { group in
            var results: [ScannedTarget] = []
            var next = targets.makeIterator()
            func addNext() -> Bool {
                guard let target = next.next() else { return false }
                group.addTask { Self.measure(target) }
                return true
            }
            for _ in 0..<Self.concurrency { _ = addNext() }
            while let result = await group.next() {
                if let result { results.append(result) }
                _ = addNext()
            }
            return results
        }
        let items = measured.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
        let trashMeasured = await trashSize
        var insightsFound = await insightList
        if let trashMeasured, let insight = InsightProvider.trash(trashMeasured) { insightsFound.append(insight) }
        return ScanResult(items: items, pressure: DiskScanner.storagePressure(thresholds: thresholds), insights: insightsFound, trash: trashMeasured)
    }

    private static func measure(_ target: CleanupTarget) -> ScannedTarget? {
        let measurement = DiskScanner.measure(of: target.url)
        // Empty items are dropped, but an unreadable one is kept so the user sees it couldn't be checked.
        guard measurement.bytes > 0 || !measurement.isComplete else { return nil }
        // The floor applies only to a complete measurement: an unreadable item may be bigger than it looks.
        if let floor = target.minimumBytes, measurement.isComplete, measurement.bytes < floor { return nil }
        var target = target
        // A partly unreadable item may be newer or larger than it looks: never tick it for the user.
        if !measurement.isComplete { target.defaultSelected = false }
        if let cutoff = target.selectOnlyIfUnchangedSince, let changed = measurement.lastModified, changed > cutoff {
            target.defaultSelected = false
        }
        return ScannedTarget(target: target, measurement: measurement)
    }
}
