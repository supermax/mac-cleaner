import Foundation

public struct DiskMeasurement: Sendable {
    public let bytes: Int64
    public let lastModified: Date?
}

public enum DiskScanner {
    public static func measure(of url: URL) -> DiskMeasurement {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return DiskMeasurement(bytes: 0, lastModified: nil) }
        let lastModified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        guard let recursive = manager.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else {
            return DiskMeasurement(bytes: 0, lastModified: lastModified)
        }
        var total: Int64 = 0
        while let entry = recursive.nextObject() as? URL {
            let values = try? entry.resourceValues(forKeys: keys)
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0) }
        }
        return DiskMeasurement(bytes: total, lastModified: lastModified)
    }

    public static func storagePressure(thresholds: StorageThresholds = StorageThresholds()) -> StoragePressure? {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        guard let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]) else {
            return nil
        }
        let available = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
        guard available > 0, let total = values.volumeTotalCapacity, total > 0 else { return nil }
        return StoragePressure(availableBytes: available, totalBytes: Int64(total), thresholds: thresholds)
    }
}
