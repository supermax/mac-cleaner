import CoreServices
import Foundation

/// Finds large apps that haven't been opened for a long time. Never selected by default.
public struct UnusedAppScanner: Sendable {
    public let directories: [URL]
    public let minimumIdleDays: Int
    public let minimumBytes: Int64
    public let now: Date
    private let lastUsed: @Sendable (URL) -> Date?
    private let size: @Sendable (URL) -> Int64
    private let runningBundleIDs: Set<String>
    private let isOnBootVolume: @Sendable (URL) -> Bool

    public init(
        directories: [URL] = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")],
        minimumIdleDays: Int = 90,
        minimumBytes: Int64 = 200_000_000,
        now: Date = .now,
        lastUsed: @escaping @Sendable (URL) -> Date? = UnusedAppScanner.spotlightLastUsed,
        size: @escaping @Sendable (URL) -> Int64 = { DiskScanner.measure(of: $0).bytes },
        runningBundleIDs: Set<String> = [],
        isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume
    ) {
        self.directories = directories
        self.minimumIdleDays = minimumIdleDays
        self.minimumBytes = minimumBytes
        self.now = now
        self.lastUsed = lastUsed
        self.size = size
        self.runningBundleIDs = runningBundleIDs
        self.isOnBootVolume = isOnBootVolume
    }

    /// The "Last opened" date Spotlight keeps for an app.
    public static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    public func scan() -> [CleanupTarget] {
        let cutoff = now.addingTimeInterval(-Double(minimumIdleDays) * 86_400)
        return appBundles().compactMap { app -> CleanupTarget? in
            guard isOnBootVolume(app),
                  let bundleID = Bundle(url: app)?.bundleIdentifier,
                  !bundleID.hasPrefix("com.apple.") || bundleID == "com.apple.dt.Xcode",
                  !runningBundleIDs.contains(bundleID),
                  let used = lastUsed(app), used < cutoff,
                  size(app) >= minimumBytes else { return nil }
            var target = CleanupTarget(
                id: "app:\(app.path)",
                title: app.deletingPathExtension().lastPathComponent,
                explanation: "Not opened since \(used.formatted(date: .abbreviated, time: .omitted)). Moving it to Trash does not remove its settings or data in ~/Library.",
                relativePath: "",
                category: .apps,
                defaultSelected: false,
                safety: .reviewRequired,
                absolutePath: app.path)
            target.relatedBundleIDPrefixes = [bundleID]
            return target
        }
    }

    /// Apps directly in each directory, and one level down inside plain folders (e.g. /Applications/Utilities).
    private func appBundles() -> [URL] {
        let manager = FileManager.default
        var apps: [URL] = []
        for dir in directories {
            let children = (try? manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            for child in children {
                if child.pathExtension == "app" { apps.append(child); continue }
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let nested = (try? manager.contentsOfDirectory(at: child, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                apps += nested.filter { $0.pathExtension == "app" }
            }
        }
        return apps
    }
}
