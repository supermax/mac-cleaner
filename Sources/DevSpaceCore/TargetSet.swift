import Foundation

/// Overlap rules: one entry per path, outermost-only totals and Trash, and warnings from everything covered.
public enum TargetSet {
    /// A path in comparable form: the folders above the item are resolved through symlinks (so /var and
    /// /private/var, or a linked folder, compare equal), and names are case-folded on a case-insensitive
    /// volume. The item's own name is not resolved: moving a symlink moves only the link.
    public static func canonicalComponents(_ path: String) -> [String] {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.pathComponents.count > 1 else { return url.pathComponents }
        let parent = url.deletingLastPathComponent()
        var parentPath = parent.path
        if let real = realpath(parentPath, nil) {
            parentPath = String(cString: real)
            free(real)
        }
        var parts = URL(fileURLWithPath: parentPath).pathComponents + [url.lastPathComponent]
        let caseSensitive = (try? URL(fileURLWithPath: parentPath).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
        if !caseSensitive { parts = parts.map { $0.precomposedStringWithCanonicalMapping.lowercased() } }
        return parts
    }

    static func components(_ path: String) -> [String] { canonicalComponents(path) }

    static func components(_ item: ScannedTarget) -> [String] { item.pathKey }

    /// True when `inner` lies strictly inside `outer`, compared by path components (`/a/b` is not inside `/a/bc`).
    static func isInside(_ inner: [String], _ outer: [String]) -> Bool {
        inner.count > outer.count && Array(inner.prefix(outer.count)) == outer
    }

    /// Merges targets with the same path. Input order is source order: the first source's id, title and
    /// explanation win. Safety is the strictest, default selection only if every source agrees, and
    /// bundle-id prefixes and in-use checks are the union, so no source's check is dropped.
    public static func merge(_ targets: [CleanupTarget]) -> [CleanupTarget] {
        var order: [[String]] = []
        var byPath: [[String]: CleanupTarget] = [:]
        for target in targets {
            let key = components(target.url.path)
            guard var existing = byPath[key] else {
                byPath[key] = target
                order.append(key)
                continue
            }
            if target.safety == .reviewRequired { existing.safety = .reviewRequired }
            existing.defaultSelected = existing.defaultSelected && target.defaultSelected
            existing.isReportOnly = existing.isReportOnly || target.isReportOnly
            for prefix in target.relatedBundleIDPrefixes where !existing.relatedBundleIDPrefixes.contains(prefix) {
                existing.relatedBundleIDPrefixes.append(prefix)
            }
            for check in target.inUseChecks where !existing.inUseChecks.contains(check) {
                existing.inUseChecks.append(check)
            }
            if let cutoff = target.selectOnlyIfUnchangedSince {
                existing.selectOnlyIfUnchangedSince = min(existing.selectOnlyIfUnchangedSince ?? cutoff, cutoff)
            }
            // A size floor applies only if every source asked for one.
            existing.minimumBytes = target.minimumBytes.flatMap { new in existing.minimumBytes.map { min($0, new) } }
            if existing.safety == .reviewRequired { existing.defaultSelected = false }
            byPath[key] = existing
        }
        return order.compactMap { byPath[$0] }
    }

    /// The nearest listed item that contains `item`, if any.
    public static func ancestor(of item: ScannedTarget, in all: [ScannedTarget]) -> ScannedTarget? {
        let mine = components(item)
        return all
            .filter { isInside(mine, components($0)) }
            .max { components($0).count < components($1).count }
    }

    /// The outermost selected item that contains `item`, if any. Used for "Included in …".
    public static func selectedAncestor(of item: ScannedTarget, selected: [ScannedTarget]) -> ScannedTarget? {
        let mine = components(item)
        return selected
            .filter { !$0.target.isReportOnly && isInside(mine, components($0)) }
            .min { components($0).count < components($1).count }
    }

    /// What is actually moved to Trash: selected items without a selected ancestor. Report-only items never move.
    public static func effective(_ selected: [ScannedTarget]) -> [ScannedTarget] {
        let movable = selected.filter { !$0.target.isReportOnly }
        let paths = movable.map(components)
        return movable.filter { item in
            let mine = components(item)
            return !paths.contains { isInside(mine, $0) }
        }
    }

    /// What is warned about: every listed item that is selected or lies inside a selected item.
    public static func covered(selected: [ScannedTarget], all: [ScannedTarget]) -> [ScannedTarget] {
        let roots = effective(selected).map(components)
        let selectedIDs = Set(selected.filter { !$0.target.isReportOnly }.map(\.id))
        return all.filter { item in
            selectedIDs.contains(item.id) || roots.contains { isInside(components(item), $0) }
        }
    }

    /// Bytes of items with no listed ancestor among `items`, counting each hard-linked file once.
    public static func totalBytes(_ items: [ScannedTarget]) -> Int64 {
        let outermost = outermost(items)
        var total = outermost.reduce(0) { $0 + $1.bytes }
        var seen: [InodeKey: Int] = [:]
        for item in outermost {
            for (key, size) in item.sharedInodes {
                if seen[key, default: 0] > 0 { total -= size }
                seen[key, default: 0] += 1
            }
        }
        return max(0, total)
    }

    /// True when hard links couldn't all be tracked, so `totalBytes` may be over-counted.
    public static func totalIsApproximate(_ items: [ScannedTarget]) -> Bool {
        outermost(items).contains { $0.sharedInodesTruncated }
    }

    private static func outermost(_ items: [ScannedTarget]) -> [ScannedTarget] {
        let paths = items.map(components)
        return items.filter { item in
            let mine = components(item)
            return !paths.contains { isInside(mine, $0) }
        }
    }
}

public struct ProbeResult: Sendable, Equatable {
    public var openProjects: [String]
    /// Folders that couldn't be fully checked (depth or entry limit, read error, or another volume).
    public var incomplete: [URL]

