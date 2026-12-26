# DevSpace contributor guide

## Purpose

DevSpace is a local, native macOS cleanup assistant for game-development machines. It discovers reclaimable developer storage, explains what each item contains, and sends only user-selected items to Trash.

## Architecture

- `Sources/DevSpaceCore/` is a testable library with no UI code:
  - `CleanupModels.swift` defines cleanup targets and their safety classification.
  - `DiskScanner.swift` measures on-disk allocated size.
  - `StoragePressure.swift` holds the free-space thresholds and levels.
  - `MonitorPolicy.swift` decides when to notify (hysteresis, cooldowns, retry after a failed post). `MonitorRunner.swift` runs one check at a time. `MonitorSettings.swift` persists settings and monitor state.
  - `Cloud/` reads cloud file status (`CloudFileStatus.swift`), reports each cloud drive's local usage and removes downloads (`CloudStorageScanner.swift`).
  - `ScanService.swift`, `SelectionReconciler.swift`, `RunningAppMatcher.swift`, `VolumeFilter.swift` and `FinderReveal.swift` cover scanning, selection after a rescan, running-app warnings, the boot-volume guard, and Reveal in Finder.
- `Sources/DevSpace/` is the SwiftUI app: `CleanerViewModel.swift` (scan, selection, cleanup), `ContentView.swift` (window UI), `CloudReportView.swift` (Cloud drives tab), `StorageMonitor.swift` + `NotificationService.swift` (background checks and alerts), `MenuBarView.swift`, `SettingsView.swift`.
- `Tests/DevSpaceCoreTests/` holds Swift Testing tests for the core library (`swift test`).
- `Resources/` contains the app icon and bundle metadata.
- `scripts/build-app.sh` creates and signs `dist/DevSpace.app` (with `Resources/DevSpace.entitlements`). `scripts/install-app.sh` installs it; `scripts/test-install.sh` tests the installer; `scripts/test.sh [--all]` runs the checks; `scripts/package-app.sh` zips the app. The `Makefile` wraps these.
- `.github/workflows/tests.yml` and `build.yml` run on manual dispatch, pull requests into `main`, pushes to `main` and published releases.

## Safety rules

- Never add a broad cleanup target for a system directory, `/private/var/folders`, `Library/Application Support`, or a whole home directory.
- Targets that may remove user data, VM disks, Docker data, simulator state, archives, or exports must be `reviewRequired` and unselected by default.
- Regenerable caches may default to selected, but their description must explain what is recreated and the expected cost (download/build time).
- Keep cleanup reversible: use `NSWorkspace.shared.recycle`; do not introduce permanent deletion.
- Detect relevant running applications before cleanup and preserve the explicit confirmation dialog.
- Scheduled runs may scan and notify but must never move items to Trash.
- Project artifact discovery is limited to configured project roots on the boot volume (never the disk root, a system folder, the home folder or its parents, or ~/Library) and to the artifact names in ProjectArtifactScanner. Generic build/dist/bin/obj/out and Unity Builds are review-required and never preselected. Never offer a project's source folders.
- Temporary build-artifact discovery must stay narrowly scoped to known Unity/Xcode outputs inside the current user's temporary directory.
- Cloud eviction is the only non-Trash action. It is per-file, user-initiated, re-checks status immediately before evicting, never evicts files whose upload state is pending or unknown, and refuses a whole folder if any downloaded file in it is not confirmed uploaded, any file has unreadable metadata, or anything could not be enumerated. Online-only files are skipped, not counted as blockers. A metadata read failure is never treated as "not a cloud file" (a successful read with no cloud keys at all is). A dated Google Drive folder is never called stale. At most it is "possibly old", review-required, and only when no cloud metadata is found in it.

## Verification

```bash
./scripts/test.sh --all   # swift build, swift test, build-app, codesign verify, plutil lint, test-install
```

For local work, install with `./scripts/install-app.sh`, which replaces `/Applications/DevSpace.app` safely and opens it. Behavior that needs an app bundle (notifications, login item) is verified only on that installed copy.
