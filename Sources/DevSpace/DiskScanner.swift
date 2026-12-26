import Foundation

struct DiskMeasurement: Sendable {
    let bytes: Int64
    let lastModified: Date?
}

struct StoragePressure: Sendable {
    enum Level: Sendable {
        case normal
        case warning
        case urgent
    }

    let availableBytes: Int64
    let totalBytes: Int64

    var level: Level {
        if availableBytes < 20_000_000_000 { return .urgent }
        if availableBytes < 40_000_000_000 { return .warning }
        return .normal
    }
}

enum DiskScanner {
    static func measure(of url: URL) -> DiskMeasurement {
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

    static func storagePressure() -> StoragePressure? {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        guard let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]) else {
            return nil
        }
        let available = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
        guard available > 0, let total = values.volumeTotalCapacity, total > 0 else { return nil }
        return StoragePressure(availableBytes: available, totalBytes: Int64(total))
    }
}
