import Foundation

/// A synced cloud folder: each folder in ~/Library/CloudStorage, plus iCloud Drive.
public struct CloudProvider: Sendable, Equatable {
    public var name: String
    public var root: URL
    /// The folder name ends in " (dd-MM-yyyy HH:mm)", which Google Drive adds when an older sign-in's
    /// folder is kept. That alone doesn't prove the folder is unused.
    public var hasDatedSuffix: Bool

    public init(name: String, root: URL, hasDatedSuffix: Bool) {
        self.name = name
        self.root = root
        self.hasDatedSuffix = hasDatedSuffix
    }

    public var displayName: String {
        switch name {
        case "GoogleDrive": "Google Drive"
        case "OneDrive": "OneDrive"
        default: name
        }
    }

    public static func hasDatedSuffix(_ folderName: String) -> Bool {
        folderName.range(of: #" \(\d{2}-\d{2}-\d{4} \d{2}:\d{2}\)$"#, options: .regularExpression) != nil
    }
}

public struct CloudEnumeration: Sendable {
    public var files: [URL]
    /// Folders or files that couldn't be listed.
    public var errors: [URL]
    /// False when the walk was cancelled before it finished.
    public var isComplete: Bool
    /// Packages found inside, when packages aren't listed as one item: their own cloud flags are checked too.
    public var packages: [URL] = []

    public init(files: [URL], errors: [URL], isComplete: Bool = true) {
        self.files = files
        self.errors = errors
        self.isComplete = isComplete
    }
}

public typealias CloudEnumerate = @Sendable (URL) -> CloudEnumeration

public struct CloudFolderSummary: Sendable {
    public var url: URL
    public var localBytes: Int64
    /// Files inside that stop "Remove download" for the folder: not confirmed uploaded, unreadable, or not listable.
    public var blockingCount: Int
    public var evictableCount: Int
}

public struct CloudFileEntry: Sendable {
    public var url: URL
    public var status: CloudStatusRead
}

public struct CloudProviderReport: Sendable {
    public var provider: CloudProvider
    public var localBytes: Int64 = 0
    public var localCount = 0
    public var evictableBytes: Int64 = 0
    public var onlineOnlyBytes: Int64 = 0
    public var onlineOnlyCount = 0
    public var pendingCount = 0
    public var unknownCount = 0
    public var notCloudBytes: Int64 = 0
    public var notCloudCount = 0
    public var unreadableCount = 0
    public var folders: [CloudFolderSummary] = []
    public var largestLocalFiles: [CloudFileEntry] = []
    /// False when the check was stopped before every file was read.
    public var isComplete = true
    /// Any file reported cloud metadata.
    public var sawCloudMetadata = false
    /// The drive's top level has a non-empty hidden folder. Google Drive keeps real shared content in some
    /// (.shortcut-targets-by-id, counted in the totals), so such a folder is never offered for Trash.
    public var hasHiddenContent = false

    /// A dated folder: possibly left from an earlier sign-in.
    public var isPossiblyOld: Bool { provider.hasDatedSuffix }

    /// Offered for Trash only for a dated folder with no cloud metadata anywhere in it (files and folders,
    /// hidden ones included) and everything in it read. See `CloudStorageScanner.possiblyOldTarget(for:)`.
    public var possiblyOldTarget: CleanupTarget?
}

/// Reports how much of each cloud drive is stored on this Mac. Reads metadata only, never file contents.
public struct CloudStorageScanner: Sendable {
    public let providers: [CloudProvider]
    private let status: @Sendable (URL) -> CloudStatusRead
    private let enumerate: CloudEnumerate
    private let directoryStatus: @Sendable (URL) -> CloudStatusRead

