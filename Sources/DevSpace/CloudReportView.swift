import SwiftUI
import AppKit
import DevSpaceCore

/// The "Cloud drives" tab: how much of each cloud drive is stored on this Mac, and removing downloads
/// of files confirmed uploaded. Removing a download is the only DevSpace action that isn't a move to Trash.
@MainActor
final class CloudReportModel: ObservableObject {
    @Published var reports: [CloudProviderReport] = []
    @Published var isChecking = false
    @Published var isRemoving = false
    /// No action may start while a check or a removal is running.
    var isBusy: Bool { isChecking || isRemoving }
    @Published var hasChecked = false
    @Published var message: String?
    @Published var pendingRemoval: [URL] = []
    @Published var showingRemoveConfirmation = false
    private var checkTask: Task<Void, Never>?
    private var checkGeneration = 0

    /// Reading every file's status can take minutes on a large drive, so this runs only when asked.
    func check() {
        guard !isBusy else { return }
        isChecking = true
        message = nil
        checkGeneration += 1
        let generation = checkGeneration
        checkTask = Task.detached(priority: .userInitiated) {
            let reports = CloudStorageScanner(providers: CloudStorageScanner.discoverProviders()).scan()
            await MainActor.run {
                guard generation == self.checkGeneration else { return }
                self.reports = reports
                self.isChecking = false
                self.hasChecked = true
                if reports.contains(where: { !$0.isComplete }) { self.message = "Check stopped. Totals cover only the files read so far." }
            }
        }
    }

    func stop() { checkTask?.cancel() }

    func requestRemoval(_ urls: [URL]) {
        guard !isBusy else { return }
        pendingRemoval = urls
        showingRemoveConfirmation = true
    }

    func removeDownloads() {
        let urls = pendingRemoval
        pendingRemoval = []
        guard !urls.isEmpty, !isBusy else { return }
        isRemoving = true
        Task.detached(priority: .userInitiated) {
            let result = CloudEvictor.evict(urls, status: CloudStatusReader.status)
            var parts = ["Removed the download of \(result.evicted.count) file\(result.evicted.count == 1 ? "" : "s")."]
            if result.alreadyOnlineOnly > 0 { parts.append("\(result.alreadyOnlineOnly) already online-only.") }
            for (url, reason) in result.skipped { parts.append("Left \(url.lastPathComponent): \(reason).") }
            for (url, error) in result.failed { parts.append("Couldn't remove \(url.lastPathComponent): \(error.localizedDescription)") }
            let summary = parts.joined(separator: " ")
            await MainActor.run {
                self.isRemoving = false
                self.check()
                self.message = summary
            }
        }
    }

    func reveal(_ url: URL) {
        // Selecting a file in Finder doesn't download it.
        switch FinderReveal.resolve(url) {
        case .select(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
        case .openParent(let parent): NSWorkspace.shared.open(parent)
        case .missing: message = "\(url.lastPathComponent) no longer exists. Check again to refresh."
        }
    }

    func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }
}

struct CloudReportView: View {
    @ObservedObject var model: CloudReportModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Files from Google Drive, iCloud Drive and other cloud drives that are stored on this Mac. Removing a download keeps the file in the cloud; it downloads again when you open it.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.isRemoving {
                    ProgressView().controlSize(.small)
                    Text("Removing downloads…").font(.caption).foregroundStyle(.secondary)
                } else if model.isChecking {
                    ProgressView().controlSize(.small)
                    Button("Stop") { model.stop() }
                } else {
                    Button(model.hasChecked ? "Check Again" : "Check Cloud Drives", systemImage: "icloud") { model.check() }
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 10)
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if model.isChecking && model.reports.isEmpty {
                Spacer()
                ProgressView("Reading cloud file status… a large drive can take a few minutes.").controlSize(.large)
                Spacer()
            } else if !model.hasChecked {
                ContentUnavailableView("Cloud drives not checked yet", systemImage: "icloud",
                                       description: Text("DevSpace reads each file's sync status only. It never opens or downloads files."))
                    .frame(maxHeight: .infinity)
            } else if model.reports.isEmpty {
                ContentUnavailableView("No cloud drives found", systemImage: "icloud.slash")
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.reports, id: \.provider.root) { report in
                        ProviderCard(report: report, model: model)
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .alert("Remove downloaded copy?", isPresented: $model.showingRemoveConfirmation) {
            Button("Cancel", role: .cancel) { model.pendingRemoval = [] }
            Button("Remove Download") { model.removeDownloads() }
        } message: {
            Text("The files stay in the cloud and download again when you open them. DevSpace re-checks that each file is uploaded right before removing it, and leaves a folder untouched if any file in it isn't confirmed uploaded.")
        }
    }
}

private struct ProviderCard: View {
    let report: CloudProviderReport
    @ObservedObject var model: CloudReportModel
    @State private var expanded = false

    private func size(_ bytes: Int64) -> String { CleanerViewModel.formatter.string(fromByteCount: bytes) }

