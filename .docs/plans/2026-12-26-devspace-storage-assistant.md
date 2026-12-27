# DevSpace Storage Assistant Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn DevSpace from a manual one-shot cleaner into a background storage assistant. It warns before the 512 GB internal SSD fills up, finds more reclaimable space (stale project build output, unused apps, large old files), and reports which Google Drive / iCloud Drive files take up local space.

**Architecture:** Split the package into a testable `DevSpaceCore` library (models, scanners, policies, all pure or with injected file-system access) and a thin `DevSpace` SwiftUI app target (window, menu-bar extra, notifications, login item). Every new discovery source produces the existing `CleanupTarget` type. All targets pass through one overlap/selection layer (`TargetSet`), so totals and Trash operations never double-count or double-recycle. Cloud files are the one exception: they get their own report screen and a fail-closed "remove local copy" action.

**Tech Stack:** Swift 6.4, SwiftPM, SwiftUI (`Window`, `MenuBarExtra`, `Settings`), Swift Testing (`import Testing`), `UserNotifications`, `ServiceManagement` (`SMAppService`), `NSBackgroundActivityScheduler`, Foundation URL resource keys, `MDItem` (Spotlight last-used date), `codesign`.

**Spec:** No separate design doc. The decisions below (2026-12-26 conversation), the code review findings, and the plan review findings act as the spec.

**Execution:** Native: one agent builds every task in order on branch `storage-assistant`, with one commit per task and nothing pushed. Then one fresh reviewer checks the whole branch.

### Decisions (the spec)

1. **Order:** Phase 1 correctness fixes, Reveal in Finder, and packaging → Phase 2 scheduled monitoring and notifications → Phase 3 smarter discovery → Phase 4 cloud-drive report. Each phase ships on its own.
2. **Alerts are notify-only.** A scheduled run never moves anything to Trash. A notification opens DevSpace with a fresh scan. *(Confirmed by the user.)*
3. **"Offline" cloud files** means files **downloaded to this Mac and using local space**. The report also counts online-only files. *(Confirmed by the user.)*
4. Only the internal SSD is considered. Projects on external volumes are never scanned or suggested. *(Confirmed by the user.)*
5. Moving repos to the external SSD is **out of scope**.
6. **When unsure, don't select.** Any target whose contents can't be proven disposable is `reviewRequired` and unselected. Any cloud file whose upload state can't be proven complete is not evictable.

## Global Constraints

- macOS 14+ (`platforms: [.macOS(.v14)]`), Swift tools 6.0, strict concurrency stays on.
- No third-party dependencies.
- Removal is only ever `NSWorkspace.shared.recycle`. No `removeItem`, no `rm`, no emptying Trash from code. The single allowed non-Trash action is per-file cloud eviction (Task 14), which keeps the cloud copy.
- Anything that may hold user data (apps, large files, VM/Docker data, stale cloud folders, archives, exports, generic `build`/`dist`/`bin`/`obj`/`out` folders, Unity `Builds`) is `reviewRequired` and `defaultSelected: false`.
- `regenerable` targets must explain what gets recreated and the cost (download or build time).
- Never add broad targets for system directories, `/private/var/folders`, `Library/Application Support`, `~/Library/CloudStorage` as a whole, or the whole home folder.
- Running-app and open-project detection, plus the confirmation dialog, stay in front of every cleanup. They are evaluated when the dialog opens, not when the scan ran.
- **Boot volume only:** every discovery source (projects, large files, unused apps, in-use probe, cloud report) skips directories on a volume other than `/`, using the shared `VolumeFilter` from Task 4. `ScanService` drops any target not on the boot volume as a final guard.
- Thresholds: warning below **40 GB** available, urgent below **20 GB**, recovery margin **2 GB** (user-configurable).
- Code that needs a bundle (`UNUserNotificationCenter`, `SMAppService`) must no-op when `Bundle.main.bundleIdentifier == nil` (`swift run`).
- Verification after each phase: `swift build && swift test && ./scripts/build-app.sh && codesign --verify --deep --strict --verbose=2 dist/DevSpace.app`. Behavior that needs a bundle (notifications, login item) is verified only on the copy installed by `./scripts/install-app.sh` in `/Applications`.

## Review Focus

1. **Cloud upload state is unknown** (Google Drive File Provider often omits the upload keys). Expected: the file counts as using space but is **not evictable**. Only `isUploaded == true` **and** `isUploading == false`, both present, count as uploaded. A folder with any pending, unknown, unreadable or un-enumerable descendant is refused as a whole, and nothing in it is evicted. Tests in Task 14.
2. **A selected item sits inside another selected item** (a Downloads child that is also a large file, or nested project artifacts). Expected: bytes are counted once, and only the outermost item is sent to Trash. **The confirmation still shows every warning from the descendants** (running apps, open Unity projects, review-required contents), keeps every merged in-use check, and says so when a folder couldn't be fully checked. Tests in Task 10.
3. **A Unity project is opened after the scan, before cleanup.** Expected: the confirmation dialog names it. Test in Task 11.
4. **Free space recovers, then drops again; or hovers at a threshold.** Expected: a new warning after a real recovery, and no storm while hovering. Tests in Task 8.
5. **The user unticks an item while a rescan runs.** Expected: it stays unticked when the scan finishes. Test in Task 2.

---

## File Structure

```text
Package.swift                                  modify: DevSpaceCore lib + DevSpace exe + DevSpaceCoreTests
scripts/build-app.sh                           modify: sign the bundle
scripts/install-app.sh                         create: quit, copy to /Applications, verify, open
.github/workflows/ci.yml                       modify: swift test + codesign verify
Sources/DevSpaceCore/
  CleanupModels.swift                          moved; categories, TargetExpansion, relatedBundleIDPrefixes, inUseChecks
  VolumeFilter.swift                           boot-volume check shared by all discovery
  DiskScanner.swift                            moved; root files, hidden files, inode dedupe, shared inodes, recursive dates, isComplete
  StoragePressure.swift                        StorageThresholds, StoragePressure.make
  SelectionReconciler.swift                    selection after a rescan
  FinderReveal.swift                           what to show in Finder for an item
  TargetSet.swift                              path merge, ancestor rules, effective selection
  RunningAppMatcher.swift                      bundle-id + open-project warnings
  ScanService.swift                            assembles all targets + measures (window AND background)
  MonitorPolicy.swift                          hysteresis + notification cooldowns (pure)
  MonitorSettings.swift                        persisted settings
  MonitorRunner.swift                          one-at-a-time check → notify → record
  Discovery/ProjectArtifactScanner.swift
  Discovery/UnusedAppScanner.swift
  Discovery/LargeFileScanner.swift
  Discovery/Insights.swift
  Cloud/CloudFileStatus.swift
  Cloud/CloudStorageScanner.swift
Sources/DevSpace/
  DevSpaceApp.swift                            Window + MenuBarExtra + Settings scenes
  CleanerViewModel.swift                       extracted from ContentView.swift
  ContentView.swift                            UI; Insights section; Cleanup | Cloud drives switch
  MenuBarView.swift, SettingsView.swift, StorageMonitor.swift, NotificationService.swift, CloudReportView.swift
Tests/DevSpaceCoreTests/                       one file per Core source file + Fixture.swift
```

`Tests/DevSpaceCoreTests/Fixture.swift` provides:

- `Fixture.makeTree(_ spec: [String: Int]) throws -> URL`: creates a unique temp directory with files of the given byte sizes (keys are relative paths, and a trailing `/` makes a directory).
- `Fixture.touch(_ url: URL, daysAgo: Int)`: sets the modification date.

Every scanner test uses it.

---

## Phase 1: Correctness fixes, testable core, packaging

### Task 1: Split package into DevSpaceCore + tests

**Files:**

- Modify: `Package.swift`, `AGENTS.md` (Architecture section)
- Move: `Sources/DevSpace/CleanupModels.swift`, `Sources/DevSpace/DiskScanner.swift` → `Sources/DevSpaceCore/`
- Create: `Sources/DevSpaceCore/StoragePressure.swift`, `Tests/DevSpaceCoreTests/Fixture.swift`, `Tests/DevSpaceCoreTests/StoragePressureTests.swift`

**Interfaces:**

- Produces: `public struct StorageThresholds: Sendable, Codable, Equatable { public var warningBytes: Int64 = 40_000_000_000; public var urgentBytes: Int64 = 20_000_000_000; public var recoveryMarginBytes: Int64 = 2_000_000_000; public func level(forAvailable: Int64) -> StoragePressure.Level }`
- Produces: `public struct StoragePressure: Sendable { availableBytes; totalBytes; thresholds; var level: Level }` with `public enum Level: Int, Comparable, Codable, Sendable { case normal, warning, urgent }`.
- All Core types used by the app become `public`.

- [ ] **Step 1:** Add the targets: `.target(name: "DevSpaceCore")`, `.executableTarget(name: "DevSpace", dependencies: ["DevSpaceCore"])`, `.testTarget(name: "DevSpaceCoreTests", dependencies: ["DevSpaceCore"])`. Move the files, add `import DevSpaceCore`, and mark the needed symbols `public`.
- [ ] **Step 2: Failing tests:**
  - `levelsUseDefaultThresholds`: 19.9 GB → `.urgent`; 39.9 GB → `.warning`; 40 GB → `.normal`.
  - `customThresholdsApply`: `warningBytes: 100 GB, urgentBytes: 50 GB` with 60 GB → `.warning`.
  - `levelsAreOrdered`.
