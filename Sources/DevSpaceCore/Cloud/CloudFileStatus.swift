import Foundation

/// Whether a downloaded cloud file's latest version is safely in the cloud.
public enum UploadState: Sendable, Equatable {
    case uploaded, pending, unknown
}

public enum CloudFileStatus: Sendable, Equatable {
    /// Not stored on this Mac; only a placeholder is. `logicalBytes` is the file's full size.
    case onlineOnly(logicalBytes: Int64)
    /// Stored on this Mac, using `localBytes`.
    case downloaded(localBytes: Int64, upload: UploadState)

    /// Only a downloaded file confirmed uploaded may have its download removed.
    public var isEvictable: Bool {
        if case .downloaded(_, .uploaded) = self { return true }
        return false
    }
}

/// The result of reading one file's cloud status. There is no "don't know" that looks like an answer:
/// anything unclear is `.unreadable`, and nothing falls back to `.notCloud`.
public enum CloudStatusRead: Sendable, Equatable {
    /// Confirmed: the read succeeded and the file carries no cloud metadata.
    case notCloud(localBytes: Int64)
    case cloud(CloudFileStatus)
    case unreadable(reason: String)

    /// Bytes this file uses on this Mac, if known.
    public var localBytes: Int64? {
        switch self {
        case .notCloud(let bytes): bytes
        case .cloud(.downloaded(let bytes, _)): bytes
        case .cloud(.onlineOnly): 0
        case .unreadable: nil
        }
    }
}

/// One file inside a package: either its own status, or no cloud keys at all although it is a cloud item.
public enum PackageMember: Sendable, Equatable {
    case stateless
    case read(CloudStatusRead)
}

public enum CloudStatusReader {
    /// `SF_DATALESS`: the file's contents aren't on disk (macOS online-only placeholder).
    static let datalessFlag: UInt32 = 0x40000000