    private var summary: String {
        var parts = ["\(size(report.localBytes)) on this Mac", "\(size(report.evictableBytes)) can be freed"]
        if report.onlineOnlyCount > 0 { parts.append("\(report.onlineOnlyCount.formatted()) files online-only") }
        if report.pendingCount > 0 { parts.append("\(report.pendingCount.formatted()) waiting to upload") }
        if report.unknownCount > 0 { parts.append("\(report.unknownCount.formatted()) upload state unknown") }
        if report.notCloudCount > 0 { parts.append("\(report.notCloudCount.formatted()) not synced") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "icloud.fill").foregroundStyle(.blue)
                Text(report.provider.displayName).font(.headline)
                Text(report.provider.root.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                RevealButton(url: report.provider.root, model: model)
            }
            Text(summary).font(.callout)
            if report.unreadableCount > 0 {
                Label("\(report.unreadableCount.formatted()) items couldn't be checked", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !report.isComplete {
                Label("Check stopped early — totals are partial", systemImage: "clock").font(.caption).foregroundStyle(.orange)
            }
            if report.isPossiblyOld {
                if report.possiblyOldTarget != nil {
                    Label("Possibly old sign-in folder with no cloud files in it. Listed under Cleanup for review.", systemImage: "questionmark.folder")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Label("Possibly old sign-in folder — still connected to \(report.provider.displayName). Use \(report.provider.displayName)'s own settings to remove it.", systemImage: "link")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !report.folders.isEmpty || !report.largestLocalFiles.isEmpty {
                DisclosureGroup("Folders and largest files", isExpanded: $expanded) {
                    if !report.folders.isEmpty {
                        Text("Folders").font(.caption.weight(.semibold)).padding(.top, 4)
                        ForEach(report.folders, id: \.url) { folder in folderRow(folder) }
                    }
                    if !report.largestLocalFiles.isEmpty {
                        Text("Largest files on this Mac").font(.caption.weight(.semibold)).padding(.top, 6)
                        ForEach(report.largestLocalFiles, id: \.url) { file in fileRow(file) }
                    }
                }
                .font(.callout)
            }
        }
        .padding(.vertical, 6)
    }

    private func relativeName(_ url: URL) -> String {
        let root = report.provider.root.path
        return url.path.hasPrefix(root + "/") ? String(url.path.dropFirst(root.count + 1)) : url.lastPathComponent
    }

    private func folderRow(_ folder: CloudFolderSummary) -> some View {
        HStack {
            Image(systemName: "folder").foregroundStyle(.secondary)
            Text(relativeName(folder.url)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(size(folder.localBytes)).monospacedDigit().foregroundStyle(.secondary)
            if folder.blockingCount > 0 {
                Text("\(folder.blockingCount.formatted()) not confirmed uploaded")
                    .font(.caption).foregroundStyle(.orange).lineLimit(1)
                    .help("Some files here are waiting to upload, have an unknown upload state, or couldn't be read. For files with an unknown state, Finder › Remove Download may still work.")
            } else if folder.evictableCount > 0, report.isComplete {
                Button("Remove Download") { model.requestRemoval([folder.url]) }.controlSize(.small).disabled(model.isBusy)
            }
            RevealButton(url: folder.url, model: model)
        }
        .contextMenu { RevealMenu(url: folder.url, model: model) }
    }

    private func fileRow(_ file: CloudFileEntry) -> some View {
        HStack {
            Image(systemName: file.url.hasDirectoryPath || (try? file.url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true ? "shippingbox" : "doc")
                .foregroundStyle(.secondary)
            Text(relativeName(file.url)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(size(file.status.localBytes ?? 0)).monospacedDigit().foregroundStyle(.secondary)
            switch file.status {
            case .cloud(.downloaded(_, .uploaded)):
                Button("Remove Download") { model.requestRemoval([file.url]) }.controlSize(.small).disabled(model.isBusy)
            case .cloud(.downloaded(_, .pending)):
                Text("Waiting to upload").font(.caption).foregroundStyle(.orange)
            case .cloud(.downloaded(_, .unknown)):
                Text("Upload state unknown — use Finder › Remove Download").font(.caption).foregroundStyle(.orange).lineLimit(1)
            case .notCloud:
                Text("Not synced").font(.caption).foregroundStyle(.secondary)
            case .cloud(.onlineOnly), .unreadable:
                EmptyView()
            }
            RevealButton(url: file.url, model: model)
        }
        .contextMenu { RevealMenu(url: file.url, model: model) }
    }
}

private struct RevealButton: View {
    let url: URL
    let model: CloudReportModel
    var body: some View {
        Button { model.reveal(url) } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal \(url.lastPathComponent) in Finder")
    }
}

private struct RevealMenu: View {
    let url: URL
    let model: CloudReportModel
    var body: some View {
        Button("Reveal in Finder") { model.reveal(url) }
        Button("Copy Path") { model.copyPath(url) }
    }
}