- [ ] **Step 3:** Run `swift test`. Expected: compile failure on `StorageThresholds`.
- [ ] **Step 4:** Implement.
- [ ] **Step 5:** Run `swift test && swift build && ./scripts/build-app.sh`. Expected: PASS.
- [ ] **Step 6:** Commit `refactor: split DevSpaceCore library and add test target`.

### Task 2: Scan correctness fixes (code review findings + root-file measurement)

**Files:**

- Modify: `Sources/DevSpaceCore/DiskScanner.swift`, `Sources/DevSpaceCore/StoragePressure.swift`, `Sources/DevSpace/ContentView.swift`
- Create: `Sources/DevSpaceCore/SelectionReconciler.swift`, `Sources/DevSpace/CleanerViewModel.swift` (extract from `ContentView.swift`)
- Test: `Tests/DevSpaceCoreTests/DiskScannerTests.swift`, `StoragePressureTests.swift`, `SelectionReconcilerTests.swift`

**Interfaces:**

- Produces: `public enum SelectionReconciler { public static func reconcile(current: Set<String>, results: [ScannedTarget], isInitialScan: Bool) -> Set<String> }`. On the initial scan it returns the `defaultSelected` ids. Otherwise it returns `current ∩ resultIDs`, so new items arrive unselected. `CleanerViewModel.scan()` must call this **inside `MainActor.run` at completion, reading `self.selection` there**. It must not use a copy captured when the scan started. This fixes `ContentView.swift:63`.
- Produces: `public static func make(importantAvailable: Int64?, available: Int?, total: Int?, thresholds: StorageThresholds) -> StoragePressure?` on `StoragePressure`. It returns nil only when `total` is nil or ≤ 0, or when both available values are nil. **Zero available is valid and gives `.urgent`.** `DiskScanner.storagePressure(thresholds:)` reads the resource values and delegates to it. This fixes `DiskScanner.swift:48`.
- Changes: `DiskScanner.measure(of:)`:
  - If the root is a regular file, it returns that file's allocated size and date. A symlink root gives 0 bytes, and the link is not followed.
  - `lastModified` is the **newest** `contentModificationDate` of the root and every descendant visited. This fixes `DiskScanner.swift:29`.
  - **Read errors are no longer swallowed.** The enumerator's `errorHandler` (and any descendant whose resource values can't be read) sets `ScannedTarget.isComplete = false` and continues. `ScannedTarget` gains `public var isComplete: Bool = true`. An incomplete size and date may both be too low or too old, so an incomplete item is **never preselected** (see `ScanService` in Task 3) and its row shows `"Couldn't read everything inside. Size and date may be off."`
  - The row label changes from "Modified …" to "Last changed …".

- [ ] **Step 1: Failing tests:**
  - `deselectDuringRescanIsKept`: `reconcile(current: ["b"], results: [a, b, c], isInitialScan: false) == ["b"]`, even though `a` is `defaultSelected`.
  - `initialScanUsesDefaults`.
  - `newItemsOnRescanAreUnselected`.
  - `zeroAvailableIsUrgent`: `make(importantAvailable: 0, available: 0, total: 500 GB)` → not nil, `.urgent`.
  - `missingMetadataIsNil`: both available values nil → nil.
  - `fallsBackToPlainAvailable`: `importantAvailable: nil, available: 5 GB` → 5 GB.
  - `measuresSingleFile`: a 1 MB file passed as the root gives `bytes >= 1_000_000`.
  - `symlinkRootNotFollowed`.
  - `lastModifiedUsesNewestDescendant`: root dir touched 100 days ago, `sub/new.txt` touched now → `lastModified` within 60 s of now.
  - `unreadableSubfolderMarksIncomplete`: a subfolder with permissions `000` → `isComplete == false` (restore permissions in `defer`). A fully readable fixture → `isComplete == true`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement and wire `SelectionReconciler` into `CleanerViewModel.scan()`.
- [ ] **Step 4:** Run `swift test`. Expected: PASS. Manual check: start "Scan again", untick an item while scanning, and confirm it stays unticked.
- [ ] **Step 5:** Commit `fix: keep user selection across rescans, warn at zero free space, use newest nested change date`.

### Task 3: Folder-contents targets (VMs) and Downloads as one size-only item

**Files:**

- Modify: `Sources/DevSpaceCore/CleanupModels.swift`
- Create: `Sources/DevSpaceCore/ScanService.swift`
- Test: `Tests/DevSpaceCoreTests/CleanupModelsTests.swift`, `Tests/DevSpaceCoreTests/ScanServiceTests.swift`

**Interfaces:**

- Produces: `public enum TargetExpansion: Sendable { case whole, children }`, and a new init parameter `CleanupTarget.expansion: TargetExpansion = .whole`.
- Produces: `CleanupTarget.expanded() -> [CleanupTarget]`. For `.children`, it returns one target per direct child (hidden files and `.localized` skipped). Each child gets id `"<parentId>/<childName>"`, title `"<parent title> · <childName>"`, `absolutePath` = the child path, the same category and safety, and `defaultSelected: false`. For `.whole`, it returns `[self]`.
- Produces: `public struct ScanService { public init(thresholds: StorageThresholds = .init(), baseTargets: @escaping @Sendable () -> [CleanupTarget] = { CleanupTarget.defaults + CleanupTarget.temporaryBuildArtifacts() }, extraSources: [@Sendable () -> [CleanupTarget]] = []); public func run() async -> ScanResult }` and `public struct ScanResult: Sendable { public var items: [ScannedTarget]; public var pressure: StoragePressure?; public var insights: [Insight] }`. `Insight` is a stub here and is filled in Task 13. `run()` expands targets, measures them, drops 0-byte items, and sorts by bytes descending. **Any item with `isComplete == false` gets `defaultSelected = false`**, whatever its source said, so a partly unreadable folder is never ticked for you.

- [ ] **Step 1: Failing tests:**
  - `expandChildrenListsEachItem`: a fixture with `a.dmg`, `b/`, `.DS_Store` gives 2 targets, all unselected.
  - `expandWholeReturnsSelf`.
  - `downloadsAndVMFoldersExpandChildren`: defaults with ids `downloads`, `parallels-vms`, `virtualbox-vms`, `vmware-vms` have `.children`.
  - `incompleteMeasurementIsNeverPreselected`: a `defaultSelected: true` regenerable target over a fixture with a `000` subfolder → its item has `defaultSelected == false` and `isComplete == false`.
  - **End-to-end** `downloadedFileAppearsInScan`: `ScanService(baseTargets: { [downloadsLikeTarget(fixture)] })` where the fixture has `a.dmg` (1 MB) → `result.items` contains id `"downloads/a.dmg"` with `bytes >= 1_000_000`, and no item has the parent folder's path.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. Set `.children` on the four defaults. `CleanerViewModel` uses `ScanService`.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `fix: list Downloads and VM folder contents instead of recycling the folder`.
- **Change after review (user, 2026-12-26):** Downloads is **not** expanded. It is one item showing the folder's total size, with `CleanupTarget.isReportOnly = true`: no checkbox, label "Size only", never selected (`SelectionReconciler` skips it), never moved to Trash, and left out of the "Found" and "Selected" totals. Reveal in Finder still works. VM folders keep `.children`. Later tasks: a large file or installer inside Downloads (Task 12) is still its own selectable item; `TargetSet` (Task 10) must treat a report-only ancestor as never selected.

### Task 4: Measurement accuracy, parallel scan, bundle-id app matching

**Files:**

- Modify: `Sources/DevSpaceCore/DiskScanner.swift`, `Sources/DevSpaceCore/ScanService.swift`, `Sources/DevSpaceCore/CleanupModels.swift`
- Create: `Sources/DevSpaceCore/RunningAppMatcher.swift`
- Test: `DiskScannerTests.swift`, `RunningAppMatcherTests.swift`

**Interfaces:**

- Changes: `measure(of:)` counts hidden files and counts a hard-linked inode once (`fileResourceIdentifierKey` in a set). APFS clones are still counted per file; say so in a code comment and in the row's help text.
- Produces: `public struct InodeKey: Hashable, Sendable { device: Int32; inode: UInt64 }` and `ScannedTarget.sharedInodes: [InodeKey: Int64]`: for every file with `st_nlink > 1` (from `lstat`), its key and allocated size. Capped at 100,000 entries per item; past the cap, `ScannedTarget.sharedInodesTruncated = true`. Task 10 uses this to count a hard-linked file once **across** items.
- Changes: when an item has hard-linked files, its row help text says `"Includes <X> of hard-linked files. Trash frees that space only when no other link to them remains."` (pnpm stores and some caches are mostly hard links, so moving them may free much less than shown.)
- Changes: `ScanService.run()` measures in a `withTaskGroup` capped at 4 concurrent measurements.
- Produces: `CleanupTarget.relatedBundleIDPrefixes: [String]`. It defaults to `RunningAppMatcher.prefixes(for: category)` and can be overridden per target (used in Task 11).
- Produces: `public enum InUseCheck: Sendable, Hashable { case unityProjectOpen(projectRoot: String) }` and `CleanupTarget.inUseChecks: [InUseCheck] = []`. It's a list, so merging (Task 10) can keep every check.
- Produces: `public enum VolumeFilter { public static func isOnBootVolume(_ url: URL) -> Bool }` in `Sources/DevSpaceCore/VolumeFilter.swift`. It compares `volumeIdentifierKey` with that of `/`, and an unreadable volume id counts as **not** on the boot volume. `ScanService` gains `isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume` and drops targets that fail it.
- Produces: `public struct RunningApp: Sendable, Equatable { public let bundleID: String; public let name: String? }`. The app builds it from `NSWorkspace.shared.runningApplications` (`bundleIdentifier`, `localizedName`).
- Produces: `public enum RunningAppMatcher { public static func prefixes(for: CleanupCategory) -> [String]; public static func warnings(for targets: [CleanupTarget], running: [RunningApp], fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> [String] }`.
  - It returns sorted, de-duplicated display names of running apps whose bundle id has one of a target's prefixes.
  - **Display name:** the prefix table's name when the matched prefix is in the table. Otherwise the running app's `name`, or its bundle id when `name` is nil. This is needed because unused-app targets (Task 12) carry arbitrary bundle ids.
  - For each `.unityProjectOpen(root)` in a target's `inUseChecks` where `root/Temp/UnityLockfile` exists, it adds `"Unity project <lastPathComponent> is open"`.
  - Prefix table: `com.apple.dt.Xcode` Xcode; `com.apple.iphonesimulator` Simulator; `com.unity3d.UnityEditor` Unity; `com.google.android.studio` Android Studio; `com.google.Chrome` Google Chrome; `com.apple.Safari` Safari; `com.microsoft.VSCode` VS Code; `com.jetbrains.` JetBrains IDE; `com.openai.codex` Codex; `com.openai.chat` ChatGPT; `com.anthropic.claudefordesktop` Claude; `com.stablyai.orca` Orca; `com.todesktop.230313mzl4w4u92` Cursor; `com.docker.docker` Docker Desktop; `com.parallels.` Parallels Desktop; `org.virtualbox.` VirtualBox; `com.vmware.fusion` VMware Fusion.
  - Matching is case-sensitive `hasPrefix`. `CleanerViewModel.openRelevantApps` calls `warnings(for: selected targets, running: …)` each time the dialog opens. Task 10 changes its input to `TargetSet.covered(…)`.

