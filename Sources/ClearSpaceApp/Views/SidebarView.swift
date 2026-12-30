import ClearSpaceCore
import SwiftUI

struct SidebarView: View {
    @Bindable var viewModel: DiskExplorerViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                diskSummaryCard

                VStack(alignment: .leading, spacing: 7) {
                    Button {
                        viewModel.startHotspotsScan()
                    } label: {
                        Label("Scan Hotspots First (Fast)", systemImage: "flame.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(viewModel.isAnyScanRunning)
                    .help("Scans Downloads, Caches, Xcode DerivedData, Logs, Trash, and Backups first (⌘⇧H)")
                    .accessibilityHint("Scans the folders where large unneeded files usually live.")

                    Button {
                        viewModel.startQuickScanAll()
                    } label: {
                        Label("Quick Scan (Upper Folders)", systemImage: "bolt.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(viewModel.isAnyScanRunning)
                    .help("Fast scan of Macintosh HD showing the top \(viewModel.quickScanDepth) folder levels (⌘⇧K)")
                    .accessibilityHint("Quickly scans upper-level folders across your Mac.")

                    Button {
                        viewModel.startScanAll()
                    } label: {
                        Label("Scan All (Full + Duplicates)", systemImage: "internaldrive.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(viewModel.isAnyScanRunning)
                    .help("Deep scan of Macintosh HD (/), saves a snapshot, and runs duplicate detection (⌘⇧A)")
                    .accessibilityHint("Runs a full deep disk scan and exact SHA-256 duplicate detection.")

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $viewModel.excludeCloudDrives) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Exclude Cloud Drives")
                                    .font(.caption.weight(.medium))
                                Text("iCloud, Google Drive, OneDrive, Dropbox")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(viewModel.isAnyScanRunning)
                        .help("Skips cloud-sync folders and un-downloaded iCloud placeholders during scans.")
                        .accessibilityHint("When enabled, avoids scanning iCloud Drive, Google Drive, OneDrive, and Dropbox.")

                        Toggle(isOn: $viewModel.liveWatchEnabled) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Live Folder Watch")
                                    .font(.caption.weight(.medium))
                                Text("Auto-updates via macOS FSEvents")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .help("Incrementally updates sizes and lists when files change on disk.")
                        .accessibilityHint("When enabled, watches the active folder using macOS FSEvents for live updates.")

                        HStack {
                            Text("Quick Depth")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("Quick Scan Depth", selection: $viewModel.quickScanDepth) {
                                Text("2 levels").tag(2)
                                Text("3 levels").tag(3)
                                Text("4 levels").tag(4)
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .controlSize(.mini)
                            .frame(width: 96)
                            .disabled(viewModel.isAnyScanRunning)
                            .accessibilityLabel("Quick Scan folder depth")
                        }
                    }
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 8))

                    Button {
                        viewModel.isAccessSheetPresented = true
                        viewModel.refreshAccessStatus()
                    } label: {
                        Label("Check Folder Access…", systemImage: "hand.raised.fill")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Pre-check and request macOS folder permissions before scanning (⌘⇧P)")
                    .accessibilityHint("Opens folder access status and optional Full Disk Access guidance.")
                }

                locationsSection
                if !viewModel.savedSnapshots.isEmpty {
                    snapshotsSection
                }
                Divider()
                filtersSection
            }
            .padding(14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var diskSummaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "internaldrive.fill")
                    .foregroundStyle(Color.accentColor)
                Text(viewModel.volumeInfo.name)
                    .font(.headline)
                Spacer()
                Text("\(Int(viewModel.volumeInfo.usedFraction * 100))%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(nsColor: .separatorColor).opacity(0.35))
                    Capsule()
                        .fill(viewModel.volumeInfo.usedFraction > 0.85 ? Color.red : Color.accentColor)
                        .frame(width: max(4, geo.size.width * viewModel.volumeInfo.usedFraction))
                }
            }
            .frame(height: 8)

            HStack {
                Text("\(ByteFormatting.string(from: viewModel.volumeInfo.usedBytes)) used")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(ByteFormatting.string(from: viewModel.volumeInfo.availableBytes)) free")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(viewModel.volumeInfo.usedFraction > 0.85 ? .red : .secondary)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(viewModel.volumeInfo.name) disk usage")
        .accessibilityValue("\(Int(viewModel.volumeInfo.usedFraction * 100)) percent used, \(ByteFormatting.string(from: viewModel.volumeInfo.usedBytes)) used, \(ByteFormatting.string(from: viewModel.volumeInfo.availableBytes)) free")
    }

    private var locationsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("LOCATIONS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Choose…") {
                    viewModel.chooseCustomFolder()
                }
                .font(.caption2)
                .buttonStyle(.borderless)
            }

