import Foundation

/// Finds rebuildable build output inside project folders on the boot volume.
/// Only the artifact names below are ever offered; a project's source folders never are.
public struct ProjectArtifactScanner: Sendable {
    struct Kind: Sendable {
        let name: String
        let regenerable: [String]
        let reviewRequired: [String]
        let prefixes: [String]
        let explanation: @Sendable (String) -> String
    }

    static let editors = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.jetbrains."]
    static let reviewExplanation = "May contain builds you still need. Check before moving to Trash."

    static let unity = Kind(
        name: "Unity", regenerable: ["Library", "Temp", "Obj", "obj", "Logs"], reviewRequired: ["Builds"],
        prefixes: ["com.unity3d.UnityEditor"],
        explanation: { artifact in
            switch artifact.lowercased() {
            case "library": "Unity re-imports all assets the next time the project opens (10–60 minutes for large projects). Project files are untouched."
            case "temp": "Temporary files Unity recreates while the project is open. Project files are untouched."
            case "obj": "Intermediate C# build output. Unity rebuilds it on the next compile (a few minutes)."
            default: "Editor and build logs. Unity writes new ones as needed."
            }
        })
    static let node = Kind(
        name: "Node", regenerable: ["node_modules", ".next"], reviewRequired: ["dist", "build", "out"], prefixes: editors,
        explanation: { $0 == "node_modules"
            ? "Installed packages. Run npm, yarn or pnpm install to restore them (usually 1–5 minutes, needs a download)."
            : "Next.js build cache. Recreated on the next build or dev run." })
    static let swift = Kind(
        name: "Swift", regenerable: [".build"], reviewRequired: ["build"], prefixes: ["com.apple.dt.Xcode"],
        explanation: { _ in "SwiftPM build products and fetched packages. Rebuilt on the next swift build (minutes; packages are downloaded again)." })
    static let gradle = Kind(
        name: "Gradle", regenerable: [".gradle"], reviewRequired: ["build"], prefixes: ["com.google.android.studio", "com.jetbrains."],
        explanation: { _ in "Project-level Gradle caches. Recreated on the next Gradle build (a few minutes)." })
    static let rust = Kind(
        name: "Rust", regenerable: ["target"], reviewRequired: [], prefixes: editors,
        explanation: { _ in "Cargo build output. Rebuilt on the next cargo build (can take several minutes)." })
    static let dotnet = Kind(
        name: ".NET", regenerable: [], reviewRequired: ["bin", "obj"], prefixes: editors,
        explanation: { _ in reviewExplanation })

    public let roots: [URL]
    public let maxDepth: Int
    public let staleDays: Int
    public let now: Date
    public let home: URL
    /// Most files looked at when checking a project for recent edits. Past this, its output isn't ticked.
    public let maxSourceEntries: Int
    private let isCaseSensitive: @Sendable (URL) -> Bool
    private let isOnBootVolume: @Sendable (URL) -> Bool

    /// Whether the volume holding `url` tells names apart by case.
    public static func volumeIsCaseSensitive(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames ?? false
    }

    public init(roots: [URL], maxDepth: Int = 6, staleDays: Int = 30, now: Date = .now,
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                maxSourceEntries: Int = 50_000,
                isCaseSensitive: @escaping @Sendable (URL) -> Bool = ProjectArtifactScanner.volumeIsCaseSensitive,
                isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume) {
        self.roots = roots
        self.home = home
        self.maxSourceEntries = maxSourceEntries
        self.isCaseSensitive = isCaseSensitive
        self.maxDepth = maxDepth
        self.staleDays = staleDays
        self.now = now
        self.isOnBootVolume = isOnBootVolume
    }

