import Foundation

/// Keeps every discovery source on the internal boot volume.
public enum VolumeFilter {
    // Immutable after first use; the NSObject ids are only read.
    nonisolated(unsafe) private static let bootVolumeIDs: [NSObject] = ["/", "/System/Volumes/Data"].compactMap(volumeID(of:))

    private static func volumeID(of path: String) -> NSObject? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    /// True when `url` is on the boot volume (the sealed system volume or its Data volume).
    /// An unreadable volume id, or a missing path, counts as not on the boot volume.
    public static func isOnBootVolume(_ url: URL) -> Bool {
        guard let id = volumeID(of: url.path) else { return false }
        return bootVolumeIDs.contains { $0.isEqual(id) }
    }
}