    public init(openProjects: [String] = [], incomplete: [URL] = []) {
        self.openProjects = openProjects
        self.incomplete = incomplete
    }
}

/// Looks inside folders about to be moved for open Unity projects that no scanner listed.
public enum InUseProbe {
    private final class Flag { var failed = false }

    /// Categories whose review-required folders can hold anything, including a whole Unity project:
    /// generic project output (dist, build, Unity Builds), VM folders, Downloads and cloud folders.
    static let unknownContentCategories: Set<CleanupCategory> = [.projects, .virtualMachines, .downloads, .cloud]

    /// Whether to look inside `target` for open Unity projects before moving it. Only folders whose contents
    /// DevSpace doesn't know are probed. Regenerable caches, app bundles, Xcode archives, simulator data and
    /// other known stores are skipped, so a routine cleanup doesn't fill the dialog with "couldn't check" lines.
    public static func shouldProbe(_ target: CleanupTarget) -> Bool {
        target.safety == .reviewRequired && unknownContentCategories.contains(target.category)
    }

    public static func openUnityProjects(
        under dirs: [URL],
        maxDepth: Int = 4,
        maxEntries: Int = 5_000,
        isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume
    ) -> ProbeResult {
        var result = ProbeResult()
        var open = Set<String>()
        let manager = FileManager.default
        for dir in dirs {
            let flag = Flag()
            var incomplete = false
            // The folder itself may be a Unity project.
            if manager.fileExists(atPath: dir.appending(path: "Temp/UnityLockfile").path) {
                open.insert("Unity project \(dir.lastPathComponent) is open")
            }
            guard let walker = manager.enumerator(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [],
                errorHandler: { _, _ in flag.failed = true; return true }
            ) else {
                result.incomplete.append(dir)
                continue
            }
            var entries = 0
            while let entry = walker.nextObject() as? URL {
                entries += 1
                if entries > maxEntries { incomplete = true; break }
                guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                    incomplete = true // couldn't tell what it is, so it may hide a project
                    continue
                }
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                if !isOnBootVolume(entry) {
                    walker.skipDescendants()
                    incomplete = true
                    continue
                }
                if entry.lastPathComponent == "Temp",
                   manager.fileExists(atPath: entry.appending(path: "UnityLockfile").path) {
                    open.insert("Unity project \(entry.deletingLastPathComponent().lastPathComponent) is open")
                }
                if walker.level >= maxDepth {
                    walker.skipDescendants()
                    // Unlistable counts as unchecked, not as empty.
                    let children = try? manager.contentsOfDirectory(atPath: entry.path)
                    if children?.isEmpty != true { incomplete = true }
                }
            }
            if incomplete || flag.failed { result.incomplete.append(dir) }
        }
        result.openProjects = open.sorted()
        return result
    }
}

/// What the confirmation dialog shows and exactly what is then moved. Built when the user asks to move
/// items, so an app or Unity project opened since the scan is named, and kept so later ticks can't
/// change what this confirmation moves.
public struct CleanupPlan: Sendable {
    /// The outermost selected items. Only these are moved; anything inside them goes along.
    public var items: [ScannedTarget] = []
    public var warnings: [String] = []
    public var uncheckedTitles: [String] = []
    public var reviewRequiredCount = 0
    public var bytes: Int64 = 0
    public var isApproximate = false
    public var needsMoveAnyway: Bool { !warnings.isEmpty || !uncheckedTitles.isEmpty }

    public init() {}

    public static func make(selected: [ScannedTarget], all: [ScannedTarget], running: [RunningApp],
                            fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:),
                            probe: ([URL]) -> ProbeResult = { InUseProbe.openUnityProjects(under: $0) }) -> CleanupPlan {
        let effective = TargetSet.effective(selected)
        let covered = TargetSet.covered(selected: selected, all: all)
        let appWarnings = RunningAppMatcher.warnings(for: covered.map(\.target), running: running, fileExists: fileExists)
        let directories = effective.filter {
            InUseProbe.shouldProbe($0.target) && (try? $0.target.url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
        let result = probe(directories.map(\.target.url))
        var plan = CleanupPlan()
        plan.items = effective
        plan.warnings = Array(Set(appWarnings + result.openProjects)).sorted()
        plan.uncheckedTitles = directories.filter { item in result.incomplete.contains { $0.path == item.target.url.path } }.map(\.target.title)
        plan.reviewRequiredCount = covered.filter { $0.target.safety == .reviewRequired }.count
        plan.bytes = TargetSet.totalBytes(effective)
        plan.isApproximate = TargetSet.totalIsApproximate(effective)
        return plan
    }
}
