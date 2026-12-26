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
        var fresh = url
        fresh.removeAllCachedResourceValues() // a re-check must not see the values read at scan time
        let values: URLResourceValues
        do { values = try fresh.resourceValues(forKeys: keys) } catch {
            return .unreadable(reason: error.localizedDescription)
        }
        let isDataless = info.st_flags & datalessFlag != 0
        // A package (an .app, a Keynote file) is one cloud item: measure everything inside it.
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR
        let localBytes = isDirectory ? DiskScanner.measure(of: url).bytes
            : Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? Int(info.st_blocks) * 512)
        let logicalBytes = isDirectory ? localBytes : Int64(values.fileSize ?? Int(info.st_size))
        // A successful read with no cloud key at all is a confirmed local file: macOS leaves
        // isUbiquitousItem nil (not false) for ordinary files. Any cloud key present means cloud.
        if values.isUbiquitousItem != true, values.ubiquitousItemDownloadingStatus == nil, values.ubiquitousItemIsUploaded == nil,
           values.ubiquitousItemIsUploading == nil, !isDataless {
            return .notCloud(localBytes: localBytes)
        }
        return .cloud(classify(downloading: values.ubiquitousItemDownloadingStatus, isUploaded: values.ubiquitousItemIsUploaded,
                               isUploading: values.ubiquitousItemIsUploading, isDataless: isDataless,
                               logicalBytes: logicalBytes, localBytes: localBytes))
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