- [ ] **Step 1: Failing tests:**
  - `measureIncludesHiddenFiles`.
  - `measureCountsHardLinkOnce`: a 1 MB file plus a hard link gives `< 2_000_000`.
  - `measureRecordsSharedInodes`: a 1 MB file with a second hard link outside the root → `sharedInodes.count == 1`, value `>= 1_000_000`. A file with no extra links → not in `sharedInodes`.
  - `matcherUsesBundlePrefix`: `RunningApp(bundleID: "com.jetbrains.rider", name: "Rider")` with an `.ide` target → `["JetBrains IDE"]`.
  - `matcherIgnoresUnrelatedNames`: `com.example.chromecast-helper` with `.browsers` → `[]`.
  - `matcherFiltersBySelection`.
  - `targetPrefixOverrideWins`: a `.downloads` target with prefixes overridden to `["com.unity3d.UnityEditor"]` while Unity runs → `["Unity"]`.
  - `unknownAppUsesRunningName`: a target with prefixes `["com.example.foo"]` and `RunningApp(bundleID: "com.example.foo", name: "Foo")` running → `["Foo"]`. With `name: nil` → `["com.example.foo"]`.
  - `scanServiceDropsOtherVolumeTargets`: `ScanService(isOnBootVolume: { $0.path.hasPrefix("/Volumes/") == false })` with a target at `/Volumes/Ext/x` → not in `items`.
  - `openUnityProjectWarns`: `fileExists` true for `<root>/Temp/UnityLockfile` → contains `"Unity project Game is open"`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `fix: accurate parallel measurement and bundle-id running-app detection`.

### Task 5: Trash awareness

**Files:** Modify `DiskScanner.swift`, `ContentView.swift`, `CleanerViewModel.swift`. Test `DiskScannerTests.swift`.

**Interfaces:**

- Produces: `DiskScanner.trashSize(at url: URL = ~/.Trash) -> TrashSize` with `public enum TrashSize: Sendable, Equatable { case bytes(Int64), unreadable }`. A permission error (TCC without Full Disk Access) or a missing folder gives `.unreadable`. It never throws.

