import Foundation

/// Finds large files nobody has opened or changed for a long time, plus installers left in Downloads.
/// Never selected by default.
public struct LargeFileScanner: Sendable {
    public static let installerExtensions: Set<String> = ["dmg", "pkg", "zip", "xip", "iso"]

    public let roots: [URL]
    public let downloads: URL
    public let excluding: [URL]
    public let minimumBytes: Int64
    public let minimumIdleDays: Int
    public let installerMinimumBytes: Int64
    public let now: Date
    private let isOnBootVolume: @Sendable (URL) -> Bool

    public init(
        roots: [URL] = ["Downloads", "Desktop", "Documents", "Movies"].map { FileManager.default.homeDirectoryForCurrentUser.appending(path: $0) },
        downloads: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads"),
        excluding: [URL] = [],
        minimumBytes: Int64 = 1_000_000_000,
        minimumIdleDays: Int = 90,
        installerMinimumBytes: Int64 = 100_000_000,
        now: Date = .now,
        isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume
    ) {
        self.roots = roots
        self.downloads = downloads
        self.excluding = excluding
        self.minimumBytes = minimumBytes
        self.minimumIdleDays = minimumIdleDays
        self.installerMinimumBytes = installerMinimumBytes
        self.now = now
        self.isOnBootVolume = isOnBootVolume
    }

    public func scan() -> [CleanupTarget] {
        let cutoff = now.addingTimeInterval(-Double(minimumIdleDays) * 86_400)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
                                      .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey]
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.pathComponents
        let excluded = excluding.map { $0.standardizedFileURL.pathComponents }
        let downloadsPath = downloads.standardizedFileURL.pathComponents
        var seen = Set<String>()
        var targets: [CleanupTarget] = []

        for root in roots where isOnBootVolume(root) {
            let rootComponents = root.standardizedFileURL.pathComponents
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else { continue }
            while let url = walker.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                let components = url.standardizedFileURL.pathComponents
                if values.isDirectory == true {
                    let name = url.lastPathComponent
                    let parent = Array(components.dropLast())
                    let skip = name == "CloudStorage" || name == "Mobile Documents"
                        || (name == "Library" && (parent == home || parent == rootComponents))
                        || values.isPackage == true
                        || excluded.contains { components.starts(with: $0) }
                        || !isOnBootVolume(url)
                    if skip { walker.skipDescendants() }
                    continue
                }
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                let isInstaller = components.starts(with: downloadsPath)
                    && Self.installerExtensions.contains(url.pathExtension.lowercased())
                    && size >= installerMinimumBytes
                let modified = values.contentModificationDate ?? .distantFuture
                let accessed = values.contentAccessDate ?? modified
                let isOldAndLarge = size >= minimumBytes && modified < cutoff && accessed < cutoff
                guard isInstaller || isOldAndLarge, seen.insert(url.path).inserted else { continue }
                let explanation = isInstaller
                    ? "An installer or archive in Downloads. Once the app is installed or the archive unpacked, you usually don't need it."
                    : "Not opened or changed since \(max(modified, accessed).formatted(date: .abbreviated, time: .omitted)). Check it is backed up or no longer needed."
                targets.append(CleanupTarget(
                    id: "large:\(url.path)",
                    title: url.lastPathComponent,
                    explanation: explanation,
                    relativePath: "",
                    category: .largeFiles,
                    defaultSelected: false,
                    safety: .reviewRequired,
                    absolutePath: url.path))
            }
        }
        return targets
    }
}