            ForEach(viewModel.quickLocations) { location in
                let isSelected = viewModel.lastScanURL?.path == location.url.standardizedFileURL.path
                let snap = viewModel.snapshotMetadata(for: location.url)
                Button {
                    viewModel.openLocation(url: location.url)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: location.sfSymbol)
                            .font(.subheadline)
                            .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                            .frame(width: 20)
                        Text(location.title)
                            .font(.subheadline)
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                        Spacer()
                        if snap != nil {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                                .help("Cached snapshot available — loads instantly")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        isSelected ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityHint(snap != nil ? "Loads cached snapshot instantly." : "Starts a read-only scan of \(location.title).")
            }
        }
    }

    private var snapshotsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SAVED SNAPSHOTS")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(viewModel.savedSnapshots.prefix(5)) { snap in
                let isCurrent = viewModel.lastScanURL?.path == snap.rootPath
                Button {
                    viewModel.openSnapshot(snap)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.fill")
                            .font(.caption2)
                            .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(snap.rootName)
                                    .font(.caption.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let depth = snap.maxDepth {
                                    Text("Quick (\(depth))")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.blue)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.12), in: Capsule())
                                }
                            }
                            Text("\(ByteFormatting.string(from: snap.totalAllocatedBytes)) · \(snap.capturedAt, style: .relative)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        isCurrent ? Color.accentColor.opacity(0.1) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                }
                .buttonStyle(.plain)
                .help(snap.rootPath)
            }
        }
    }

    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Text("FILTERS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if viewModel.criteria.activeFilterCount > 0 {
                        Text("\(viewModel.criteria.activeFilterCount)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
                Spacer()
                if viewModel.criteria.isActive {
                    Button("Reset") {
                        viewModel.resetFilters()
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                }
            }

            // Not Needed / Useless Files Toggle
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { viewModel.criteria.onlyNotNeeded },
                    set: { newValue in
                        viewModel.criteria.onlyNotNeeded = newValue
                        if newValue {
                            viewModel.criteria.scope = .allMatchingFiles
                        } else {
                            viewModel.criteria.selectedJunkCategories.removeAll()
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Not Needed / Useless")
                            .font(.subheadline.weight(.medium))
                        Text(
                            viewModel.junkSummary.totalReclaimableBytes > 0
                                ? "\(ByteFormatting.string(from: viewModel.junkSummary.totalReclaimableBytes)) found"
                                : "Caches, logs, installers, Trash"
                        )
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.orange)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if viewModel.criteria.onlyNotNeeded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(JunkCategory.allCases) { junkCat in
                            let selected = viewModel.criteria.selectedJunkCategories.contains(junkCat)
                            Button {
                                viewModel.toggleJunkCategoryFilter(junkCat)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.caption)
                                        .foregroundStyle(selected ? junkCat.color : .secondary)
                                    Text(junkCat.displayName)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                }
                                .padding(.vertical, 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 4)
                }
            }
            .padding(10)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            // File Size Filter
            VStack(alignment: .leading, spacing: 6) {
                Text("FILE SIZE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Minimum Size", selection: Binding(
                    get: { viewModel.criteria.sizePreset },
                    set: { newValue in
                        viewModel.criteria.sizePreset = newValue
                        if newValue != .any {
                            viewModel.criteria.scope = .allMatchingFiles
                        }
                    }
                )) {
                    ForEach(SizeFilterPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()

                if viewModel.criteria.sizePreset == .custom {
                    HStack(spacing: 6) {
                        TextField("Min MB", value: $viewModel.criteria.customMinMB, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        Text("to")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("Max MB", value: $viewModel.criteria.customMaxMB, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                    }
                }
            }

            // File Type (Category) Filter
            VStack(alignment: .leading, spacing: 6) {
                Text("FILE TYPE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(FileCategory.allCases) { category in
                    let stat = viewModel.categoryStats.first(where: { $0.category == category })
                    let isSelected = viewModel.criteria.selectedCategories.contains(category)
                    Button {
                        viewModel.toggleCategoryFilter(category)
                    } label: {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(isSelected ? Color.white : category.color)
                                .frame(width: 8, height: 8)
                            Text(category.displayName)
                                .font(.caption)
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            Spacer()
                            if let stat {
                                Text(ByteFormatting.string(from: stat.totalBytes))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            isSelected ? category.color.opacity(0.85) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                }
            }

            // File Format (Extension) Filter
            VStack(alignment: .leading, spacing: 6) {
                Text("FILE FORMAT (EXTENSION)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g. dmg, mp4, zip", text: Binding(
                    get: { viewModel.criteria.customExtensionQuery },
                    set: { newValue in
                        viewModel.criteria.customExtensionQuery = newValue
                        if !newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                            viewModel.criteria.scope = .allMatchingFiles
                        }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.caption)

                if !viewModel.extensionStats.isEmpty {
                    let topExts = viewModel.extensionStats.filter { !$0.fileExtension.isEmpty }.prefix(10)
                    FlowChipGrid(items: Array(topExts)) { extStat in
                        let isSelected = viewModel.criteria.selectedExtensions.contains(extStat.fileExtension)
                        Button {
                            viewModel.toggleExtensionFilter(extStat.fileExtension)
                        } label: {
                            Text("\(extStat.displayLabel) · \(ByteFormatting.string(from: extStat.totalBytes))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    isSelected ? Color.accentColor : Color(nsColor: .controlBackgroundColor),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: isSelected ? 0 : 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct FlowChipGrid<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 5, alignment: .leading)], spacing: 5) {
            ForEach(items) { item in
                content(item)
            }
        }
    }
}