- [ ] **Step 1: Failing tests:** `trashSizeMeasuresFixture`, `trashSizeUnreadableForMissingDir`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. The banner shows "Trash holds X — space returns only after you empty it" (or "Trash size unavailable"), with an **Open Trash** button (`NSWorkspace.shared.open(~/.Trash)`). The post-cleanup alert gets the same button.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: show Trash size and Open Trash action`.

### Task 6: Reveal in Finder per item

**Files:**

- Create: `Sources/DevSpaceCore/FinderReveal.swift`
- Modify: `Sources/DevSpace/ContentView.swift` (`CleanupRow`), `Sources/DevSpace/CleanerViewModel.swift`
- Test: `Tests/DevSpaceCoreTests/FinderRevealTests.swift`

**Interfaces:**

- Produces: `public enum FinderReveal { public static func resolve(_ url: URL, fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> RevealResult }` with `public enum RevealResult: Equatable, Sendable { case select(URL), openParent(URL), missing }`.
  - The item exists: `.select(url)`. This includes symlinks (the link itself is selected, not its target), `.app` bundles, and hidden paths like `~/.npm` or `~/Library/...`.
  - The item is gone but its parent folder exists: `.openParent(parent)`.
  - Neither exists: `.missing`.
- Produces (app): `CleanerViewModel.reveal(_ item: ScannedTarget)`.
  - `.select(url)` → `NSWorkspace.shared.activateFileViewerSelecting([url])`.
  - `.openParent(parent)` → `NSWorkspace.shared.open(parent)`, and the status line says `"<title> no longer exists. Showing its folder — scan again to refresh the list."`
  - `.missing` → the status line says `"<title> no longer exists. Scan again to refresh the list."`
  - Revealing never changes the selection, never reads file contents, and never triggers a cloud download (it only selects the item in Finder).
- UI on every `CleanupRow`. This covers built-in caches, expanded Downloads/VM children, project artifacts, apps, large files and stale cloud folders, because all of them use `CleanupRow`.
  - A trailing borderless button with icon `magnifyingglass`, help text `"Reveal in Finder"`, and accessibility label `"Reveal <title> in Finder"`.
  - A row `.contextMenu` with **Reveal in Finder** and **Copy Path** (`NSPasteboard.general` gets `url.path`).
  - The button stays enabled while a scan runs.
- Later tasks reuse `FinderReveal.resolve` + `CleanerViewModel.reveal`: cloud report rows (Task 14) and `Included in <ancestor title>` captions (Task 10), where clicking the caption reveals the ancestor.

- [ ] **Step 1: Failing tests:**
  - `existingFileSelected`: a fixture file → `.select(thatURL)`.
  - `existingDirectorySelected`.
  - `symlinkSelectsLinkNotTarget`: `link -> real` → `.select(linkURL)`.
  - `missingItemOpensParent`: a deleted file in an existing folder → `.openParent(folder)`.
  - `missingItemAndParentIsMissing`.
- [ ] **Step 2:** Run `swift test`. Expected: FAIL (`FinderReveal` not defined).
- [ ] **Step 3:** Implement `FinderReveal`, `CleanerViewModel.reveal`, and the row button and context menu. Use `FileManager.fileExists` through the injected closure, and check symlinks with `attributesOfItem` so a broken link still counts as existing.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5: Manual check in the installed app:**
  - Click the magnifier on Derived Data. Expected: Finder opens with the folder selected.
  - Right-click → **Copy Path**, then paste. Expected: the full path.
  - Move an item to Trash in Finder, then click its magnifier in DevSpace. Expected: its parent folder opens and the status line asks for a rescan.
- [ ] **Step 6:** Commit `feat: reveal in Finder and copy path for each item`.

### Task 7: Signing, install script, CI

**Files:**

- Modify: `scripts/build-app.sh`, `.github/workflows/ci.yml`, `README.md`, `AGENTS.md` (Verification section)
- Create: `scripts/install-app.sh`

**Interfaces:**

- `build-app.sh`: after assembling the bundle, run `codesign --force --options runtime --sign "${DEVSPACE_SIGN_IDENTITY:--}" "$app_dir"`. The default `-` is ad-hoc. Then run `codesign --verify --deep --strict "$app_dir"` and fail the script if it fails. README: set `DEVSPACE_SIGN_IDENTITY` to an "Apple Development" identity so notification permission and the login item survive rebuilds. Ad-hoc signatures change every build, so macOS may ask again.
- `install-app.sh` replaces the app safely. `INSTALL_DIR="${DEVSPACE_INSTALL_DIR:-/Applications}"`, so tests can use a temp folder. The staging copy and the backup both live **inside `INSTALL_DIR`**, so every swap is a same-volume rename, even when `dist/` is on another volume. The script stops with a non-zero exit and a clear message at the first failure:
  1. **Stage:** remove any leftover `$INSTALL_DIR/.DevSpace.app.staging`, then `ditto dist/DevSpace.app "$INSTALL_DIR/.DevSpace.app.staging"`.
  2. **Verify the staged copy:** run `codesign --verify --deep --strict` and `plutil -lint` on its `Info.plist`. On failure, remove the staging copy and stop. The installed app is untouched.
  3. **Quit** (only if `$INSTALL_DIR/DevSpace.app` exists): `osascript -e 'quit app "DevSpace"'`, then poll `pgrep -f "$INSTALL_DIR/DevSpace.app/Contents/MacOS/DevSpace"` every 0.5 s for up to 15 s. If it is still running, remove the staging copy and stop with "Quit DevSpace and run again". **Never kill it.**
  4. **Swap.** Three renames, each recorded in a flag as soon as it succeeds (`moved_old_backup`, `moved_installed`, `placed_new`):
     - a. If `$INSTALL_DIR/.DevSpace.app.previous` exists, rename it to `.DevSpace.app.previous.old`.
     - b. **Upgrade:** if `$INSTALL_DIR/DevSpace.app` exists, rename it to `.DevSpace.app.previous`. **First install:** skip this.
     - c. Rename the staging copy to `DevSpace.app`.
  5. **Post-install verify** `$INSTALL_DIR/DevSpace.app` with `codesign --verify --deep --strict`.
  - **Rollback covers every step from 4a on.** A single `rollback` function undoes, in reverse order, exactly the renames whose flags are set: if `placed_new`, rename `DevSpace.app` to `.DevSpace.app.failed` (first install: remove it); if `moved_installed`, rename `.previous` back to `DevSpace.app`; if `moved_old_backup`, rename `.previous.old` back to `.previous`. It then removes the staging copy and exits non-zero with the step that failed. Each rename in 4a–4c and the check in 5 is written as `cmd || rollback "<step>"` (not `set -e` alone), so a failed rename in the middle can never leave the app moved aside. If a rollback rename itself fails, the script prints the exact `mv` commands needed to restore by hand and exits 2.
  6. **Success:** remove `.DevSpace.app.previous.old` (the script's own earlier backup) and `.DevSpace.app.failed`, then `open "$INSTALL_DIR/DevSpace.app"` unless `DEVSPACE_NO_OPEN=1`.
  - Test hook: `DEVSPACE_FAIL_AT=4a|4b|4c|5` makes that step fail as if its command had failed. It is used only by `scripts/test-install.sh`.
- Create `scripts/test-install.sh`. It runs `install-app.sh` with `DEVSPACE_INSTALL_DIR=$(mktemp -d)` and `DEVSPACE_NO_OPEN=1`, and checks:
  - `firstInstall`: an empty dir gives `DevSpace.app`, no `.previous`, exit 0.
  - `upgradeKeepsBackup`: a second run gives `DevSpace.app` + `.previous`, exit 0.
  - `upgradeWithExistingBackup`: a third run still gives exactly one `.previous` (the second build) and no `.previous.old`.
  - `failureAtEachSwapStepRollsBack`: on an upgrade with an existing `.previous`, run once each with `DEVSPACE_FAIL_AT=4a`, `4b`, `4c` and `5`. Every run: non-zero exit, `DevSpace.app` is byte-identical to before (compare `shasum` of the executable), `.previous` is byte-identical to before, and no `.staging`, `.previous.old` or `.failed` is left.
  - `failureOnFirstInstall`: with `DEVSPACE_FAIL_AT=4c` and then `5` on an empty dir → non-zero exit, and the dir is empty again.
  - `brokenStagedSignatureStops`: a file is added into a copy of the bundle, which is passed via `DEVSPACE_SOURCE_APP`. Non-zero exit, and `INSTALL_DIR` is unchanged.
- CI: add `swift test` before packaging, and `codesign --verify --deep --strict --verbose=2 dist/DevSpace.app` after.

- [ ] **Step 1:** Implement `build-app.sh` signing, `install-app.sh` (source app from `DEVSPACE_SOURCE_APP`, default `dist/DevSpace.app`), `test-install.sh`, and the CI changes (CI also runs `scripts/test-install.sh`).
- [ ] **Step 2:** Run `./scripts/build-app.sh`. Expected: "Built …". `codesign -dv dist/DevSpace.app` shows `flags=0x10000(runtime)`, plus adhoc unless an identity is set.
- [ ] **Step 3:** Run `./scripts/test-install.sh`. Expected: every case prints PASS (6 cases, 10 runs).
- [ ] **Step 3b:** Run `./scripts/install-app.sh` for real, with DevSpace running. Expected: it quits, gets replaced, reopens, and `/Applications/.DevSpace.app.previous` exists. Then run it with a modal dialog open in DevSpace, so it can't quit. Expected: it stops at the quit step and nothing is replaced.
- [ ] **Step 4:** Commit `build: sign bundle, add install script, run tests in CI`.

---

## Phase 2: Scheduled monitoring and notifications

### Task 8: Monitor policy with hysteresis and cooldowns (pure)

**Files:** Create `Sources/DevSpaceCore/MonitorPolicy.swift`. Test `Tests/DevSpaceCoreTests/MonitorPolicyTests.swift`.

**Interfaces:**

- Produces: `public struct MonitorState: Codable, Sendable, Equatable { public var observedLevel: StoragePressure.Level = .normal; public var lastWarningNotification: Date?; public var lastUrgentNotification: Date?; public var pendingLevel: StoragePressure.Level?; public var lastFailedAttempt: Date?; public var lastFailureReason: String? }`.
  - The observed level is updated by `evaluate`.
  - The notification dates are set **only** by `recordDelivered`, after posting succeeded.
  - Failures are recorded by `recordFailed`, and never consume a cooldown.
  - **`pendingLevel` is the notification that is owed.** It is set by `recordFailed` and persisted, so a failed escalation is retried on its own schedule and never waits for the older notification's cooldown.
- Produces: `public static func recordDelivered(_ level: StoragePressure.Level, at: Date, state: MonitorState) -> MonitorState` (sets that level's date; clears `pendingLevel` if `level >= pendingLevel`; clears the failure fields) and `public static func recordFailed(level: StoragePressure.Level, reason: String, at: Date, state: MonitorState) -> MonitorState` (sets `pendingLevel = max(pendingLevel, level)`, `lastFailedAttempt`, `lastFailureReason`). `public static let failureRetry: TimeInterval = 15 * 60`.
- Produces: `public enum MonitorPolicy { public static let warningRepeat: TimeInterval = 12 * 3600; public static let urgentRepeat: TimeInterval = 2 * 3600; public static func evaluate(available: Int64, state: MonitorState, thresholds: StorageThresholds, now: Date) -> (notify: StoragePressure.Level?, state: MonitorState) }`
- Algorithm:

  ```text
  raw  = thresholds.level(forAvailable: available)
  prev = state.observedLevel
  new  = raw >= prev ? raw
                     : min(prev, thresholds.level(forAvailable: available - thresholds.recoveryMarginBytes))   // improve only past the margin
  notify = nil
  if new > prev:                       // escalation (includes normal → warning)
      notify = new
  else if new == prev and new != .normal:
      last = (new == .urgent ? state.lastUrgentNotification : state.lastWarningNotification)
      if last == nil || now - last >= repeat(new): notify = new
  // new < prev (improvement): never notify
  if let p = state.pendingLevel:
      if new < p: state.pendingLevel = nil                     // no longer at that level: drop the debt
      else: notify = max(notify ?? p, p)                       // owed: ignores the level's cooldown
  if notify != nil and state.lastFailedAttempt != nil and now - lastFailedAttempt < failureRetry: notify = nil   // back off after a failure
  state.observedLevel = new          // notification dates are NOT touched here
  ```

- [ ] **Step 1: Failing tests** (thresholds 40/20/2 GB):
  - `normalNeverNotifies`.
  - `firstWarningNotifies` (38 GB from a fresh state).
  - `escalationNotifiesImmediately`: warning notified 1 min ago, then 15 GB → `.urgent`.
  - `sameWarningWithin12hSilent` / `sameWarningAfter12hRepeats`.
  - `urgentRepeatsAfter2h`.
  - `recoveryThenWarningNotifies`: 15 GB (urgent) → 45 GB (normal) → 38 GB → notifies `.warning`. This is the reviewer's urgent → normal → warning case.
  - `urgentWarningUrgentNotifiesTwice`: 15 GB → 25 GB (warning, past margin, so observed improves and nothing is sent) → 15 GB → notifies `.urgent` again.
  - `hoveringAtWarningDoesNotStorm`: alternating 39.5/40.5 GB every 5 min for 2h → exactly 1 notification.
  - `hoveringAtUrgentDoesNotStorm`: alternating 19.5/20.5 GB → exactly 1 `.urgent`.
  - `zeroAvailableIsUrgent`.
  - `failedPostDoesNotConsumeCooldown`: 38 GB → notify `.warning` → `recordFailed(level: .warning)` → at +16 min, 38 GB → notifies `.warning` again (no delivered date was set).
  - `failureBacksOff15Min`: after `recordFailed`, at +5 min → nil, and at +16 min → `.warning`.
  - `escalationRecoveredAfterFailedPost`: warning delivered, then 15 GB → `.urgent`, delivery fails, then +16 min at 15 GB → `.urgent` (observed is already urgent, but no urgent was delivered).
  - `deliveredStartsCooldown`: `recordDelivered(.warning)` → +1 h → nil.
  - `failedReescalationRetriesDespiteCooldown`: t0 15 GB → `.urgent`, `recordDelivered(.urgent, t0)` → t0+10 min 25 GB (observed improves to warning, nil) → t0+20 min 15 GB → `.urgent` (escalation) → `recordFailed(level: .urgent)` → t0+36 min 15 GB → `.urgent`, even though the t0 urgent is still inside its 2 h cooldown. Then `recordDelivered(.urgent)` → t0+40 min → nil.
  - `pendingRetrySurvivesPersistence`: encode and decode the state after `recordFailed` → `pendingLevel == .urgent`.
  - `pendingDroppedOnRecovery`: `recordFailed(level: .urgent)` → +16 min at 45 GB → nil and `pendingLevel == nil`.
  - `improvementNeverNotifies`: from a fresh state, 15 GB (urgent, notified) → 25 GB → `notify == nil`, even though no warning was ever sent.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run. Expected: PASS.
- [ ] **Step 5:** Commit `feat: storage monitor policy with hysteresis and notification cooldowns`.

### Task 9: Background monitor, notifications, menu bar, login item

**Files:**

- Create: `Sources/DevSpaceCore/MonitorSettings.swift`, `Sources/DevSpaceCore/MonitorRunner.swift`, `Sources/DevSpace/StorageMonitor.swift`, `NotificationService.swift`, `MenuBarView.swift`, `SettingsView.swift`
- Modify: `Sources/DevSpace/DevSpaceApp.swift`, `README.md`, `AGENTS.md`
- Test: `Tests/DevSpaceCoreTests/MonitorSettingsTests.swift`, `Tests/DevSpaceCoreTests/MonitorRunnerTests.swift`

**Interfaces:**

- Consumes: `MonitorPolicy.evaluate`, `DiskScanner.storagePressure(thresholds:)`, `ScanService`.
- Produces (Core): `public struct MonitorSettings: Codable, Sendable, Equatable { var thresholds = StorageThresholds(); var checkIntervalMinutes = 15; var dailyFullScan = true; var launchAtLogin = false; var projectRoots: [String] = [] }` with `static func load(from: UserDefaults) -> MonitorSettings` and `func save(to: UserDefaults)`. The key is `"monitorSettings"`, stored as JSON. `checkIntervalMinutes` is clamped to 5...240 on load. `MonitorState` is persisted under `"monitorState"`.
- Produces (Core): `public actor MonitorRunner { public init(state: MonitorState, thresholds: @escaping @Sendable () -> StorageThresholds, readAvailable: @escaping @Sendable () -> Int64?, post: @escaping @Sendable (StoragePressure.Level, Int64) async -> Result<Void, String>, save: @escaping @Sendable (MonitorState) -> Void, now: @escaping @Sendable () -> Date = { .now }); public func check(ignoreBackoff: Bool) async -> CheckOutcome }` with `public struct CheckOutcome: Sendable, Equatable { available: Int64?; level: StoragePressure.Level?; posted: StoragePressure.Level?; failure: String? }`.
  - **One check at a time.** Actor methods can interleave at `await`, so the actor alone is not enough. `check` keeps `private var inFlight: Task<CheckOutcome, Never>?`: if a check is already running, the new caller awaits and returns that same outcome, and nothing is evaluated or posted twice. The whole sequence (read available → `evaluate` → `post` → `recordDelivered`/`recordFailed` → `save`) runs inside that one task.
  - A manual "Check now" that arrives during a running timer or wake check waits for it. Its `ignoreBackoff` applies only when it starts a check itself.
  - `StorageMonitor` owns one `MonitorRunner`, and the timer, wake event and "Check now" all go through it.
- Produces (app): `@MainActor final class StorageMonitor: ObservableObject { @Published var pressure: StoragePressure?; @Published var lastCheck: Date?; @Published var lastReclaimableBytes: Int64?; func start(); func checkNow() }`.
  - The free-space check runs on a `Timer` every `checkIntervalMinutes` and also on `NSWorkspace.didWakeNotification`.
  - The full scan runs via `NSBackgroundActivityScheduler` (identifier `local.devspace.cleaner.fullscan`, interval 24h, tolerance 2h, QoS `.utility`). It stores `lastReclaimableBytes`: the sum of the regenerable items' bytes. Task 10 switches this to `TargetSet.totalBytes` over the regenerable items.
- Produces (app): `enum NotificationService { static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }; static func authorizationStatus() async -> UNAuthorizationStatus; static func requestAuthorization() async -> Bool; static func post(level: StoragePressure.Level, availableBytes: Int64, reclaimableBytes: Int64?) async -> Result<Void, NotificationError> }` with `enum NotificationError: Error { case unavailable, notAuthorized(UNAuthorizationStatus), postFailed(String) }`.
  - `StorageMonitor` checks `authorizationStatus()` before posting, and treats anything other than `.authorized`/`.provisional` as a failure. It calls `MonitorPolicy.recordDelivered` only on `.success`, and `recordFailed(level:reason:)` otherwise (inside `MonitorRunner.check`).
  - Failures are shown in the menu bar ("Notifications are off — turn them on in System Settings › Notifications › DevSpace", with a button that opens that pane via `x-apple.systempreferences:com.apple.Notifications-Settings.extension`) and in Settings.
  - When permission is granted later, the next check notifies, because no delivery was recorded. Clicking "Check now" after a failure ignores the 15-minute back-off.
  - Title: `"Running short of storage"` (warning) or `"Storage almost full"` (urgent).
  - Body: `"<available> free on Macintosh HD. DevSpace found <reclaimable> you can review."` Drop the second sentence when reclaimable is nil.
  - Category `"storage"`, action `"open"` ("Open DevSpace"). Tapping opens the main window and calls `scan()`.
- App scenes:
  - `Window("DevSpace", id: "main")`, `MenuBarExtra` (icon reflects the level), and `Settings`.
  - The app delegate returns `false` from `applicationShouldTerminateAfterLastWindowClosed`.
  - The login item uses `SMAppService.mainApp.register()/unregister()`, guarded by `isAvailable`, and shows any error text in Settings.

- [ ] **Step 1: Failing tests:**
  - `settingsRoundTrip` (via `UserDefaults(suiteName: UUID().uuidString)`), `settingsDefaultsWhenMissing`, `intervalClamped` (1 → 5, 1000 → 240), `monitorStateRoundTrip`.
  - `concurrentChecksPostOnce`: `post` suspends on a gate (an `AsyncStream` the test releases). Start 3 `check` calls concurrently at 38 GB, then release → `post` was called exactly once, all 3 outcomes are equal, and `save` received one state with `lastWarningNotification` set.
  - `checkAfterInFlightFinishesRunsAgain`: after the first check completes, a new `check` runs a fresh evaluation (`readAvailable` called twice in total).
  - `failedPostRecordsPending`: `post` returns `.failure("denied")` → the saved state has `pendingLevel == .warning` and no `lastWarningNotification`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement. The menu bar shows free space, level, last check, Trash size, "Check now", "Open DevSpace", "Settings…", "Quit".
- [ ] **Step 4:** Run `swift test`. Expected: PASS. Then `swift run`: there is no crash, and Settings shows "Notifications and login item are available in the installed app".
- [ ] **Step 5: Manual check on the installed build** (`./scripts/build-app.sh && ./scripts/install-app.sh`):
  - **Deny** notifications first. Set the warning threshold above current free space, then click "Check now". Expected: no notification, and the menu bar shows "Notifications are off".
  - Turn notifications on in System Settings, then click "Check now". Expected: 1 notification now (the earlier failure did not use up the cool-down). Click again: none.
  - Click the notification. Expected: the window opens and rescans.
  - Toggle "Launch at login". Expected: DevSpace is listed in System Settings → General → Login Items. Log out and in: the menu bar icon appears.
- [ ] **Step 6:** README documents the menu bar, notifications and login item. AGENTS.md safety rules add: "Scheduled runs may scan and notify but must never move items to Trash."
- [ ] **Step 7:** Commit `feat: scheduled storage monitoring with notifications and menu bar`.

---

## Phase 3: Smarter discovery

### Task 10: Overlap rules and new categories

**Files:**

- Create: `Sources/DevSpaceCore/TargetSet.swift`
- Modify: `CleanupModels.swift` (new categories), `ScanService.swift`, `CleanerViewModel.swift`, `ContentView.swift`
- Test: `Tests/DevSpaceCoreTests/TargetSetTests.swift`

**Interfaces:**

- New `CleanupCategory` cases (with icon and color): `.projects` ("Project build output", `folder.badge.gearshape`, brown), `.apps` ("Unused apps", `app.dashed`, gray), `.largeFiles` ("Large files", `doc.fill`, purple), `.cloud` ("Cloud drives", `icloud`, blue).
- Produces: `public enum TargetSet { public static func merge(_ targets: [CleanupTarget]) -> [CleanupTarget]; public static func ancestor(of: ScannedTarget, in: [ScannedTarget]) -> ScannedTarget?; public static func effective(_ selected: [ScannedTarget]) -> [ScannedTarget]; public static func covered(selected: [ScannedTarget], all: [ScannedTarget]) -> [ScannedTarget]; public static func totalBytes(_ items: [ScannedTarget]) -> Int64 }`, and `public enum InUseProbe { public static func openUnityProjects(under dirs: [URL], maxDepth: Int = 4, maxEntries: Int = 5_000, isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume) -> ProbeResult }` with `public struct ProbeResult: Sendable, Equatable { public var openProjects: [String]; public var incomplete: [URL] }`
- Rules:
  - **Same path:** paths are compared via `standardizedFileURL.path`, and targets are merged. The source order decides which title and explanation win: built-in defaults, then temp artifacts, expanded children, projects, apps, large files. Safety is `reviewRequired` if any source says so. `defaultSelected` is true only if all sources say so. `relatedBundleIDPrefixes` and `inUseChecks` are both the union (de-duplicated). No source's check is ever dropped.
  - **Ancestor:** B is inside A when A's path components are a strict prefix of B's (so `/a/b` is not inside `/a/bc`). Both stay listed.
  - **Effective selection** (what is moved): a selected item with a selected ancestor is dropped. `selectedBytes` and `NSWorkspace.recycle` use `effective(selection)`.
  - **Covered set** (what is warned about): every listed item that is selected **or** lies inside a selected item, whether or not it is ticked itself. `RunningAppMatcher.warnings`, the in-use checks, and the count "includes N review-required items" in the confirmation all use `covered(…)`. Descendant warnings are never lost just because only the ancestor is moved.
  - **Unlisted contents:** for each directory in `effective(selection)`, `InUseProbe.openUnityProjects` looks (bounded by depth and entries, no symlinks) for `*/Temp/UnityLockfile` and adds "Unity project <name> is open". This catches a Unity project inside a Downloads folder that no scanner listed.
  - **Incomplete checks are shown, not hidden.** A directory goes into `incomplete` when the probe hits `maxDepth` with subfolders left, hits `maxEntries`, gets a read error from the enumerator's error handler, or meets another volume. For each one, the confirmation shows `"Couldn't fully check <title> for open projects. Quit Unity before continuing."`, and the button reads "Move Anyway".
  - `totalBytes` ("Found X") counts only items with no listed ancestor, and **counts each `InodeKey` once across those items**: it subtracts `(k - 1) × size` for an inode found in `k > 1` of them. The selected total uses the same rule over `effective(selection)`. If any counted item has `sharedInodesTruncated`, the total is shown as `"About X"` with help text `"May be over-counted: too many hard-linked files to check."`
  - **UI:** an item whose ancestor is selected shows a checked, disabled checkbox and the caption `Included in <ancestor title>`. Clicking the caption reveals the ancestor in Finder (Task 6).
- `ScanService.run()` applies `merge` before measuring.

- [ ] **Step 1: Failing tests:**
  - `samePathMergedOnce`.
  - `mergedSafetyIsStricter`: regenerable + reviewRequired → reviewRequired, unselected.
  - `siblingPrefixIsNotAncestor`: `/x/a` vs `/x/ab`.
  - `effectiveDropsDescendants`: selected `/d` and `/d/f.dmg` → `[/d]`.
  - `effectiveKeepsDescendantWhenAncestorUnselected`.
  - `totalCountsOutermostOnly`: `/d` (10 MB containing `/d/f` 4 MB) → 10 MB.
  - `hardLinkAcrossItemsCountedOnce`: `/a` and `/b` each hold a hard link to the same 1 MB file (real fixture, measured via `DiskScanner`) → `totalBytes < 2_000_000 + 100_000`, while each row still shows `>= 1_000_000`.
  - `truncatedSharedInodesMarksTotalApproximate`.
  - `coveredKeepsDescendantMetadata`: `/Downloads/Pack` selected; listed but unticked `/Downloads/Pack/Game/Library` with Unity prefixes and `inUseChecks` → `covered` contains it. `RunningAppMatcher.warnings(for: covered…)` with Unity running → `["Unity"]`, while `effective` is `[/Downloads/Pack]` only.
  - `coveredCountsReviewRequiredDescendants`.
  - `probeFindsUnlistedOpenUnityProject`: fixture `Pack/Game/Temp/UnityLockfile` → `openProjects == ["Unity project Game is open"]`, `incomplete == []`.
  - `probeDepthLimitReportsIncomplete`: a tree deeper than `maxDepth: 2` → `incomplete == [Pack]`.
  - `probeEntryLimitReportsIncomplete`: `maxEntries: 3` with 10 files → `incomplete == [Pack]`.
  - `probeReadErrorReportsIncomplete`: a subfolder with permissions `000` → `incomplete == [Pack]` (restore the permissions in `defer`).
  - `mergedUnityTargetKeepsInUseCheck`: the same `Library` path from a project source (with `.unityProjectOpen(root)`) and a large-file source (no checks) → one merged target whose `inUseChecks == [.unityProjectOpen(root)]`, with `reviewRequired` safety from the stricter source.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement and wire.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: path overlap rules for totals and cleanup`.