    /// The Trash target for a dated folder, or nil. Walks files and folders (hidden ones included) and stops at
    /// the first sign that the folder is still in use: any cloud metadata, any failed read, any listing error,
    /// or a non-empty hidden folder at the top (Google Drive keeps shared content there). Cheap for a real
    /// leftover, and quick to give up on a live drive.
    public static func possiblyOldTarget(
        for provider: CloudProvider,
        status: @escaping @Sendable (URL) -> CloudStatusRead = CloudStatusReader.status,
        directoryStatus: @escaping @Sendable (URL) -> CloudStatusRead = CloudStatusReader.directoryStatus
    ) -> CleanupTarget? {
        guard provider.hasDatedSuffix else { return nil }
        let manager = FileManager.default
        guard directoryStatus(provider.root) == .notCloud(localBytes: 0) else { return nil }
        let top = (try? manager.contentsOfDirectory(at: provider.root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let hiddenContent = top.contains { url in
            url.lastPathComponent.hasPrefix(".")
                && (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                && !((try? manager.contentsOfDirectory(atPath: url.path)) ?? ["unlistable"]).isEmpty
        }
        if hiddenContent { return nil }
        final class Failed: @unchecked Sendable { var value = false }
        let failed = Failed()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey]
        guard let walker = manager.enumerator(at: provider.root, includingPropertiesForKeys: keys, options: [],
                                              errorHandler: { _, _ in failed.value = true; return false }) else { return nil }
        while let url = walker.nextObject() as? URL {
            if failed.value { return nil }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true, values.isPackage != true {
                if directoryStatus(url) != .notCloud(localBytes: 0) { return nil }
                continue
            }
            if values.isPackage == true { walker.skipDescendants() }
            // Finder files are read too: any cloud metadata or failed read means the folder isn't proven unused.
            guard case .notCloud = status(url) else { return nil }
        }
        if failed.value { return nil }
        return makePossiblyOldTarget(provider)
    }

    static func makePossiblyOldTarget(_ provider: CloudProvider) -> CleanupTarget {
        let service = provider.displayName
        var target = CleanupTarget(
            id: "cloud-old:\(provider.root.path)",
            title: "Possibly old \(service) folder · \(provider.root.lastPathComponent)",
            explanation: "Looks like a folder left from an earlier \(service) sign-in, but DevSpace can't confirm \(service) no longer uses it. If it is still connected, moving it to Trash may remove these files from \(service) too. It may also hold files that never uploaded. Open it, and check \(service) › Settings, before moving it to Trash.",
            relativePath: "",
            category: .cloud,
            defaultSelected: false,
            safety: .reviewRequired,
            absolutePath: provider.root.path)
        // Name a running Google Drive in the confirmation.
        if provider.name == "GoogleDrive" { target.relatedBundleIDPrefixes.append("com.google.drivefs") }
        return target
    }

    public init(providers: [CloudProvider],
                status: @escaping @Sendable (URL) -> CloudStatusRead = CloudStatusReader.status,
                directoryStatus: @escaping @Sendable (URL) -> CloudStatusRead = CloudStatusReader.directoryStatus,
                enumerate: @escaping CloudEnumerate = CloudStorageScanner.defaultEnumerate) {
        self.providers = providers
        self.directoryStatus = directoryStatus
        self.status = status
        self.enumerate = enumerate
    }

    public static func discoverProviders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [CloudProvider] {
        var providers: [CloudProvider] = []
        let storage = home.appending(path: "Library/CloudStorage")
        let children = (try? FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: [.isDirectoryKey],
                                                                     options: [.skipsHiddenFiles])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let folder = child.lastPathComponent
            let name = folder.split(separator: "-", maxSplits: 1).first.map(String.init) ?? folder
            // Only Google Drive keeps an older sign-in's folder with a date added to its name.
            providers.append(CloudProvider(name: name, root: child, hasDatedSuffix: name == "GoogleDrive" && CloudProvider.hasDatedSuffix(folder)))
        }
        let iCloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: iCloud.path) {
            providers.append(CloudProvider(name: "iCloud Drive", root: iCloud, hasDatedSuffix: false))
        }
        return providers
    }

