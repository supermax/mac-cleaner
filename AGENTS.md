# DevSpace contributor guide

## Purpose

DevSpace is a local, native macOS cleanup assistant for game-development machines. It discovers reclaimable developer storage, explains what each item contains, and sends only user-selected items to Trash.

## Architecture

- `Sources/DevSpaceCore/` is a testable library with no UI code:
  - `CleanupModels.swift` defines cleanup targets and their safety classification.
  - `DiskScanner.swift` measures on-disk allocated size.
  - `StoragePressure.swift` holds the free-space thresholds and levels.
- `Sources/DevSpace/` is the SwiftUI app. `ContentView.swift` owns scanning, selection, running-app warnings, and cleanup UI.
- `Tests/DevSpaceCoreTests/` holds Swift Testing tests for the core library (`swift test`).
- `Resources/` contains the app icon and bundle metadata.
- `scripts/build-app.sh` creates and signs `dist/DevSpace.app`. `scripts/install-app.sh` installs it; `scripts/test-install.sh` tests the installer.

## Safety rules

- Never add a broad cleanup target for a system directory, `/private/var/folders`, `Library/Application Support`, or a whole home directory.
- Targets that may remove user data, VM disks, Docker data, simulator state, archives, or exports must be `reviewRequired` and unselected by default.
- Regenerable caches may default to selected, but their description must explain what is recreated and the expected cost (download/build time).
- Keep cleanup reversible: use `NSWorkspace.shared.recycle`; do not introduce permanent deletion.
- Detect relevant running applications before cleanup and preserve the explicit confirmation dialog.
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