### Task 11: Project build output

**Files:**

- Create: `Sources/DevSpaceCore/Discovery/ProjectArtifactScanner.swift`
- Modify: `ScanService.swift`, `SettingsView.swift` (project roots list), `AGENTS.md`
- Test: `Tests/DevSpaceCoreTests/ProjectArtifactScannerTests.swift`

**Interfaces:**

- Produces: `public struct ProjectArtifactScanner { public init(roots: [URL], maxDepth: Int = 6, staleDays: Int = 30, now: Date = .now, isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume); public func scan() -> [CleanupTarget] }`. The roots are `MonitorSettings.projectRoots`. If those are empty, the defaults are those of `~/Git`, `~/Projects`, `~/Developer`, `~/Documents/GitHub` that exist.
- Detection. A project is the directory with the marker, and artifact paths are relative to it.

| Kind | Marker(s) | Regenerable (may be selected when stale) | Review required, never selected |
| --- | --- | --- | --- |
| Unity | `Assets/` + `ProjectSettings/` | `Library`, `Temp`, `Obj`, `Logs` | `Builds` |
| Node | `package.json` | `node_modules`, `.next` | `dist`, `build`, `out` |
| SwiftPM / Xcode | `Package.swift` / `*.xcodeproj` | `.build` | `build` |
| Gradle | `build.gradle(.kts)` | `.gradle` | `build` |
| Rust | `Cargo.toml` | `target` | none |
| .NET (not inside Unity) | `*.csproj` | none | `bin`, `obj` |

