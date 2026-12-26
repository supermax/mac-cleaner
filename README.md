# DevSpace

DevSpace is a local, native macOS cleanup app for game developers. It discovers reclaimable developer storage, explains what is safe to regenerate, and moves only explicitly selected items to macOS Trash.

<img src="Resources/DevSpaceIcon.svg" alt="DevSpace icon" width="400">

## What it checks

- Xcode derived data, device-support files, documentation caches, simulator data, archives, test results, and Unity iOS export artifacts.
- Unity, Android/Gradle, Docker, JetBrains, VS Code, and browser caches.
- npm, Yarn, pnpm, NuGet, CocoaPods, SwiftPM, Cargo, pip, Go, and Homebrew caches.
- Optional Docker, virtual-machine, emulator, and archive locations as **Review required** items.
- The total size of your Downloads folder, shown for information only. DevSpace never moves Downloads to Trash; review it in Finder.
- **Project build output** in your project folders (default `~/Git`, `~/Projects`, `~/Developer`, `~/Documents/GitHub`; change them in Settings): Unity `Library`/`Temp`/`obj`/`Logs`, `node_modules`, `.next`, `.build`, `.gradle`, Rust `target`. Items are ticked only when the project hasn't been touched for 30 days. Generic `build`, `dist`, `bin`, `obj`, `out` and Unity `Builds` are **Review required** and never ticked.
- **Unused apps** (not opened for 90 days, over 200 MB, using Spotlight's "last opened" date) and **large old files** (over 1 GB, not opened or changed for 90 days) plus installers left in Downloads. All are **Review required**.
- **Other things using space**: simulator runtimes and unavailable simulators, with the `xcrun simctl` command you could run yourself. DevSpace never runs these commands.
- When one item is inside another, its size is counted once, and only the outer item is moved to Trash.
- **Cloud drives** tab: for Google Drive, iCloud Drive, OneDrive and other drives in `~/Library/CloudStorage`, how much is stored on this Mac, how much can be freed, and how many files are online-only, waiting to upload or of unknown upload state, with the largest folders and files. Click **Check Cloud Drives**; a large drive can take a few minutes. DevSpace reads sync status only and never opens or downloads files.
  - **Remove Download** keeps the file in the cloud and frees its space on this Mac; it downloads again when you open it. It's offered only for files confirmed uploaded, and for folders where every downloaded file is confirmed uploaded. Each file is re-checked right before its download is removed. This is the only action that doesn't use the Trash.
  - A Google Drive folder with a date in its name (left from an earlier sign-in) is listed as "possibly old". It's offered under Cleanup, as **Review required**, only when nothing in it has cloud metadata.

The list is grouped by category, largest first. You can group by safety or not at all, show only regenerable or review-required items, show only ticked items, and filter by name or path. Click a group's header to collapse it, or **Select** to tick everything in it. **Select all** acts on the items shown.

Green **Regenerable cache** items are safe to remove after closing their owning apps; the only cost is re-download or rebuild time. Orange **Review required** items can contain important state and are never selected automatically.

## Menu bar and low-storage alerts

DevSpace keeps running in the menu bar after you close its window. The menu shows free space, the storage level, the last check, and the Trash size, with **Check now**, **Open DevSpace** and **Settings…**.

- Free space is checked every 15 minutes (5–240, in Settings) and when the Mac wakes.
- You get a notification when free space drops below **40 GB** ("Running short of storage") or **20 GB** ("Storage almost full"). It repeats at most every 12 hours for a warning and every 2 hours when urgent. After you free space past the threshold by a 2 GB margin, a new drop notifies again.
- Once a day, a background scan updates how much reclaimable cache DevSpace found, which the notification mentions.
- Clicking a notification opens DevSpace and scans again.
- Scheduled checks only scan and notify. They never move anything to Trash.
- If notifications are off, the menu bar says so and links to System Settings › Notifications.
- **Launch at login** is in Settings.

Notifications and launch at login need the installed app (`./scripts/install-app.sh`); they are off under `swift run`.

## Run

```bash
swift run
```

To open it as a regular app from Xcode, open `Package.swift`, choose the **DevSpace** scheme, and Run.

## Install in Applications

```bash
./scripts/build-app.sh
./scripts/install-app.sh
```

`install-app.sh` checks the new build's signature, quits a running DevSpace (it never force-quits it), replaces `/Applications/DevSpace.app`, checks the installed copy, and opens it. The previous version is kept as `/Applications/.DevSpace.app.previous`. If any step fails, the previous app is put back.

The build is signed ad-hoc by default. Ad-hoc signatures change on every build, so macOS may ask again for notification permission and the login item after a rebuild. To avoid that, sign with your Apple Development identity:

```bash
DEVSPACE_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/build-app.sh
```

## Development

Requirements: macOS 14+ and Xcode/Swift 6.

| Task | Script | Make |
| --- | --- | --- |
| Build and sign `dist/DevSpace.app` | `./scripts/build-app.sh` | `make build` |
| Install to /Applications and open it | `./scripts/install-app.sh` (after building) | `make install` |
| Unit tests | `./scripts/test.sh` | `make test` |
| Everything CI checks: unit tests, app build, signature, installer tests | `./scripts/test.sh --all` | `make test-all` |
| Zip the app as `dist/DevSpace-<version>.zip` | `./scripts/package-app.sh [version]` | `make package` |

Set `DEVSPACE_SIGN_IDENTITY` to an "Apple Development" identity to sign with it instead of ad-hoc.

### GitHub Actions

Two workflows run on a manual start (**Run workflow** in the Actions tab), on every pull request into `main` (and each new push to it), on every push to `main` (including merged pull requests), and when a release is published:

- **Tests** (`.github/workflows/tests.yml`): everything `./scripts/test.sh --all` checks (unit tests, app build and signature, installer tests).
- **Build app** (`.github/workflows/build.yml`): builds and signs the app (ad-hoc), verifies it, and uploads the zip as a build artifact. For a release, the zip (named after the release tag, which must look like `v1.2.3`) is attached to the release by a separate job, the only one allowed to change releases.

Both use the runner's default Xcode.

See [AGENTS.md](AGENTS.md) for the project architecture and the safety rules contributors and coding agents must follow.

## Safety notes

- It scans only the explicit locations shown in the app, all below your home folder.
- Downloads, Xcode Archives, and emulator data are not selected by default.
- It doesn't use administrator privileges or delete files permanently.
- Quit Xcode, Unity, Android Studio, and simulators before moving their cache folders to Trash.
- The app checks for relevant running apps and warns before cleanup, but you should still quit active builds, package installs, Docker, browsers, and IDEs first.
- A restart is usually unnecessary. If a process had an open deleted file, quitting it—or restarting—releases that space.
