import Foundation

public struct DiskMeasurement: Sendable {
    public let bytes: Int64
    /// The newest modification date of the item and everything inside it.
    public let lastModified: Date?
    /// False when part of the item couldn't be read, so `bytes` and `lastModified` may be off.
    public let isComplete: Bool

    public init(bytes: Int64, lastModified: Date?, isComplete: Bool = true) {
        self.bytes = bytes
        self.lastModified = lastModified
        self.isComplete = isComplete
    }
}

public enum DiskScanner {
    private final class ErrorFlag { var failed = false }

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
            return DiskMeasurement(bytes: Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0), lastModified: values.contentModificationDate)
        }

        var newest = attributes[.modificationDate] as? Date
        let flag = ErrorFlag()
        guard let recursive = manager.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in flag.failed = true; return true }
        ) else {
            return DiskMeasurement(bytes: 0, lastModified: newest, isComplete: false)
        }
        var total: Int64 = 0
        while let entry = recursive.nextObject() as? URL {
            guard let values = try? entry.resourceValues(forKeys: keys) else { flag.failed = true; continue }
            if let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true { newest = date }
            if values.isRegularFile == true { total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0) }
        }
        return DiskMeasurement(bytes: total, lastModified: newest, isComplete: !flag.failed)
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