- **Activity.** `lastActive` is the newest of `.git/HEAD`, `.git/index`, the marker files, and the artifact's own recursive `lastModified` (from Task 2), so a recently used `Library` counts as active. A regenerable artifact gets `defaultSelected = lastActive older than staleDays`. A review-required artifact is always `false`. **If the artifact's measurement is incomplete** (`isComplete == false`, Task 2), its newest date is unknown, so it stays unselected; `ScanService` enforces this for every item.
- **Target fields.**
  - id `"project:<artifactPath>"`, title `"<ProjectName> · <Artifact>"`, category `.projects`, `absolutePath` set.
  - `relatedBundleIDPrefixes`: Unity → Unity; SwiftPM/Xcode → Xcode; Gradle → Android Studio and JetBrains; Node/Rust/.NET → VS Code, Cursor and JetBrains.
  - Unity artifacts get `inUseChecks: [.unityProjectOpen(projectRoot)]`.
  - The explanation names the cost. Unity Library: `"Unity re-imports all assets the next time the project opens (10–60 minutes for large projects). Project files are untouched. Last active <relative date>."` Review-required ones: `"May contain builds you still need. Check before moving to Trash."`
- **Traversal.**
  - Don't follow symlinks.
  - **Keep descending into project directories** (monorepos and nested projects). Skip descendants only of artifact directories, `.git`, packages, and hidden directories.
  - Stop at `maxDepth`. Skip any directory where `isOnBootVolume` is false.

- [ ] **Step 1: Failing tests:**
  - `findsUnityLibrary`: `.regenerable`, prefixes contain `com.unity3d.UnityEditor`, `inUseChecks == [.unityProjectOpen(root)]`.
  - `staleRegenerableSelected`: marker and Library 40 days old → `true`. `recentLibraryKeepsProjectActive`: marker 40 days, `Library/x` touched today → `false`.
  - `unreadableStaleLibraryNotSelected` (via `ScanService`): marker and Library 40 days old, with a `000` subfolder inside Library → `defaultSelected == false`.
  - `unityBuildsNeverSelected`: 400 days old → `.reviewRequired`, `false`.
  - `genericBuildAndDistReviewRequired`: Node `dist`, Gradle `build`, .NET `bin` → `.reviewRequired`, `false`.
  - `nestedMonorepoProjectsFound`: `repo/package.json` + `repo/node_modules`, `repo/packages/web/package.json` + `repo/packages/web/node_modules` → 2 targets.
  - `unityInsideNodeRepo`: `repo/package.json`, `repo/Game/Assets`, `repo/Game/ProjectSettings`, `repo/Game/Library` → Library found.
  - `doesNotDescendIntoArtifacts`: a `package.json` inside `node_modules/pkg` with its own `node_modules` → not reported.
  - `symlinkLoopTerminates`.
  - `skipsOtherVolumes`.
  - `respectsMaxDepth`.
  - `csprojInsideUnityIgnored`.
  - **Activity after the scan** (in `RunningAppMatcherTests`): `projectOpenedAfterScanWarns`. Scan the fixture first, then create `Game/Temp/UnityLockfile`. `warnings(for: [libraryTarget], running: [])` then contains `"Unity project Game is open"`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement with `FileManager.enumerator(... options: [.skipsPackageDescendants])`, calling `skipDescendants()` only for artifact directories, `.git` and hidden directories. Wire it into `ScanService.extraSources`.
- [ ] **Step 4:** Run `swift test`. Expected: PASS. In the installed app, scan `~/Git`: the Unity `Library` folders under `Wizantix/` appear, and a project opened today is unselected.
- [ ] **Step 5:** Add an AGENTS.md rule: "Project artifact discovery is limited to configured project roots on the boot volume and to the artifact names in ProjectArtifactScanner. Generic build/dist/bin/obj/out and Unity Builds are review-required and never preselected. Never offer a project's source folders."
- [ ] **Step 6:** Commit `feat: discover build output in stale projects`.

### Task 12: Unused apps and large old files

**Files:**

- Create: `Sources/DevSpaceCore/Discovery/UnusedAppScanner.swift`, `Discovery/LargeFileScanner.swift`
- Modify: `ScanService.swift`
- Test: `UnusedAppScannerTests.swift`, `LargeFileScannerTests.swift`

**Interfaces:**

