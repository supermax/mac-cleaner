import Foundation

enum Fixture {
    /// Creates a unique temp directory with files of the given byte sizes.
    /// Keys are relative paths; a trailing `/` makes a directory.
    static func makeTree(_ spec: [String: Int]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "DevSpaceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, size) in spec.sorted(by: { $0.key < $1.key }) {
            let url = root.appending(path: path)
            if path.hasSuffix("/") {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Random bytes so APFS cannot compress or share blocks.
                var bytes = [UInt8](repeating: 0, count: size)
                for i in stride(from: 0, to: size, by: 1) { bytes[i] = UInt8.random(in: 0...255) }
                try Data(bytes).write(to: url)
            }
        }
        return root
    }

    /// Sets the modification date of `url`, and its access date too (pass `accessDaysAgo` to differ).
    static func touch(_ url: URL, daysAgo: Int, accessDaysAgo: Int? = nil) throws {
        let date = Date().addingTimeInterval(-Double(daysAgo) * 86_400)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        var values = URLResourceValues()
        values.contentAccessDate = Date().addingTimeInterval(-Double(accessDaysAgo ?? daysAgo) * 86_400)
        var mutable = url
        try mutable.setResourceValues(values)
    }
}