    private static let keys: Set<URLResourceKey> = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadedKey,
        .ubiquitousItemIsUploadingKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
    ]

    /// Reads metadata only; never opens or downloads the file.
    public static func status(of url: URL) -> CloudStatusRead {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .unreadable(reason: "Couldn't read file information") }
        // A package (an .app, a Keynote file) syncs as one item. Everything inside is read first and must be
        // fully readable; the package's own flags are read last, so the upload state used is the newest one.
        var packageBytes: Int64?
        var children: [PackageMember] = []
        if info.st_mode & S_IFMT == S_IFDIR {
            let measurement = DiskScanner.measure(of: url)
            guard measurement.isComplete else { return .unreadable(reason: "Couldn't read everything inside this package") }
            let listing = CloudStorageScanner.enumerate(url, skipsTopLevelHidden: false, collapsesPackages: false)
            guard listing.isComplete, listing.errors.isEmpty else { return .unreadable(reason: "Couldn't list everything inside this package") }
            // Nested packages (an .app inside an .app) carry their own cloud flags, which count too.
            children = listing.files.map(member) + listing.packages.map(directoryMember)
            packageBytes = measurement.bytes
            guard lstat(url.path, &info) == 0 else { return .unreadable(reason: "Couldn't read file information") }
        }
        var fresh = url
        fresh.removeAllCachedResourceValues() // a re-check must not see the values read at scan time
        let values: URLResourceValues
        do { values = try fresh.resourceValues(forKeys: keys) } catch {
            return .unreadable(reason: error.localizedDescription)
        }
        let isDataless = info.st_flags & datalessFlag != 0
        let localBytes = packageBytes ?? Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? Int(info.st_blocks) * 512)
        let logicalBytes = packageBytes ?? Int64(values.fileSize ?? Int(info.st_size))
        // A successful read with no cloud key at all is a confirmed local file: macOS leaves
        // isUbiquitousItem nil (not false) for ordinary files. Any cloud key present means cloud.
        let own: CloudStatusRead
        if values.isUbiquitousItem != true, values.ubiquitousItemDownloadingStatus == nil, values.ubiquitousItemIsUploaded == nil,
           values.ubiquitousItemIsUploading == nil, !isDataless {
            own = .notCloud(localBytes: localBytes)
        } else {
            own = .cloud(classify(downloading: values.ubiquitousItemDownloadingStatus, isUploaded: values.ubiquitousItemIsUploaded,
                                  isUploading: values.ubiquitousItemIsUploading, isDataless: isDataless,
                                  logicalBytes: logicalBytes, localBytes: localBytes))
        }
        guard let packageBytes else { return own }
        // Only iCloud Drive is known to track a package as one item with stateless files inside.
        return combinePackage(own: own, children: children, packageBytes: packageBytes, toleratesStatelessChildren: isInICloudDrive(url))
    }

    /// A file inside a package: `.stateless` when it is a cloud item with no other cloud key at all (how iCloud
    /// reports files inside a package it tracks as one item); otherwise its own status. A file with only one
    /// upload key stays `.read(.unknown)`, which always blocks.
    static func member(_ url: URL) -> PackageMember {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_flags & datalessFlag == 0,
           let values = try? fresh.resourceValues(forKeys: keys), values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == nil, values.ubiquitousItemIsUploaded == nil, values.ubiquitousItemIsUploading == nil {
            return .stateless
        }
        return .read(status(of: url))
    }

    /// A package inside a package: `.stateless` like a file, otherwise its own flags (`directoryStatus`).
    static func directoryMember(_ url: URL) -> PackageMember {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_flags & datalessFlag == 0,
           let values = try? fresh.resourceValues(forKeys: keys), values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == nil, values.ubiquitousItemIsUploaded == nil, values.ubiquitousItemIsUploading == nil {
            return .stateless
        }
        return .read(directoryStatus(of: url))
    }

    /// True when the file's metadata, cloud keys included, can be read right now.
    public static func metadataIsReadable(_ url: URL) -> Bool {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        var info = stat()
        return lstat(url.path, &info) == 0 && (try? fresh.resourceValues(forKeys: keys)) != nil
    }

    /// True only for items under this user's ~/Library/Mobile Documents, compared by resolved path components.
    public static func isInICloudDrive(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let base = TargetSet.canonicalComponents(home.appending(path: "Library/Mobile Documents").path)
        let mine = TargetSet.canonicalComponents(url.path)
        return mine.count > base.count && Array(mine.prefix(base.count)) == base
    }

    /// A package's status from its own status and every file inside it. Fails closed: anything inside that is
    /// unreadable or pending wins; a mix of local and cloud content, a file inside that isn't confirmed uploaded,
    /// or (outside iCloud) a stateless file inside makes the package `.unknown`.
    public static func combinePackage(own: CloudStatusRead, children: [PackageMember], packageBytes: Int64,
                                      toleratesStatelessChildren: Bool) -> CloudStatusRead {
        let unknown = CloudStatusRead.cloud(.downloaded(localBytes: packageBytes, upload: .unknown))
        let reads = children.compactMap { if case .read(let r) = $0 { r } else { nil } }
        let statelessCount = children.count - reads.count
        for read in reads {
            if case .unreadable(let why) = read { return .unreadable(reason: "Inside the package: \(why)") }
        }
        if reads.contains(where: { if case .cloud(.downloaded(_, .pending)) = $0 { true } else { false } }) {
            return .cloud(.downloaded(localBytes: packageBytes, upload: .pending))
        }
        let anyCloudChild = statelessCount > 0 || reads.contains { if case .cloud = $0 { true } else { false } }
        let anyLocalChild = reads.contains { if case .notCloud = $0 { true } else { false } }
        let anyDownloadedChild = reads.contains { if case .cloud(.downloaded) = $0 { true } else { false } }
        switch own {
        case .unreadable:
            return own
        case .notCloud:
            return anyCloudChild ? unknown : own
        case .cloud(.onlineOnly):
            // Anything stored locally inside contradicts "online-only".
            return anyLocalChild || anyDownloadedChild || statelessCount > 0 ? unknown : own
        case .cloud(.downloaded(_, .uploaded)):
            if anyLocalChild { return unknown }
            if statelessCount > 0, !toleratesStatelessChildren { return unknown }
            let allConfirmed = reads.allSatisfy {
                switch $0 {
                case .cloud(.downloaded(_, .uploaded)), .cloud(.onlineOnly): true
                default: false
                }
            }
            return allConfirmed ? own : unknown
        case .cloud(.downloaded(_, let upload)):
            return .cloud(.downloaded(localBytes: packageBytes, upload: upload))
        }
    }

    /// A folder's own cloud metadata, without measuring or listing it: `.notCloud` when it carries no cloud
    /// key at all, `.cloud` when it carries any, `.unreadable` when the read fails.
    public static func directoryStatus(of url: URL) -> CloudStatusRead {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .unreadable(reason: "Couldn't read folder information") }
        guard let values = try? fresh.resourceValues(forKeys: keys) else { return .unreadable(reason: "Couldn't read folder metadata") }
        let isDataless = info.st_flags & datalessFlag != 0
        if values.isUbiquitousItem != true, values.ubiquitousItemDownloadingStatus == nil, values.ubiquitousItemIsUploaded == nil,
           values.ubiquitousItemIsUploading == nil, !isDataless {
            return .notCloud(localBytes: 0)
        }
        return .cloud(classify(downloading: values.ubiquitousItemDownloadingStatus, isUploaded: values.ubiquitousItemIsUploaded,
                               isUploading: values.ubiquitousItemIsUploading, isDataless: isDataless, logicalBytes: 0, localBytes: 0))
    }

    /// The decision, separate from reading, so it can be tested without real cloud files.
    /// "Uploaded" needs both upload values present and saying so; anything missing is `.unknown` (fails closed).
    public static func classify(downloading: URLUbiquitousItemDownloadingStatus?, isUploaded: Bool?, isUploading: Bool?,
                                isDataless: Bool, logicalBytes: Int64, localBytes: Int64) -> CloudFileStatus {
        if isDataless || downloading == .notDownloaded { return .onlineOnly(logicalBytes: logicalBytes) }
        let upload: UploadState
        if isUploaded == false || isUploading == true { upload = .pending }
        else if isUploaded == true, isUploading == false { upload = .uploaded }
        else { upload = .unknown }
        return .downloaded(localBytes: localBytes, upload: upload)
    }
}