- Produces: `public struct UnusedAppScanner { public init(directories: [URL] = [/Applications, ~/Applications], minimumIdleDays: Int = 90, minimumBytes: Int64 = 200_000_000, now: Date = .now, lastUsed: @escaping @Sendable (URL) -> Date? = UnusedAppScanner.spotlightLastUsed, runningBundleIDs: Set<String> = [], isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume); public func scan() -> [CleanupTarget] }`.
  - `spotlightLastUsed` reads `kMDItemLastUsedDate` via `MDItemCreateWithURL`/`MDItemCopyAttribute`.
  - Skipped: `com.apple.*` bundle ids (except `com.apple.dt.Xcode`), running apps, and apps with no last-used date.
  - Targets: `.apps`, `.reviewRequired`, unselected, `relatedBundleIDPrefixes = [the app's bundle id]`. Explanation: `"Not opened since <date>. Moving it to Trash does not remove its settings or data in ~/Library."`
- Produces: `public struct LargeFileScanner { public init(roots: [URL] = [~/Downloads, ~/Desktop, ~/Documents, ~/Movies], excluding: [URL] = [], minimumBytes: Int64 = 1_000_000_000, minimumIdleDays: Int = 90, installerMinimumBytes: Int64 = 100_000_000, now: Date = .now, isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume); public func scan() -> [CleanupTarget] }`. It skips any directory or file failing `isOnBootVolume`, for example an external disk mounted or symlinked inside `~/Documents`.
  - Flags files ≥ `minimumBytes` whose access **and** modification dates are older than `minimumIdleDays`.
  - Also flags `.dmg`, `.pkg`, `.zip`, `.xip`, `.iso` in `~/Downloads` ≥ `installerMinimumBytes`, at any age.
  - Does not descend into packages, `~/Library`, `CloudStorage`, `Mobile Documents`, or `excluding` (the app passes the project roots).
  - Targets: `.largeFiles`, `.reviewRequired`, unselected. Overlap with Downloads children is resolved by `TargetSet` (Task 10).

