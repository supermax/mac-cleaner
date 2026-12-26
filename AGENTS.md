# DevSpace contributor guide

## Purpose

DevSpace is a local, native macOS cleanup assistant for game-development machines. It discovers reclaimable developer storage, explains what each item contains, and sends only user-selected items to Trash.

## Architecture

- `Sources/DevSpaceCore/` is a testable library with no UI code:
  - `CleanupModels.swift` defines cleanup targets and their safety classification.
  - `DiskScanner.swift` measures on-disk allocated size.
  - `StoragePressure.swift` holds the free-space thresholds and levels.
  - `MonitorPolicy.swift` decides when to notify (hysteresis, cooldowns, retry after a failed post). `MonitorRunner.swift` runs one check at a time. `MonitorSettings.swift` persists settings and monitor state.
  - `ScanService.swift`, `SelectionReconciler.swift`, `RunningAppMatcher.swift`, `VolumeFilter.swift` and `FinderReveal.swift` cover scanning, selection after a rescan, running-app warnings, the boot-volume guard, and Reveal in Finder.
- `Sources/DevSpace/` is the SwiftUI app: `CleanerViewModel.swift` (scan, selection, cleanup), `ContentView.swift` (window UI), `StorageMonitor.swift` + `NotificationService.swift` (background checks and alerts), `MenuBarView.swift`, `SettingsView.swift`.
- `Tests/DevSpaceCoreTests/` holds Swift Testing tests for the core library (`swift test`).
- `Resources/` contains the app icon and bundle metadata.
- `scripts/build-app.sh` creates and signs `dist/DevSpace.app`. `scripts/install-app.sh` installs it; `scripts/test-install.sh` tests the installer.

## Safety rules

- Never add a broad cleanup target for a system directory, `/private/var/folders`, `Library/Application Support`, or a whole home directory.
- Targets that may remove user data, VM disks, Docker data, simulator state, archives, or exports must be `reviewRequired` and unselected by default.
- Regenerable caches may default to selected, but their description must explain what is recreated and the expected cost (download/build time).
- Keep cleanup reversible: use `NSWorkspace.shared.recycle`; do not introduce permanent deletion.
- Detect relevant running applications before cleanup and preserve the explicit confirmation dialog.
- Scheduled runs may scan and notify but must never move items to Trash.
- Project artifact discovery is limited to configured project roots on the boot volume (never the disk root, a system folder, the home folder or its parents, or ~/Library) and to the artifact names in ProjectArtifactScanner. Generic build/dist/bin/obj/out and Unity Builds are review-required and never preselected. Never offer a project's source folders.
- Temporary build-artifact discovery must stay narrowly scoped to known Unity/Xcode outputs inside the current user's temporary directory.

## Verification

```bash
swift build
swift test
./scripts/build-app.sh
codesign --verify --deep --strict --verbose=2 dist/DevSpace.app
./scripts/test-install.sh
```

For local work, install with `./scripts/install-app.sh`, which replaces `/Applications/DevSpace.app` safely and opens it. Behavior that needs an app bundle (notifications, login item) is verified only on that installed copy.