    /// Files providers never sync. Finder writes them everywhere, and they report "not uploaded" forever,
    /// so they would otherwise block every folder.
    static let ignoredNames: Set<String> = [".DS_Store", "Icon\r"]

    /// A drive's own scratch folders at its top level: left out of the report. Any other hidden folder there
    /// (Google Drive's .shortcut-targets-by-id holds real shared files) is counted like the rest.
    static let providerScratchNames: Set<String> = [".tmp", ".Trash", ".Trashes", ".Encrypted"]

    /// Walks `dir` without following symlinks or opening files. A package is listed as one item. A drive's own
    /// scratch folders at its top level are skipped. Stops early, marked incomplete, if the task is cancelled.
    public static let defaultEnumerate: CloudEnumerate = { dir in enumerate(dir, skipsTopLevelHidden: true) }
    /// Lists hidden folders too. Used before removing downloads, so a folder is refused as a whole.
    public static let fullEnumerate: CloudEnumerate = { dir in enumerate(dir, skipsTopLevelHidden: false) }

    /// `skipsTopLevelHidden` (a drive's scratch folders) is for a drive's root only; a package's contents are always read in full.
    /// `collapsesPackages` lists a package as one item; false lists every file inside nested packages too.
    public static func enumerate(_ dir: URL, skipsTopLevelHidden: Bool, collapsesPackages: Bool = true) -> CloudEnumeration {
        final class Errors: @unchecked Sendable { var urls: [URL] = [] }
        let errors = Errors()
        var files: [URL] = []
        var packages: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { url, _ in errors.urls.append(url); return true }) else {
            return CloudEnumeration(files: [], errors: [dir])
        }
        var complete = true
        var visited = 0
        while let url = walker.nextObject() as? URL {
            // Every entry counts, folders too, so a deep folder-only tree still stops promptly.
            visited += 1
            if visited % 500 == 0, Task.isCancelled { complete = false; break }
            let name = url.lastPathComponent
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { errors.urls.append(url); continue }
            if values.isDirectory == true {
                if skipsTopLevelHidden, walker.level == 1, providerScratchNames.contains(name) { walker.skipDescendants(); continue }
                // A package syncs as one item, and the files inside it carry no upload state of their own.
                if values.isPackage == true, values.isSymbolicLink != true {
                    if collapsesPackages {
                        walker.skipDescendants()
                        files.append(url)
                    } else {
                        packages.append(url)
                    }
                }
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            if ignoredNames.contains(name) {
                // A Finder file is left out only once its metadata reads: a failed read still blocks.
                if !CloudStatusReader.metadataIsReadable(url) { errors.urls.append(url) }
                continue
            }
            files.append(url)
        }
        var listing = CloudEnumeration(files: files, errors: errors.urls, isComplete: complete)
        listing.packages = packages
        return listing
    }

    public func scan() -> [CloudProviderReport] { providers.map(report) }

