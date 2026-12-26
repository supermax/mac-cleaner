import Foundation

public enum RevealResult: Equatable, Sendable {
    /// Select this item in Finder.
    case select(URL)
    /// The item is gone; open its parent folder instead.
    case openParent(URL)
    /// Neither the item nor its parent exists.
    case missing
}

/// Decides what Finder should show for an item. Never reads file contents.
public enum FinderReveal {
    public static func resolve(_ url: URL, fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> RevealResult {
        if exists(url, fileExists: fileExists) { return .select(url) }
        let parent = url.deletingLastPathComponent()
        if exists(parent, fileExists: fileExists) { return .openParent(parent) }
        return .missing
    }

    private static func exists(_ url: URL, fileExists: (String) -> Bool) -> Bool {
        // fileExists follows symlinks, so a broken link reports false; lstat-based attributes still see the link.
        fileExists(url.path) || (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }
}