- [ ] **Step 1: Failing tests:**
  - `unusedAppFlaggedAfter90Days`, `recentAppIgnored`, `unknownLastUsedIgnored`, `appleAppSkipped`, `runningAppSkipped`, `smallAppIgnored`.
  - `oldLargeFileFlagged`, `recentLargeFileIgnored`, `installerInDownloadsFlaggedRegardlessOfAge`, `skipsCloudStorageAndPackages`, `excludedRootsSkipped`, `largeFilesSkipOtherVolumes` (`isOnBootVolume` false for one subfolder → its big file is not reported), `appsSkipOtherVolumes`.
  - `downloadsChildAndLargeFileMergeToOne` (via `ScanService`, end-to-end) → one item, `.reviewRequired`.
  - Use thresholds lowered to fixture scale (e.g. 1 MB).
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement and wire.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: discover unused apps and large old files`.

### Task 13: Report-only insights

**Files:** Create `Sources/DevSpaceCore/Discovery/Insights.swift`. Modify `ScanService.swift`, `ContentView.swift`. Test `InsightsTests.swift`.

**Interfaces:**

- Produces: `public struct Insight: Identifiable, Sendable, Equatable { id: String; title: String; detail: String; bytes: Int64?; command: String?; previewCommand: String?; warning: String? }`. These are shown in a collapsible "Other things using space" section. **DevSpace never runs these commands.**
  - The `warning` is shown in orange **above** the command, always visible, not in a tooltip.
  - "Copy command" for an insight with a warning first shows a confirmation sheet with the warning text and the buttons "Copy Preview Command" (when `previewCommand` exists), "Copy Command", and "Cancel".
- Produces: `public enum InsightProvider { public static func simulatorRuntimes(json: Data) -> [Insight]; public static func trash(_ size: TrashSize) -> Insight? }`.
  - The app runs `xcrun simctl runtime list -j` (read-only, `Process`, 10 s timeout).
  - **Per runtime:** command `xcrun simctl runtime delete <identifier>`, previewCommand `xcrun simctl runtime delete <identifier> --dry-run`. Warning: `"Permanently deletes this simulator runtime — it does not go to Trash. Any simulator running on it is shut down first. Simulators that use it stop working until you download the runtime again in Xcode › Settings › Components."`
  - **One "unavailable devices" insight:** command `xcrun simctl delete unavailable`, no preview command (simctl has no dry run for it). Warning: `"Permanently deletes every simulator device that your current Xcode can't run, including its installed apps, data and settings. This can't be undone."` Its detail lists the device names and their runtimes from `xcrun simctl list devices unavailable -j`, so you can see what would go.
  - `trash` returns an insight when bytes ≥ 1 GB.

- [ ] **Step 1: Failing tests:** `parsesSimctlRuntimeJSON` (fixture with 2 runtimes → 2 + 1 insights with the fixture's sizes and ids), `runtimeInsightHasDryRunAndWarning` (`previewCommand` ends with `--dry-run`, and the warning contains "Permanently deletes" and "shut down"), `unavailableInsightListsDevices` (fixture with 2 unavailable devices → the detail names both, and the warning contains "including its installed apps, data and settings"), `malformedJSONGivesEmpty`, `smallTrashNoInsight`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement and render.
- [ ] **Step 4:** Run `swift test`. Expected: PASS. In the installed app, the iOS 18.6 simulator runtime appears.
- [ ] **Step 5:** Commit `feat: report-only insights for simulator runtimes and Trash`.

---

## Phase 4: Google Drive and iCloud Drive report

### Task 14: Cloud file status, report and fail-closed eviction

**Files:**

- Create: `Sources/DevSpaceCore/Cloud/CloudFileStatus.swift`, `Cloud/CloudStorageScanner.swift`, `Sources/DevSpace/CloudReportView.swift`
- Modify: `ContentView.swift` (segmented "Cleanup" | "Cloud drives"), `ScanService.swift` (stale-domain targets), `README.md`, `AGENTS.md`
- Test: `Tests/DevSpaceCoreTests/CloudStorageScannerTests.swift`

**Interfaces:**

- Produces: `public enum UploadState: Sendable, Equatable { case uploaded, pending, unknown }` and `public enum CloudFileStatus: Sendable, Equatable { case onlineOnly(logicalBytes: Int64), downloaded(localBytes: Int64, upload: UploadState) }`, with `var isEvictable: Bool { self == .downloaded(_, .uploaded) }`.
- Produces: `public enum CloudStatusRead: Sendable, Equatable { case notCloud(localBytes: Int64), cloud(CloudFileStatus), unreadable(reason: String) }` and `public enum CloudStatusReader { public static func status(of url: URL) -> CloudStatusRead }`.
  - **`notCloud` is confirmed absence only:** `resourceValues(forKeys:)` succeeded, `isUbiquitousItem == false`, every ubiquitous key is nil, and `SF_DATALESS` is clear. Its `localBytes` comes from the same read.
  - **`unreadable`** covers everything else that isn't a clear answer: `resourceValues` threw, `lstat` failed, or `isUbiquitousItem` is nil. It never falls back to `notCloud`.
  - **onlineOnly:** `ubiquitousItemDownloadingStatus == .notDownloaded`, **or** `stat().st_flags & SF_DATALESS (0x40000000) != 0`.
  - Otherwise **downloaded**, with upload state:
    - `pending` when `isUploaded == false` or `isUploading == true`.
    - `uploaded` only when both values are present and `isUploaded == true` **and** `isUploading == false`.
    - `unknown` in every other case, including either value missing. This is expected for many Google Drive files, and **it fails closed**.
  - The decision lives in a pure function `public static func classify(downloading: URLUbiquitousItemDownloadingStatus?, isUploaded: Bool?, isUploading: Bool?, isDataless: Bool, logicalBytes: Int64, localBytes: Int64) -> CloudFileStatus`, so it can be tested without real cloud files. `status(of:)` only reads the values and calls it.
  - There is no nil result. The scanner and evictor switch over all three cases.
- Produces: `public struct CloudProvider: Sendable, Equatable { name: String; root: URL; hasDatedSuffix: Bool }` and `public static func discoverProviders(home: URL) -> [CloudProvider]`.
  - Covers each directory in `~/Library/CloudStorage` (name = prefix before `-`), plus `~/Library/Mobile Documents/com~apple~CloudDocs` as "iCloud Drive".
  - `hasDatedSuffix` is true when the name ends with `" (dd-MM-yyyy HH:mm)"`. **That alone does not prove the folder is stale.** DevSpace can't ask Google Drive which domains are live (only the provider's own app can list them), so:
    - **Live-looking:** any file inside reports cloud metadata (a downloading status, upload keys, or `SF_DATALESS`), or any file is `.unreadable`, or any enumeration error occurs. The folder is shown in the report only, as "Possibly old sign-in folder — still connected to Google Drive". **No Trash target.** Use Google Drive's own settings to remove it.
    - **Every file is `.notCloud` (confirmed), with no `.unreadable` file and no enumeration error:** a `.cloud`, `.reviewRequired`, unselected cleanup target titled `"Possibly old Google Drive folder · <name>"` (explanation below).
- Produces: `public struct CloudEnumeration: Sendable { public var files: [URL]; public var errors: [URL] }` and `public typealias CloudEnumerate = @Sendable (URL) -> CloudEnumeration`. The default walks with `FileManager.enumerator` (no symlinks, no file contents), and its `errorHandler` appends to `errors` and continues.
- Produces: `public struct CloudStorageScanner { public init(providers: [CloudProvider], status: @escaping @Sendable (URL) -> CloudStatusRead = CloudStatusReader.status, enumerate: @escaping CloudEnumerate = CloudStorageScanner.defaultEnumerate); public func scan() -> [CloudProviderReport] }`. The report gains `unreadableCount` (enumeration errors) and shows it on the card.
- Produces: `public struct CloudProviderReport: Sendable`:

  | Field | Meaning |
  | --- | --- |
  | `provider` | The provider this report covers |
  | `localBytes` | Everything using space on this Mac: downloaded cloud files **plus** `notCloud` files **plus** the `lstat` size of `unreadable` files when `lstat` works |
  | `localCount` | Number of files counted in `localBytes` |
  | `evictableBytes` | Downloaded files that are uploaded only |
  | `onlineOnlyBytes`, `onlineOnlyCount` | Files not on this Mac |
  | `pendingCount`, `unknownCount` | Downloaded files still uploading, or with unknown upload state |
  | `notCloudBytes`, `notCloudCount` | Local files with confirmed no cloud metadata |
  | `unreadableCount` | Files whose status couldn't be read, plus enumeration errors. The card shows `"<n> items couldn't be checked"` |
  | `folders: [CloudFolderSummary]` | Top 20 by `localBytes`, two levels deep |
  | `largestLocalFiles: [CloudFileEntry]` | Top 50 |

  - `CloudFolderSummary { url; localBytes; blockingCount; evictableCount }`, where `blockingCount` counts descendants that are `pending` or `unknown`, are **`.unreadable`**, or **couldn't be enumerated**. **`onlineOnly` and `notCloud` files are neither blockers nor candidates**: there is nothing to evict in them, and leaving them in place loses nothing.
  - `CloudFileEntry { url; status }`.
  - Enumeration reads metadata only and never opens file contents.
- Produces: `public enum CloudEvictor { public static func evict(_ urls: [URL], status: (URL) -> CloudStatusRead, enumerate: CloudEnumerate = CloudStorageScanner.defaultEnumerate, evict: (URL) throws -> Void = FileManager.default.evictUbiquitousItem(at:)) -> CloudEvictionResult }`.
  - **Folders are all-or-nothing.** A folder is expanded to its files, and every file's status is read first. **Candidates are the `.cloud(.downloaded(_, .uploaded))` files only.** `onlineOnly` and `notCloud` files are left out (counted in the result as `alreadyOnlineOnly` / `notCloud`), and never stop the folder. If any file is pending, unknown or `.unreadable`, or **the enumeration reported any error**, the whole folder is returned as `skipped` ("<n> files not confirmed uploaded" / "<n> items couldn't be read"), and nothing in it is evicted. A folder with zero candidates is returned as `skipped` ("Nothing downloaded here").
  - **Each candidate's status is re-read immediately before eviction.** Still uploaded → evict. **Now `onlineOnly` → counted as done** (something else already removed the download), and the folder continues. Anything else (pending, unknown, `.unreadable`, `notCloud`) → that file is skipped and, for a folder, the remaining files are skipped too. Files already evicted stay evicted, which is harmless because the cloud copy is kept.
  - A single file that isn't evictable is returned as `skipped` with a reason.
  - `CloudEvictionResult { evicted: [URL]; alreadyOnlineOnly: Int; notCloud: Int; skipped: [(URL, reason: String)]; failed: [(URL, Error)] }`.
- UI:
  - One card per provider: "12.4 GB on this Mac · 9.1 GB can be freed · 3,201 files online-only · 2 waiting to upload · 140 upload state unknown". Each card expands to folders and the largest files.
  - "Remove download" is shown only for evictable files, and for folders with `blockingCount == 0`. Blocked rows show "Waiting to upload" or "Upload state unknown — use Finder → Remove Download".
  - Every folder and file row has the same **Reveal in Finder** button and context menu as `CleanupRow` (Task 6). Revealing an online-only file only selects it and does not download it.
  - A possibly-old folder that qualifies for a Trash target (see `hasDatedSuffix` above) gets the explanation `"Looks like a folder left from an earlier Google Drive sign-in, but DevSpace can't confirm Google Drive no longer uses it. If it is still connected, moving it to Trash may remove these files from Google Drive too. It may also hold files that never uploaded. Open it, and check Google Drive › Settings, before moving it to Trash."`
- **Eviction spike (Step 3) uses disposable files only.** Create `DevSpace-eviction-test-<uuid>.txt` in the Google Drive and iCloud Drive roots and wait until each reports uploaded. Then read the status, evict, and confirm it becomes dataless. Finally move the test file to Trash. Never touch existing user files. If Google Drive never reports `uploaded`, Google Drive files stay `unknown` and the UI shows the Finder instruction.

- [ ] **Step 1: Failing tests** (inject `status:` and `evict:`; a nil-status fixture now means `.unreadable(reason:)`):
  - `aggregatesPerProvider`.
  - `unknownUploadStateNotEvictable`: `.downloaded(1 MB, .unknown).isEvictable == false`, it counts in `localBytes` but not `evictableBytes`.
  - `pendingNotEvictable`.
  - `folderWithBlockedDescendantBlocked`: a folder with 3 uploaded files and 1 unknown → `blockingCount == 1`.
  - `evictorRechecksStatus`: uploaded at scan time but pending at eviction time → skipped, `evict` never called.
  - `evictorRefusesFolderWithBlockedDescendant`: a folder with 2 uploaded files and 1 unknown → `evicted == []`, the folder is in `skipped`, and `evict` is never called.
  - `evictorEvictsFullyUploadedFolder`: 3 uploaded files → 3 evicted.
  - `evictorStopsFolderWhenStatusChangesMidway`: the 2nd file turns pending at re-check → 1 evicted, the rest skipped.
  - `classifyRequiresBothUploadKeys`: `classify(isUploaded: true, isUploading: nil)` → `.downloaded(_, .unknown)`. `(true, false)` → `.uploaded`. `(nil, false)` → `.unknown`. `(false, nil)` → `.pending`. `(true, true)` → `.pending`.
  - `classifyDatalessIsOnlineOnly`.
  - `datedSuffixDetected`: `"GoogleDrive-x (01-03-2026 09:08)"` → `hasDatedSuffix == true`. `"GoogleDrive-x"` → `false`.
  - `datedFolderWithCloudMetadataGetsNoTrashTarget`: a dated folder where one file reports `.downloaded(_, .uploaded)` → report-only, no cleanup target.
  - `datedFolderWithEnumerationErrorGetsNoTrashTarget`.
  - `datedPlainFolderGetsReviewRequiredTarget`: no cloud metadata and no errors → one `.reviewRequired`, unselected target whose title starts with "Possibly old".
  - `unreadableStatusInFolderBlocks`: a folder with 2 uploaded files and 1 `.unreadable` → `blockingCount == 1`, and the evictor skips the folder with `evict` never called.
  - `mixedFolderEvictsOnlyDownloaded`: a folder with 2 uploaded, 2 `onlineOnly` and 1 `notCloud` → `blockingCount == 0`, `evictableCount == 2`, `evict` called exactly for the 2 uploaded files, `alreadyOnlineOnly == 2`, `notCloud == 1`, folder not in `skipped`.
  - `fileTurnedOnlineOnlyAtRecheckIsDone`: a folder with 3 uploaded files where the 2nd is `onlineOnly` at re-check → `evict` called for the 1st and 3rd, nothing skipped.
  - `onlineOnlyFolderHasNothingToEvict`: all files `onlineOnly` → skipped with "Nothing downloaded here", `evict` never called.
  - `enumerationErrorBlocksFolder`: injected `enumerate` returns 2 uploaded files plus `errors: [x]` → `blockingCount >= 1`, the folder is skipped, and `evict` is never called.
  - `unreadableOnRecheckSkips`: a single uploaded file that is `.unreadable` at re-check → skipped.
  - `discoversICloudDrive`.
  - `notCloudFilesCountAsLocal`: 2 `.notCloud(localBytes: 1 MB)` files → `localBytes >= 2 MB`, `notCloudCount == 2`, `evictableBytes == 0`.
  - `unreadableFilesCountedAndShown`: 1 `.unreadable` file → `unreadableCount == 1`, and its `lstat` size is in `localBytes` when the fixture file exists.
  - `datedFolderWithUnreadableFileGetsNoTrashTarget`: a dated folder with 3 `.notCloud` and 1 `.unreadable` → report-only, no cleanup target.
  - `readerNeverReportsNotCloudOnError`: `status(of:)` on a path that doesn't exist → `.unreadable`, not `.notCloud`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3: Spike (throwaway, scratchpad, not committed)** as described above. Record the results in the branch summary.
- [ ] **Step 4:** Implement the reader, scanner, evictor and UI per the spike results.
- [ ] **Step 5:** Run `swift test`. Expected: PASS. In the installed app, provider totals match Finder's "Get Info" within 5%.
- [ ] **Step 6:** AGENTS.md safety rules: "Cloud eviction is the only non-Trash action. It is per-file, user-initiated, re-checks status immediately before evicting, never evicts files whose upload state is pending or unknown, and refuses a whole folder if any downloaded file in it is not confirmed uploaded, any file has unreadable metadata, or anything could not be enumerated. Online-only files are skipped, not counted as blockers. A metadata read failure is never treated as 'not a cloud file'. A dated Google Drive folder is never called stale. At most it is “possibly old”, review-required, and only when no cloud metadata is found in it." README documents the cloud report.
- [ ] **Step 7:** Commit `feat: Google Drive and iCloud Drive local-storage report with fail-closed eviction`.

---

## Done criteria

- All 14 tasks are committed on `storage-assistant`, and the verification command in Global Constraints passes.
- The installed `/Applications/DevSpace.app` is signed, runs at login, sits in the menu bar, and notifies once when free space drops below 40 GB, and again after a recovery and a new drop.
- A scan of this Mac lists stale Unity `Library` folders (stale ones preselected, generic build output not), unused apps, large old files, simulator-runtime insights, and per-provider cloud usage, with no double-counted bytes.