    /// The usual developer folders that exist, used when no project roots are configured.
    public static func defaultRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        ["Git", "Projects", "Developer", "Documents/GitHub"]
            .map { home.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Folders that hold app or system data rather than projects. App-managed node_modules there
    /// would otherwise be offered as rebuildable.
    static let systemFolders = ["/System", "/Library", "/Applications", "/opt", "/usr", "/bin", "/sbin", "/private", "/cores"]
    /// The same, for a root after its symlinks are resolved. /private itself isn't listed here because the
    /// temporary folder lives in it; its system parts are.
    static let resolvedSystemFolders = ["/System", "/Library", "/Applications", "/opt", "/usr", "/bin", "/sbin", "/cores",
                                        "/private/etc", "/private/var/db", "/private/var/root", "/private/var/vm"]

    /// Why `root` can't be a project folder, or nil if it can. Refused: the disk root, system folders, the home
    /// folder and its parents (the walk would reach ~/Library), and ~/Library itself. The root is checked as
    /// typed and again after resolving its symlinks, compared the way the disk compares names (case-folded on
    /// a case-insensitive disk), so a link into ~/Library or a different spelling of it is refused too.
    public static func refusalReason(for root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        func starts(_ parts: [String], _ base: [String]) -> Bool { parts.count >= base.count && Array(parts.prefix(base.count)) == base }
        func resolved(_ url: URL) -> [String] {
            var path = url.standardizedFileURL.path
            if let real = realpath(path, nil) { path = String(cString: real); free(real) }
            return TargetSet.canonicalComponents(path)
        }
        let disk = "The whole disk can't be a project folder."
        let systemReason = "\(root.path) holds system or app files, not projects."
        let lexical = root.standardizedFileURL.pathComponents
        if lexical.count <= 1 { return disk }
        if systemFolders.contains(where: { starts(lexical, URL(fileURLWithPath: $0).pathComponents) }) { return systemReason }

        let parts = resolved(root)
        if parts.count <= 1 { return disk }
        if resolvedSystemFolders.contains(where: { starts(parts, TargetSet.canonicalComponents($0)) }) { return systemReason }
        let homeParts = resolved(home)
        if starts(homeParts, parts) { return "Choose the folder that holds your projects, not your whole home folder." }
        let library = TargetSet.canonicalComponents(URL(fileURLWithPath: homeParts.joined(separator: "/").replacingOccurrences(of: "//", with: "/")).appending(path: "Library").path)
        if starts(parts, library) { return "~/Library holds app data, not projects." }
        return nil
    }

    /// The configured roots that are allowed (see `refusalReason`).
    public var acceptedRoots: [URL] { roots.filter { Self.refusalReason(for: $0, home: home) == nil } }

    public func scan() -> [CleanupTarget] {
        var found: [String: CleanupTarget] = [:]
        var order: [String] = []
        for root in acceptedRoots { walk(root, depth: 0, root: root, found: &found, order: &order) }
        return order.compactMap { found[$0] }
    }

    private var cutoff: Date { now.addingTimeInterval(-Double(staleDays) * 86_400) }

    private func walk(_ dir: URL, depth: Int, root: URL, found: inout [String: CleanupTarget], order: inout [String]) {
        guard depth <= maxDepth, isOnBootVolume(dir) else { return }
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let children = try? manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        let names = Set(children.map(\.lastPathComponent))

        let isUnity = names.contains("Assets") && names.contains("ProjectSettings")
        var kinds: [Kind] = []
        if isUnity { kinds.append(Self.unity) }
        if names.contains("package.json") { kinds.append(Self.node) }
        if names.contains("Package.swift") || names.contains(where: { $0.hasSuffix(".xcodeproj") }) { kinds.append(Self.swift) }
        if names.contains("build.gradle") || names.contains("build.gradle.kts") { kinds.append(Self.gradle) }
        if names.contains("Cargo.toml") { kinds.append(Self.rust) }
        // Unity generates .csproj files at its root; those are not separate .NET projects.
        if !isUnity, names.contains(where: { $0.hasSuffix(".csproj") }) { kinds.append(Self.dotnet) }

        var artifactNames = Set<String>()
        if !kinds.isEmpty {
            let active = lastActive(project: dir, markers: children.filter { markerNames.contains($0.lastPathComponent) || $0.lastPathComponent.hasSuffix(".xcodeproj") || $0.lastPathComponent.hasSuffix(".csproj") }, root: root)
            // On a case-sensitive disk only the listed spellings match: a source folder named "Target" is not Rust output.
            let exactCase = isCaseSensitive(dir)
            func matches(_ candidates: [String], _ name: String) -> Bool {
                candidates.contains { exactCase ? $0 == name : $0.caseInsensitiveCompare(name) == .orderedSame }
            }
            for kind in kinds {
                for child in children {
                    let values = try? child.resourceValues(forKeys: Set(keys))
                    guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                    let name = child.lastPathComponent
                    let regenerable = matches(kind.regenerable, name)
                    let review = matches(kind.reviewRequired, name)
                    guard regenerable || review else { continue }
                    artifactNames.insert(name)
                    let path = child.path
                    let target = makeTarget(child, project: dir, kind: kind, regenerable: regenerable && !review, lastActive: active)
                    guard let existing = found[path] else {
                        order.append(path)
                        found[path] = target
                        continue
                    }
                    // Two kinds claim the folder: the stricter one's wording wins (review-required stays so), and both
                    // kinds' running-app and in-use checks are kept.
                    let stricterFirst = target.safety == .reviewRequired && existing.safety == .regenerable ? [target, existing] : [existing, target]
                    found[path] = TargetSet.merge(stricterFirst).first
                }
            }
        }

        for child in children {
            let name = child.lastPathComponent
            guard !artifactNames.contains(name), !name.hasPrefix(".") else { continue }
            let values = try? child.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isSymbolicLink != true, values?.isPackage != true else { continue }
            walk(child, depth: depth + 1, root: root, found: &found, order: &order)
        }
    }

    private let markerNames: Set<String> = ["Assets", "ProjectSettings", "package.json", "Package.swift", "build.gradle", "build.gradle.kts", "Cargo.toml"]

    /// Newest of the nearest .git/HEAD and .git/index, and the marker files.
    /// The artifact's own newest change is applied after measuring (see `selectOnlyIfUnchangedSince`).
    /// Newest change to any file in the project outside its build output, .git and hidden folders, or nil
    /// when the project has more than `maxSourceEntries` entries (then idleness can't be established).
    private func newestSourceChange(project: URL) -> Date?? {
        let skipped = Set([Self.unity, Self.node, Self.swift, Self.gradle, Self.rust, Self.dotnet]
            .flatMap { $0.regenerable + $0.reviewRequired }.map { $0.lowercased() })
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: project, includingPropertiesForKeys: keys, options: []) else { return .some(nil) }
        var newest: Date?
        var entries = 0
        while let url = walker.nextObject() as? URL {
            entries += 1
            if entries > maxSourceEntries { return nil }
            let name = url.lastPathComponent
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true, values.isSymbolicLink != true,
               name.hasPrefix(".") || skipped.contains(name.lowercased()) {
                walker.skipDescendants()
                continue
            }
            if let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true { newest = date }
        }
        return .some(newest)
    }