    private func report(for provider: CloudProvider) -> CloudProviderReport {
        var report = CloudProviderReport(provider: provider)
        let listing = enumerate(provider.root)
        report.isComplete = listing.isComplete
        let manager = FileManager.default
        let topLevel = (try? manager.contentsOfDirectory(at: provider.root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        report.hasHiddenContent = topLevel.contains { url in
            url.lastPathComponent.hasPrefix(".")
                && (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                && !((try? manager.contentsOfDirectory(atPath: url.path)) ?? ["unlistable"]).isEmpty
        }
        let rootParts = provider.root.standardizedFileURL.pathComponents

        struct FolderTally { var bytes: Int64 = 0; var blocking = 0; var evictable = 0 }
        var folders: [String: FolderTally] = [:]
        var folderURLs: [String: URL] = [:]
        /// The folders one and two levels below the root that contain `url`.
        func containing(_ url: URL) -> [String] {
            let parts = url.standardizedFileURL.pathComponents
            guard parts.count > rootParts.count, Array(parts.prefix(rootParts.count)) == rootParts else { return [] }
            let relative = Array(parts.dropFirst(rootParts.count))
            return (1...2).compactMap { depth -> String? in
                guard relative.count > depth else { return nil }
                let folder = provider.root.appending(path: relative.prefix(depth).joined(separator: "/"))
                folderURLs[folder.path] = folder
                return folder.path
            }
        }
        var entries: [CloudFileEntry] = []

        for (index, file) in listing.files.enumerated() {
            // Stop promptly when asked; the report is then marked partial.
            if index % 200 == 0, Task.isCancelled { report.isComplete = false; break }
            let read = status(file)
            let inFolders = containing(file)
            var bytes: Int64 = 0
            var blocks = false
            var evictable = false
            switch read {
            case .notCloud(let local):
                bytes = local
                report.notCloudBytes += local
                report.notCloudCount += 1
                report.localCount += 1
            case .cloud(.onlineOnly(let logical)):
                report.sawCloudMetadata = true
                report.onlineOnlyBytes += logical
                report.onlineOnlyCount += 1
            case .cloud(.downloaded(let local, let upload)):
                report.sawCloudMetadata = true
                bytes = local
                report.localCount += 1
                switch upload {
                case .uploaded: report.evictableBytes += local; evictable = true
                case .pending: report.pendingCount += 1; blocks = true
                case .unknown: report.unknownCount += 1; blocks = true
                }
            case .unreadable:
                report.unreadableCount += 1
                blocks = true
                var info = stat()
                if lstat(file.path, &info) == 0 {
                    bytes = Int64(info.st_blocks) * 512
                    report.localCount += 1
                }
            }
            report.localBytes += bytes
            if bytes > 0, read.localBytes != nil { entries.append(CloudFileEntry(url: file, status: read)) }
            for folder in inFolders {
                folders[folder, default: FolderTally()].bytes += bytes
                if blocks { folders[folder, default: FolderTally()].blocking += 1 }
                if evictable { folders[folder, default: FolderTally()].evictable += 1 }
            }
        }
        for error in listing.errors {
            report.unreadableCount += 1
            for folder in containing(error) { folders[folder, default: FolderTally()].blocking += 1 }
        }

        report.folders = folders
            .compactMap { path, tally in folderURLs[path].map { CloudFolderSummary(url: $0, localBytes: tally.bytes, blockingCount: tally.blocking, evictableCount: tally.evictable) } }
            .sorted { $0.localBytes != $1.localBytes ? $0.localBytes > $1.localBytes : $0.url.path < $1.url.path }
            .prefix(20).map { $0 }
        report.largestLocalFiles = entries
            .sorted { ($0.status.localBytes ?? 0) > ($1.status.localBytes ?? 0) }
            .prefix(50).map { $0 }
        if report.isPossiblyOld, report.isComplete, !report.sawCloudMetadata, !report.hasHiddenContent, report.unreadableCount == 0 {
            report.possiblyOldTarget = Self.possiblyOldTarget(for: provider, status: status, directoryStatus: directoryStatus)
        }
        return report
    }
}

public struct CloudEvictionResult: Sendable {
    public var evicted: [URL] = []
    public var alreadyOnlineOnly = 0
    public var notCloud = 0
    public var skipped: [(URL, reason: String)] = []
    public var failed: [(URL, any Error)] = []
}

/// Removes the downloaded copy of cloud files (they stay in the cloud). The only action in DevSpace that
/// isn't a move to Trash, so it fails closed: see AGENTS.md.
public enum CloudEvictor {
    public static func evict(
        _ urls: [URL],
        status: (URL) -> CloudStatusRead,
        enumerate: CloudEnumerate = CloudStorageScanner.fullEnumerate,
        evict: (URL) throws -> Void = FileManager.default.evictUbiquitousItem(at:)
    ) -> CloudEvictionResult {
        var result = CloudEvictionResult()
        for url in urls {
            // Without its type, a folder could be evicted as one file, bypassing the per-file checks: skip it.
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]) else {
                result.skipped.append((url, reason: "Couldn't read what kind of item this is"))
                continue
            }
            if values.isDirectory == true, values.isSymbolicLink != true, values.isPackage != true {
                evictFolder(url, status: status, enumerate: enumerate, evict: evict, into: &result)
            } else {
                evictFile(url, status: status, evict: evict, into: &result)
            }
        }
        return result
    }

    private static func evictFile(_ url: URL, status: (URL) -> CloudStatusRead, evict: (URL) throws -> Void,
                                  into result: inout CloudEvictionResult) {
        let first = status(url)
        guard case .cloud(let file) = first, file.isEvictable else {
            result.skipped.append((url, reason: reason(first)))
            return
        }
        if let stop = recheckAndEvict(url, status: status, evict: evict, into: &result) {
            result.skipped.append((url, reason: stop))
        }
    }

    private static func evictFolder(_ folder: URL, status: (URL) -> CloudStatusRead, enumerate: CloudEnumerate,
                                    evict: (URL) throws -> Void, into result: inout CloudEvictionResult) {
        let listing = enumerate(folder)
        guard listing.isComplete else {
            result.skipped.append((folder, reason: "The check was stopped before every file was read"))
            return
        }
        let files = listing.files.sorted { $0.path < $1.path }
        let reads = files.map { ($0, status($0)) }
        let unreadable = listing.errors.count + reads.filter { if case .unreadable = $0.1 { true } else { false } }.count
        if unreadable > 0 {
            result.skipped.append((folder, reason: "\(unreadable) item\(unreadable == 1 ? "" : "s") couldn't be read"))
            return
        }
        let notConfirmed = reads.filter { if case .cloud(.downloaded(_, let upload)) = $0.1 { upload != .uploaded } else { false } }.count
        if notConfirmed > 0 {
            result.skipped.append((folder, reason: "\(notConfirmed) file\(notConfirmed == 1 ? "" : "s") not confirmed uploaded"))
            return
        }
        let candidates = reads.filter { if case .cloud(let file) = $0.1 { file.isEvictable } else { false } }.map(\.0)
        guard !candidates.isEmpty else {
            result.skipped.append((folder, reason: "Nothing downloaded here"))
            return
        }
        result.alreadyOnlineOnly += reads.filter { if case .cloud(.onlineOnly) = $0.1 { true } else { false } }.count
        result.notCloud += reads.filter { if case .notCloud = $0.1 { true } else { false } }.count
        for (index, file) in candidates.enumerated() {
            if let stop = recheckAndEvict(file, status: status, evict: evict, into: &result) {
                let left = candidates.count - index
                result.skipped.append((folder, reason: "Stopped at \(file.lastPathComponent): \(stop). \(left) file\(left == 1 ? "" : "s") left downloaded."))
                return
            }
        }
    }

    /// Re-reads the status right before evicting. Returns why it stopped, or nil when the file is done.
    private static func recheckAndEvict(_ url: URL, status: (URL) -> CloudStatusRead, evict: (URL) throws -> Void,
                                        into result: inout CloudEvictionResult) -> String? {
        let now = status(url)
        switch now {
        case .cloud(.downloaded(_, .uploaded)):
            do {
                try evict(url)
                result.evicted.append(url)
            } catch {
                result.failed.append((url, error))
            }
            return nil
        case .cloud(.onlineOnly):
            // Something else already removed the download; the goal is met.
            result.alreadyOnlineOnly += 1
            return nil
        default:
            return reason(now)
        }
    }

    private static func reason(_ read: CloudStatusRead) -> String {
        switch read {
        case .cloud(.downloaded(_, .pending)): "Waiting to upload"
        case .cloud(.downloaded(_, .unknown)): "Upload state unknown — use Finder › Remove Download"
        case .cloud(.downloaded(_, .uploaded)): "Ready"
        case .cloud(.onlineOnly): "Already online-only"
        case .notCloud: "Not a cloud file"
        case .unreadable(let why): "Couldn't read its cloud status (\(why))"
        }
    }
}
