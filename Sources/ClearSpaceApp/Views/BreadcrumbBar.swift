import ClearSpaceCore
import SwiftUI

struct BreadcrumbBar: View {
    @Bindable var viewModel: DiskExplorerViewModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.navigateUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!viewModel.canNavigateUp)
            .help("Go up one folder (⌘↑)")
            .accessibilityLabel("Go up one folder")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(viewModel.navigationStack.enumerated()), id: \.element.id) { index, node in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            viewModel.navigateToBreadcrumb(index: index)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: index == 0 ? "internaldrive" : "folder.fill")
                                    .font(.caption2)
                                    .foregroundStyle(index == viewModel.navigationStack.count - 1 ? Color.accentColor : .secondary)
                                Text(node.name)
                                    .font(.caption.weight(index == viewModel.navigationStack.count - 1 ? .semibold : .regular))
                                    .foregroundStyle(index == viewModel.navigationStack.count - 1 ? .primary : .secondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                index == viewModel.navigationStack.count - 1 ? Color.accentColor.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            if let snapshotDate = viewModel.activeSnapshotDate {
                HStack(spacing: 5) {
                    if viewModel.isLiveWatching {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Text("Live")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                        .accessibilityLabel("Live FSEvents watch active")
                    }
                    Image(systemName: viewModel.isRestoredFromSnapshot ? "clock.arrow.circlepath" : "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(viewModel.isRestoredFromSnapshot ? .blue : .green)
                    Text(snapshotDate, style: .relative)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        viewModel.rescanCurrentRoot()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(viewModel.isScanning)
                    .help("Rescan this location from disk (⌘R)")
                    .accessibilityLabel("Refresh snapshot from disk")
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.7)
                )
            }

            if viewModel.isHotspotsScan {
                Label("Hotspots", systemImage: "flame.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.12), in: Capsule())
                    .help("Showing high-value cleanup folders: Downloads, Caches, Xcode DerivedData, Logs, Trash, and Backups.")
            }

            if let depth = viewModel.activeScanMaxDepth, let rootURL = viewModel.rootNode?.url {
                HStack(spacing: 5) {
                    Label("Quick (\(depth) levels)", systemImage: "bolt.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                    Button("Full Scan") {
                        viewModel.startScan(url: rootURL, maxDepth: nil, runDuplicatesAfter: false)
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderless)
                    .disabled(viewModel.isScanning)
                    .accessibilityLabel("Run full deep scan on this folder")
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.blue.opacity(0.11), in: Capsule())
            }

            if viewModel.excludedCloudDriveCount > 0 {
                Label("\(viewModel.excludedCloudDriveCount) cloud excluded", systemImage: "icloud.slash")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    .help(
                        "Excluded cloud drives/placeholders:\n" +
                        viewModel.excludedCloudDrivePaths.prefix(10).map(\.path).joined(separator: "\n")
                    )
                    .accessibilityLabel("\(viewModel.excludedCloudDriveCount) cloud drives or placeholders excluded from scan")
            }

            if viewModel.skippedPermissionCount > 0 {
                Text("\(viewModel.skippedPermissionCount) restricted")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Some macOS folders require Full Disk Access in System Settings > Privacy & Security.")
            }

            Text("\(viewModel.filterResult.totalMatchedCount.formatted()) items · \(ByteFormatting.string(from: viewModel.filterResult.totalMatchedBytes))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Picker("Scope", selection: $viewModel.criteria.scope) {
                ForEach(BrowseScope.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 145)

            Picker("Sort", selection: $viewModel.criteria.sortOption) {
                ForEach(SortOption.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 165)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }
}
