import SwiftUI
import AppKit
import DevSpaceCore

enum MainTab: String, CaseIterable { case cleanup = "Cleanup", cloud = "Cloud drives" }

struct ContentView: View {
    @ObservedObject var model: CleanerViewModel
    @StateObject private var cloud = CloudReportModel()
    @State private var tab = MainTab.cleanup

    var body: some View {
        VStack(spacing: 0) {
            header
            if let pressure = model.storagePressure {
                storagePressureBanner(pressure)
                Divider()
            }
            Picker("View", selection: $tab) {
                ForEach(MainTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320).padding(.vertical, 8)
            Divider()
            if tab == .cloud {
                CloudReportView(model: cloud)
            } else if model.isScanning && model.items.isEmpty {
                Spacer(); ProgressView("Measuring folders…").controlSize(.large); Spacer()
            } else if model.items.isEmpty && model.insights.isEmpty {
                ContentUnavailableView("Nothing to clean here", systemImage: "checkmark.circle", description: Text("The developer cache locations DevSpace checks are empty."))
            } else {
                filterBar
                Divider()
                List {
                    if !model.insights.isEmpty, !model.filter.isActive {
                        InsightsSection(insights: model.insights, copy: model.copyToPasteboard)
                    }
                    if model.groups.isEmpty && model.filter.isActive {
                        Text("No items match the filter.").foregroundStyle(.secondary)
                    }
                    ForEach(model.groups) { group in
                        Section(isExpanded: Binding(
                            get: { !model.collapsedGroups.contains(group.id) },
                            set: { expanded in
                                if expanded { model.collapsedGroups.remove(group.id) } else { model.collapsedGroups.insert(group.id) }
                            }
                        )) {
                            ForEach(group.items) { item in row(item) }
                        } header: {
                            groupHeader(group)
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            if tab == .cleanup {
                Divider()
                footer
            }
        }
        // Fill the window and pin to the top, so a short tab doesn't float in the middle.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .alert(confirmationTitle, isPresented: $model.showingConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button(model.plan.needsMoveAnyway ? "Move Anyway" : "Move to Trash", role: .destructive) { model.clean() }
        } message: {
            Text(confirmationMessage)
        }
        .alert("About DevSpace", isPresented: $model.showingAbout) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("DevSpace only scans the listed locations in your home folder. It never runs with administrator privileges and moves selected folders to the Trash rather than deleting them permanently.")
        }
        .alert("Cleanup result", isPresented: $model.showingCleanupResult) {
            Button("Open Trash") { model.openTrash() }
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.cleanupResult)
        }
    }

    private func row(_ item: ScannedTarget) -> some View {
        CleanupRow(
            item: item,
            includedIn: model.includingItem(for: item),
            isSelected: Binding(
                get: { model.selection.contains(item.id) },
                set: { selected in
                    if selected { model.selection.insert(item.id) }
                    else { model.selection.remove(item.id) }
                }
            ),
            onReveal: { model.reveal(item) },
            onRevealAncestor: { ancestor in model.reveal(ancestor) },
            onCopyPath: { model.copyPath(item) }
        )
    }

    /// Group by, safety filter, "Selected only" and a text search. They change only what is shown.
    private var filterBar: some View {
        HStack(spacing: 12) {
            Picker("Group by", selection: $model.groupBy) {
                ForEach(GroupBy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            Picker("Show", selection: $model.filter.safety) {
                ForEach(SafetyFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            Toggle("Selected only", isOn: $model.filter.selectedOnly)
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter by name or path", text: $model.filter.text).textFieldStyle(.plain).frame(width: 200)
                if !model.filter.text.isEmpty {
                    Button { model.filter.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Clear filter")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
            if model.filter.isActive {
                Text("\(model.visibleCount) of \(model.items.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button("Clear") { model.filter = ItemFilter() }.controlSize(.small)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 22).padding(.vertical, 8)
    }

    private func groupHeader(_ group: ItemGroup) -> some View {
        HStack(spacing: 6) {
            if let icon = group.icon { Image(systemName: icon) }
            Text(group.title).font(.headline)
            Text("\(group.items.count) item\(group.items.count == 1 ? "" : "s")").foregroundStyle(.secondary)
            Spacer()
            Text(CleanerViewModel.formatter.string(fromByteCount: group.bytes)).monospacedDigit().foregroundStyle(.secondary)
            if group.items.contains(where: { !$0.target.isReportOnly }) {
                Button(model.isGroupSelected(group) ? "Deselect" : "Select") { model.toggleGroup(group) }
                    .buttonStyle(.borderless).controlSize(.small)
                    .disabled(model.isScanning)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Image(systemName: "internaldrive.fill").font(.system(size: 28)).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 3) {
                Text("DevSpace").font(.title2.weight(.bold))
                Text("A safe cleanup pass for game-development machines").foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.showingAbout = true } label: { Image(systemName: "info.circle") }.buttonStyle(.plain).help("How DevSpace works")
            Button { model.toggleAll() } label: {
                Label(model.allItemsSelected ? "Deselect all" : "Select all", systemImage: model.allItemsSelected ? "square" : "checkmark.square")
            }
            .disabled(model.items.isEmpty || model.isScanning)
            Button { model.scan() } label: { Label("Scan again", systemImage: "arrow.clockwise") }
                .disabled(model.isScanning)
        }
        .padding(22)
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.status).foregroundStyle(.secondary).lineLimit(2)
                    .help(model.foundIsApproximate ? CleanerViewModel.approximateHelp : "")
                if !model.isScanning {
                    Text("Selected: \(model.selectedIsApproximate ? "about " : "")\(CleanerViewModel.formatter.string(fromByteCount: model.selectedBytes))")
                        .font(.caption).foregroundStyle(.secondary)
                        .help(model.selectedIsApproximate ? CleanerViewModel.approximateHelp : "")
                }
            }
            Spacer()
            Button("Move Selected to Trash", systemImage: "trash") { model.prepareConfirmation() }
                .buttonStyle(.borderedProminent)
                .disabled(model.selection.isEmpty || model.isScanning || model.isPreparingCleanup)
        }
        .padding(18)
    }

    private func storagePressureBanner(_ pressure: StoragePressure) -> some View {
        let available = CleanerViewModel.formatter.string(fromByteCount: pressure.availableBytes)
        let total = CleanerViewModel.formatter.string(fromByteCount: pressure.totalBytes)
        let (icon, title, detail, tint): (String, String, String, Color) = switch pressure.level {
        case .normal: ("internaldrive", "Storage looks healthy", "\(available) available of \(total).", .green)
        case .warning: ("exclamationmark.triangle.fill", "Storage is getting tight", "\(available) available of \(total). Review larger caches before your next build.", .orange)
        case .urgent: ("exclamationmark.octagon.fill", "Low storage — clean up before building", "Only \(available) available of \(total). Clear selected caches and empty Trash before a large Unity/Xcode build.", .red)
        }
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if model.trashSize != nil {
                    Text(model.trashDescription).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.trashSize != nil {
                Button("Open Trash", systemImage: "trash") { model.openTrash() }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(tint.opacity(0.08))
    }

    private var confirmationMessage: String {
        let c = model.plan
        let size = (c.isApproximate ? "About " : "") + CleanerViewModel.formatter.string(fromByteCount: c.bytes)
        var parts = ["\(size) will be moved to the Trash. This is reversible until you empty the Trash."]
        if c.reviewRequiredCount > 0 {
            parts.append("This includes \(c.reviewRequiredCount) review-required item\(c.reviewRequiredCount == 1 ? "" : "s").")
        }
        if !c.warnings.isEmpty {
            parts.append("Quit these first: \(c.warnings.joined(separator: ", ")).")
        }
        for title in c.uncheckedTitles {
            parts.append("Couldn't fully check \(title) for open projects. Quit Unity before continuing.")
        }
        if c.warnings.isEmpty && c.uncheckedTitles.isEmpty {
            parts.append("Quit Xcode, Unity, Android Studio, Docker Desktop, browsers, and IDEs before cleaning any of their caches.")
        }
        return parts.joined(separator: " ")
    }

    private var confirmationTitle: String {
        if !model.plan.warnings.isEmpty { return "Quit running apps before cleanup" }
        if model.plan.needsMoveAnyway { return "Some folders couldn't be fully checked" }
        return "Move selected files to Trash?"
    }
}

private struct CleanupRow: View {
    let item: ScannedTarget
    let includedIn: ScannedTarget?
    @Binding var isSelected: Bool
    let onReveal: () -> Void
    let onRevealAncestor: (ScannedTarget) -> Void
    let onCopyPath: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            if item.target.isReportOnly {
                Image(systemName: "eye")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .help("Shown for its size only. Review it in Finder.")
            } else if let includedIn {
                // Moved together with the selected folder that contains it.
                Toggle("", isOn: .constant(true))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(true)
                    .help("Included in \(includedIn.target.title)")
            } else {
                Toggle("", isOn: $isSelected)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help(isSelected ? "Remove from cleanup selection" : "Add to cleanup selection")
            }
            Image(systemName: item.target.category.icon).font(.title3).foregroundStyle(color(for: item.target.category)).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.target.title).fontWeight(.semibold)
                Text(item.target.explanation).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    Text(item.target.isReportOnly ? "Size only" : item.target.safety.label)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(item.target.safety == .regenerable ? Color.green.opacity(0.15) : Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(item.target.safety == .regenerable ? .green : .orange)
                    Text(item.target.url.path).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                }
                if let lastModified = item.lastModified {
                    Text("Last changed \(lastModified.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if let includedIn {
                    Button("Included in \(includedIn.target.title)") { onRevealAncestor(includedIn) }
                        .buttonStyle(.link)
                        .font(.caption2)
                        .help("Reveal \(includedIn.target.title) in Finder")
                }
                if !item.isComplete {
                    Label("Couldn't read everything inside. Size and date may be off. DevSpace may need access in System Settings › Privacy & Security.", systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Text(CleanerViewModel.formatter.string(fromByteCount: item.bytes)).font(.headline.monospacedDigit())
                .help(sizeHelp)
            Button(action: onReveal) { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal \(item.target.title) in Finder")
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button("Reveal in Finder", action: onReveal)
            Button("Copy Path", action: onCopyPath)
        }
    }
    private var sizeHelp: String {
        var text = "Space used on disk. Hard-linked files are counted once; APFS clones are counted in full for each copy."
        if item.sharedBytes > 0 {
            text += " Includes \(CleanerViewModel.formatter.string(fromByteCount: item.sharedBytes)) of hard-linked files. Trash frees that space only when no other link to them remains."
        }
        return text
    }

    private func color(for category: CleanupCategory) -> Color {
        switch category {
        case .xcode: .blue
        case .simulators: .purple
        case .unity: .orange
        case .android: .green
        case .containers: .teal
        case .ide: .pink
        case .aiAgents: .indigo
        case .packages: .yellow
        case .languages: .mint
        case .virtualMachines: .red
        case .browsers: .cyan
        case .downloads: .indigo
        case .projects: .brown
        case .apps: .gray
        case .largeFiles: .purple
        case .cloud: .blue
        }
    }
}


/// "Other things using space": explained, never acted on. Commands are only copied, never run.
private struct InsightsSection: View {
    let insights: [Insight]
    let copy: (String) -> Void
    @State private var expanded = true
    @State private var pending: Insight?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(insights) { insight in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(insight.title).fontWeight(.semibold)
                        Spacer()
                        if let bytes = insight.bytes {
                            Text(CleanerViewModel.formatter.string(fromByteCount: bytes)).font(.headline.monospacedDigit())
                        }
                    }
                    Text(insight.detail).font(.caption).foregroundStyle(.secondary)
                    if let warning = insight.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let command = insight.command {
                        HStack {
                            Text(command).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Copy command") {
                                if insight.warning != nil { pending = insight } else { copy(command) }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            Text("DevSpace never runs these commands. Copy one into Terminal only if you understand what it removes.")
                .font(.caption2).foregroundStyle(.tertiary)
        } label: {
            Label("Other things using space", systemImage: "info.circle").font(.headline)
        }
        .sheet(item: $pending) { insight in
            VStack(alignment: .leading, spacing: 14) {
                Text("Before you copy this command").font(.title3.weight(.semibold))
                Label(insight.warning ?? "", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                if let preview = insight.previewCommand {
                    Text("Try the preview first. It only lists what would be deleted:").font(.caption)
                    Text(preview).font(.caption.monospaced()).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { pending = nil }
                    if let preview = insight.previewCommand {
                        Button("Copy Preview Command") { copy(preview); pending = nil }
                    }
                    Button("Copy Command") { if let command = insight.command { copy(command) }; pending = nil }
                }
            }
            .padding(22)
            .frame(width: 480)
        }
    }
}
