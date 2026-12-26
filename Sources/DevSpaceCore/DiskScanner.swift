import Foundation

/// Identifies a file on disk independent of its path, so hard links can be counted once.
public struct InodeKey: Hashable, Sendable {
    public let device: Int32
    public let inode: UInt64

    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

public struct DiskMeasurement: Sendable {
    public let bytes: Int64
    /// The newest modification date of the item and everything inside it.
    public let lastModified: Date?
    /// False when part of the item couldn't be read, so `bytes` and `lastModified` may be off.
    public let isComplete: Bool
    /// Hard-linked files (`st_nlink > 1`) and their allocated sizes, for de-duplicating across items.
    public let sharedInodes: [InodeKey: Int64]
    public let sharedInodesTruncated: Bool

    public init(bytes: Int64, lastModified: Date?, isComplete: Bool = true,
                sharedInodes: [InodeKey: Int64] = [:], sharedInodesTruncated: Bool = false) {
        self.bytes = bytes
        self.lastModified = lastModified
        self.isComplete = isComplete
        self.sharedInodes = sharedInodes
        self.sharedInodesTruncated = sharedInodesTruncated
    }
}

public enum TrashSize: Sendable, Equatable {
    case bytes(Int64)
    /// The Trash couldn't be read (usually no Full Disk Access) or doesn't exist.
    case unreadable
}

public enum DiskScanner {
    private final class ErrorFlag { var failed = false }

    /// Most hard-linked files recorded per item before giving up and marking the item truncated.
    public static let sharedInodeLimit = 100_000

    private static func linkInfo(_ url: URL) -> (key: InodeKey, links: UInt16)? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return (InodeKey(device: info.st_dev, inode: info.st_ino), info.st_nlink)
    }

    public static func measure(of url: URL) -> DiskMeasurement {
        let manager = FileManager.default
        // attributesOfItem uses lstat, so a symlink root is seen as a link, not as its target.
        guard let attributes = try? manager.attributesOfItem(atPath: url.path) else {
            return DiskMeasurement(bytes: 0, lastModified: nil)
        }
        let type = attributes[.type] as? FileAttributeType
        if type == .typeSymbolicLink { return DiskMeasurement(bytes: 0, lastModified: nil) }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        if type == .typeRegular {
            guard let values = try? url.resourceValues(forKeys: keys) else {
                return DiskMeasurement(bytes: 0, lastModified: attributes[.modificationDate] as? Date, isComplete: false)
            }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            var shared: [InodeKey: Int64] = [:]
            if let link = linkInfo(url), link.links > 1 { shared[link.key] = size }
            return DiskMeasurement(bytes: size, lastModified: values.contentModificationDate, sharedInodes: shared)
        }

        var newest = attributes[.modificationDate] as? Date
        let flag = ErrorFlag()
        // Hidden files are included: caches such as ~/.npm keep most of their data in dot folders.
        guard let recursive = manager.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in flag.failed = true; return true }
        ) else {
            return DiskMeasurement(bytes: 0, lastModified: newest, isComplete: false)
        }
        var total: Int64 = 0
        var seen = Set<InodeKey>()
        var shared: [InodeKey: Int64] = [:]
        var truncated = false
        while let entry = recursive.nextObject() as? URL {
            guard let values = try? entry.resourceValues(forKeys: keys) else { flag.failed = true; continue }
            if let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true { newest = date }
            guard values.isRegularFile == true else { continue }
            // APFS clones share blocks but are separate files, so each clone is still counted in full.
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            if let link = linkInfo(entry), link.links > 1 {
                // A hard-linked file is counted once per item.
                guard seen.insert(link.key).inserted else { continue }
                if shared.count < sharedInodeLimit { shared[link.key] = size } else { truncated = true }
            }
            total += size
        }
        return DiskMeasurement(bytes: total, lastModified: newest, isComplete: !flag.failed,
                               sharedInodes: shared, sharedInodesTruncated: truncated)
    }

    /// The size of the user's Trash. Never throws.
    public static func trashSize(at url: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")) -> TrashSize {
        // Reading the folder's listing first separates "no permission" from "empty".
        guard (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil else { return .unreadable }
        let measurement = measure(of: url)
        // A partly unreadable Trash has no exact total.
        return measurement.isComplete ? .bytes(measurement.bytes) : .unreadable
    }

    public static func storagePressure(thresholds: StorageThresholds = StorageThresholds()) -> StoragePressure? {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        guard let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]) else {
            return nil
        }
        return StoragePressure.make(
            importantAvailable: values.volumeAvailableCapacityForImportantUsage,
            available: values.volumeAvailableCapacity,
            total: values.volumeTotalCapacity,
            thresholds: thresholds)
    }
}
