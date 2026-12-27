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
    /// Tests only: accept roots in the temporary folder, where fixtures live. See `refusalReason`.
    var allowsTemporaryRoots = false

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
    /// Checked as typed and again after resolving symlinks. /private covers /var, /tmp and /etc, which are links
    /// into it, and the per-user temporary folders in /private/var/folders.
    static let systemFolders = ["/System", "/Library", "/Applications", "/opt", "/usr", "/bin", "/sbin", "/private", "/cores",
                                "/var", "/tmp", "/etc"]

    /// Why `root` can't be a project folder, or nil if it can. Refused: the disk root, system folders, the home
    /// folder and its parents (the walk would reach ~/Library), and ~/Library itself. The root is checked as
    /// typed and again after resolving its symlinks, compared the way the disk compares names (case-folded on
    /// a case-insensitive disk), so a link into ~/Library or a different spelling of it is refused too.
    public static func refusalReason(for root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        refusalReason(for: root, home: home, allowsTemporary: false)
    }

    /// `allowsTemporary` is for tests only (their fixtures live in the temporary folder); the app never sets it.
    static func refusalReason(for root: URL, home: URL, allowsTemporary: Bool) -> String? {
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
        let parts = resolved(root)
        if parts.count <= 1 { return disk }
        let testFixture = allowsTemporary && starts(parts, resolved(FileManager.default.temporaryDirectory))
        if !testFixture {
            if systemFolders.contains(where: { starts(lexical, URL(fileURLWithPath: $0).pathComponents) }) { return systemReason }
            if systemFolders.contains(where: { starts(parts, resolved(URL(fileURLWithPath: $0))) }) { return systemReason }
        }
        let homeParts = resolved(home)
        if starts(homeParts, parts) { return "Choose the folder that holds your projects, not your whole home folder." }
        let library = TargetSet.canonicalComponents(URL(fileURLWithPath: homeParts.joined(separator: "/").replacingOccurrences(of: "//", with: "/")).appending(path: "Library").path)
        if starts(parts, library) { return "~/Library holds app data, not projects." }
        return nil
    }

    /// The configured roots that are allowed (see `refusalReason`).
    public var acceptedRoots: [URL] { roots.filter { Self.refusalReason(for: $0, home: home, allowsTemporary: allowsTemporaryRoots) == nil } }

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
            // On a case-sensitive disk only the listed spellings match: a source folder named "Target" is not Rust output.
            let exactCase = isCaseSensitive(dir)
            func matches(_ candidates: [String], _ name: String) -> Bool {
                candidates.contains { exactCase ? $0 == name : $0.caseInsensitiveCompare(name) == .orderedSame }
            }
            // This project's build output, found first so the recent-edit check skips exactly these folders.
            var matched: [(kind: Kind, child: URL, regenerable: Bool, review: Bool)] = []
            for kind in kinds {
                for child in children {
                    let values = try? child.resourceValues(forKeys: Set(keys))
                    guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                    let name = child.lastPathComponent
                    let regenerable = matches(kind.regenerable, name)
                    let review = matches(kind.reviewRequired, name)
                    if regenerable || review { matched.append((kind, child, regenerable, review)) }
                }
            }
            artifactNames = Set(matched.map { $0.child.lastPathComponent })
            let markers = children.filter { markerNames.contains($0.lastPathComponent) || $0.lastPathComponent.hasSuffix(".xcodeproj") || $0.lastPathComponent.hasSuffix(".csproj") }
            let active = lastActive(project: dir, markers: markers, artifacts: Set(matched.map { $0.child.standardizedFileURL.path }), root: root)
            for (kind, child, regenerable, review) in matched {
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
    /// Folders never holding source at any depth: installed packages. Other build-output names (bin, obj, target,
    /// build…) are skipped only where they are this project's own output, since src/bin is source.
    static let dependencyFolderNames: Set<String> = ["node_modules"]

    /// Newest change to any file in the project outside `artifacts` (this project's build output), installed
    /// packages and hidden folders. nil (idleness can't be established) when the project has more than
    /// `maxSourceEntries` entries or anything in it can't be listed or read.
    private func newestSourceChange(project: URL, artifacts: Set<String>) -> Date?? {
        final class Failed: @unchecked Sendable { var value = false }
        let failed = Failed()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: project, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in failed.value = true; return false }) else { return nil }
        var newest: Date?
        var entries = 0
        while let url = walker.nextObject() as? URL {
            entries += 1
            if entries > maxSourceEntries || failed.value { return nil }
            let name = url.lastPathComponent
            var fresh = url
            fresh.removeAllCachedResourceValues()
            guard let values = try? fresh.resourceValues(forKeys: Set(keys)) else { return nil }
            if values.isDirectory == true, values.isSymbolicLink != true {
                if name.hasPrefix(".") || Self.dependencyFolderNames.contains(name) || artifacts.contains(url.standardizedFileURL.path) {
                    walker.skipDescendants()
                    continue
                }
                // A folder that can't be listed may hide recent edits.
                if (try? FileManager.default.contentsOfDirectory(atPath: url.path)) == nil { return nil }
            }
            if let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true { newest = date }
        }
        if failed.value { return nil }
        return .some(newest)
    }

    private func lastActive(project: URL, markers: [URL], artifacts: Set<String>, root: URL) -> Date? {
        // Editing an existing file changes neither its folder nor .git, so source files count too.
        guard case .some(let sourceChange) = newestSourceChange(project: project, artifacts: artifacts) else { return nil }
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
            explanation += " Not ticked: couldn't check the project for recent edits (it is too large, or part of it can't be read)."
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
