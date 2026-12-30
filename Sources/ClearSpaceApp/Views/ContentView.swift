import ClearSpaceCore
import SwiftUI

struct ContentView: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            SidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if viewModel.isScanning {
                    scanProgressBanner
                    Divider()
                }

                if let error = viewModel.scanError {
                    scanErrorBanner(error)
                    Divider()
                }

                if viewModel.rootNode == nil && !viewModel.isScanning {
                    welcomeView
                } else if viewModel.rootNode != nil {
                    BreadcrumbBar(viewModel: viewModel)
                    Divider()

                    HStack(spacing: 0) {
                        workspaceContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if viewModel.isInspectorVisible {
                            Divider()
                            InspectorView(viewModel: viewModel)
                                .frame(width: 280)
                        }
                    }
                } else {
                    scanningPlaceholder
                }
            }
            .navigationTitle("ClearSpace")
            .navigationSubtitle(subtitleText)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        viewModel.isSafetySheetPresented = true
                    } label: {
                        let unlocked = viewModel.isCleanupModeUnlocked
                        Label(
                            unlocked ? "Cleanup Mode (Trash)" : "Read-Only Safe Mode",
                            systemImage: unlocked ? "exclamationmark.shield.fill" : "lock.shield.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(unlocked ? .orange : .green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((unlocked ? Color.orange : Color.green).opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(
                        viewModel.isCleanupModeUnlocked
                            ? "Cleanup Mode is unlocked (Move to Trash only). Click to lock back to Read-Only or view audit log (⌘⇧S)."
                            : "Read-Only Safe Mode active. Click to unlock Cleanup Mode or inspect safety hooks (⌘⇧S)."
                    )
                    .accessibilityLabel(viewModel.isCleanupModeUnlocked ? "Cleanup Mode, Move to Trash unlocked" : "Read-Only Safe Mode")
                    .accessibilityHint("Opens safety policy, session mode toggle, and audit log.")
                }

                ToolbarItem(placement: .principal) {
                    viewModeTabBar
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if viewModel.isAnyScanRunning {
                        Button {
                            viewModel.stopAllScans()
                        } label: {
                            Label("Stop", systemImage: "stop.circle.fill")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("Stop active scans")
                        .accessibilityLabel("Stop active scans")
                    } else {
                        Button {
                            viewModel.startHotspotsScan()
                        } label: {
                            Label("Hotspots", systemImage: "flame.fill")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("Scan big unneeded folders first: Downloads, Caches, DerivedData, Logs, Trash (⌘⇧H)")
                        .accessibilityLabel("Scan Hotspots")

                        Button {
                            viewModel.startQuickScanAll()
                        } label: {
                            Label("Quick Scan", systemImage: "bolt.fill")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("Fast upper-level scan of Macintosh HD (⌘⇧K)")
                        .accessibilityLabel("Quick Scan")
                        .accessibilityHint("Scans upper folder levels quickly while summing deeper folder sizes.")

                        Button {
                            viewModel.startScanAll()
                        } label: {
                            Label("Scan All", systemImage: "internaldrive.fill")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("Scan full Macintosh HD and detect duplicate files (⌘⇧A)")
                        .accessibilityLabel("Scan All")
                        .accessibilityHint("Scans the full Mac disk, saves a snapshot, and runs duplicate detection.")

                        Button {
                            if viewModel.lastScanURL != nil {
                                viewModel.rescanCurrentRoot()
                            } else {
                                viewModel.chooseCustomFolder()
                            }
                        } label: {
                            Label(viewModel.lastScanURL != nil ? "Rescan" : "Scan Folder", systemImage: viewModel.lastScanURL != nil ? "arrow.clockwise" : "folder.badge.plus")
                                .labelStyle(.titleAndIcon)
                        }
                        .help(viewModel.lastScanURL != nil ? "Rescan current location (⌘R)" : "Choose a folder to scan (⌘O)")
                        .accessibilityHint(viewModel.lastScanURL != nil ? "Performs a fresh read-only scan of the current folder." : "Opens a folder picker for read-only inspection.")
                    }

                    Button {
                        viewModel.isInspectorVisible.toggle()
                    } label: {
                        Label("Inspector", systemImage: "sidebar.right")
                            .labelStyle(.titleAndIcon)
                    }
                    .help("Toggle item inspector (⌘⌥I)")
                    .accessibilityLabel(viewModel.isInspectorVisible ? "Hide Inspector" : "Show Inspector")
                }
            }
            .searchable(text: $viewModel.criteria.searchQuery, placement: .toolbar, prompt: "Filter by file or folder name")
            .sheet(item: $viewModel.activeSheet) { sheet in
                switch sheet {
                case .safety:
                    SafetyPolicySheet(viewModel: viewModel)
                case .access:
                    AccessPrecheckSheet(viewModel: viewModel)
                case .trash(let batch):
                    TrashConfirmationSheet(viewModel: viewModel, batch: batch)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = viewModel.statusToast {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(radius: 4)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .accessibilityLabel(toast)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: viewModel.statusToast)
        }
    }

    private var viewModeTabBar: some View {
        HStack(spacing: 3) {
            ForEach(Array(WorkspaceViewMode.allCases.enumerated()), id: \.element.id) { index, mode in
                let isSelected = viewModel.activeViewMode == mode
                Button {
                    viewModel.activeViewMode = mode
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.sfSymbol)
                            .font(.system(size: 11, weight: .semibold))
                        Text(mode.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .background(
                        isSelected ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                }
                .buttonStyle(.plain)
                .help("\(mode.title) view (⌘\(index + 1))")
                .accessibilityLabel("\(mode.title) view")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityHint("Switches the main workspace to \(mode.title).")
            }
        }
        .padding(3)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.8)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspace View Mode")
    }

    private var subtitleText: String {
        if let root = viewModel.rootNode {
            let reclaimed = ByteFormatting.string(from: viewModel.junkSummary.totalReclaimableBytes)
            return "\(root.url.path) • \(root.formattedSize) • \(reclaimed) potentially unneeded"
        }
        return viewModel.isCleanupModeUnlocked
            ? "Cleanup Mode unlocked (Move to Trash only)"
            : "Strictly read-only disk inspector"
    }

    @ViewBuilder
    private var workspaceContent: some View {
        switch viewModel.activeViewMode {
        case .treemap:
            TreemapView(viewModel: viewModel)
        case .breakdown:
            BreakdownView(viewModel: viewModel)
        case .fileList:
            FileListView(viewModel: viewModel)
        case .notNeeded:
            JunkExplorerView(viewModel: viewModel)
        case .duplicates:
            DuplicatesView(viewModel: viewModel)
        }
    }

    private var scanProgressBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Scanning \(viewModel.activeScanTargetName ?? viewModel.lastScanURL?.lastPathComponent ?? "")…")
                        .font(.subheadline.weight(.semibold))
                    Text("\(viewModel.scanProgress.filesScanned.formatted()) files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("• \(ByteFormatting.string(from: viewModel.scanProgress.totalBytesFound)) found")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if viewModel.scanProgress.reclaimableBytesFound > 0 {
                        Text("• \(ByteFormatting.string(from: viewModel.scanProgress.reclaimableBytesFound)) unneeded")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                }
                Text(viewModel.scanProgress.currentPath)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Stop") {
                viewModel.cancelScan()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    private func scanErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
            Spacer()
            Button("Dismiss") {
                viewModel.scanError = nil
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }

    private var scanningPlaceholder: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Analyzing Disk Space (Read-Only)…")
                .font(.title3.weight(.semibold))
            Text("\(viewModel.scanProgress.filesScanned.formatted()) files scanned • \(ByteFormatting.string(from: viewModel.scanProgress.totalBytesFound))")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("No files are modified or deleted.")
                .font(.caption)
                .foregroundStyle(.green)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var welcomeView: some View {
        ScrollView {
            VStack(spacing: 26) {
                VStack(spacing: 10) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(Color.accentColor)
                    Text("Inspect Your Mac Disk Space")
                        .font(.largeTitle.weight(.bold))
                    Text("Explore what uses space by type, size, file format, and potentially unnecessary files.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Label(
                        viewModel.isCleanupModeUnlocked
                            ? "Cleanup Mode Unlocked — Move to Trash only (explicit confirmation required)"
                            : "Read-Only Mode Active — Nothing can be deleted without explicit permission",
                        systemImage: viewModel.isCleanupModeUnlocked ? "exclamationmark.shield.fill" : "lock.shield.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(viewModel.isCleanupModeUnlocked ? .orange : .green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background((viewModel.isCleanupModeUnlocked ? Color.orange : Color.green).opacity(0.12), in: Capsule())
                }
                .padding(.top, 36)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    ForEach(viewModel.quickLocations.prefix(4)) { location in
                        Button {
                            viewModel.startScan(url: location.url)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: location.sfSymbol)
                                    .font(.title2)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 38, height: 38)
                                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(location.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(location.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(location.url.path)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(14)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 720)

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Button {
                            viewModel.startHotspotsScan()
                        } label: {
                            Label("Scan Hotspots First (Fast)", systemImage: "flame.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Button {
                            viewModel.startQuickScanAll()
                        } label: {
                            Label("Quick Scan Mac", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)

                        Button {
                            viewModel.startScanAll()
                        } label: {
                            Label("Scan All (Full + Duplicates)", systemImage: "internaldrive.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    HStack(spacing: 12) {
                        Button {
                            viewModel.chooseCustomFolder()
                        } label: {
                            Label("Choose Any Folder…", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            viewModel.isAccessSheetPresented = true
                            viewModel.refreshAccessStatus()
                        } label: {
                            Label("Pre-Check Access…", systemImage: "hand.raised.fill")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            viewModel.isSafetySheetPresented = true
                        } label: {
                            Label("Safety Hooks", systemImage: "lock.shield")
                        }
                        .buttonStyle(.bordered)
                    }

                    Toggle("Exclude Cloud Drives (iCloud, Google Drive, OneDrive, Dropbox)", isOn: $viewModel.excludeCloudDrives)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHint("Prevents scanning synced cloud folders and un-downloaded iCloud files.")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}