    private func lastActive(project: URL, markers: [URL], root: URL) -> Date? {
        // Editing an existing file changes neither its folder nor .git, so source files count too.
        guard case .some(let sourceChange) = newestSourceChange(project: project) else { return nil }
        var candidates = markers
        var dir = project
        while true {
            let git = dir.appending(path: ".git")
            if FileManager.default.fileExists(atPath: git.path) {
                candidates += [git.appending(path: "HEAD"), git.appending(path: "index")]
                break
            }
            if dir.path == root.path || dir.pathComponents.count <= 1 { break }
            dir = dir.deletingLastPathComponent()
        }
        return (candidates.compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
                + [sourceChange].compactMap { $0 })
            .max()
    }

    private func makeTarget(_ artifact: URL, project: URL, kind: Kind, regenerable: Bool, lastActive: Date?) -> CleanupTarget {
        let projectName = project.lastPathComponent
        let name = artifact.lastPathComponent
        let stale = lastActive.map { $0 < cutoff } ?? false
        var explanation = regenerable ? kind.explanation(name) : Self.reviewExplanation
        if let lastActive {
            explanation += " Last active \(lastActive.formatted(.relative(presentation: .named)))."
        } else if regenerable {
            explanation += " Not ticked: the project is too large to check for recent edits."
        }
        var target = CleanupTarget(
            id: "project:\(artifact.path)",
            title: "\(projectName) · \(name)",
            explanation: explanation,
            relativePath: "",
            category: .projects,
            defaultSelected: regenerable && stale,
            safety: regenerable ? .regenerable : .reviewRequired,
            absolutePath: artifact.path)
        target.relatedBundleIDPrefixes = kind.prefixes
        if kind.name == Self.unity.name { target.inUseChecks = [.unityProjectOpen(projectRoot: project.path)] }
        if regenerable { target.selectOnlyIfUnchangedSince = cutoff }
        return target
    }
}
