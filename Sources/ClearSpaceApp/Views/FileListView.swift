import AppKit
import ClearSpaceCore
import SwiftUI

struct FileListView: View {
    @Bindable var viewModel: DiskExplorerViewModel

    private var maxDisplayedSize: Int64 {
        viewModel.displayedNodes.map(\.allocatedSize).max() ?? 1
    }

    private var allVisibleSelected: Bool {
        !viewModel.displayedNodes.isEmpty && viewModel.selectedNodesInList.count == viewModel.displayedNodes.count
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.selectedNodesInList.count > 1 {
                multiSelectionActionBar
                Divider()
            }

            if viewModel.filterResult.isTruncated {
                truncationBanner
                Divider()
            }

            columnHeaderRow
            Divider()

            if viewModel.displayedNodes.isEmpty {
                ContentUnavailableView(
                    "No Matching Files",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Adjust your search or filters to see files in this location.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                fileRowsList
            }
        }
        .onExitCommand {
            if viewModel.selectedNodesInList.count > 1 {
                viewModel.clearFileSelection()
            }
        }
    }

    private var multiSelectionActionBar: some View {
        let selectedCount = viewModel.selectedNodesInList.count
        let effectiveNodes = viewModel.effectiveSelectedBatchNodes
        let effectiveCount = effectiveNodes.count
        let formattedTotal = ByteFormatting.string(from: viewModel.effectiveSelectedBytes)

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("\(selectedCount) selected")
                    .font(.caption.weight(.semibold))
                Text("• \(formattedTotal)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if effectiveCount < selectedCount {
                    Text("(\(effectiveCount) top-level)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if selectedCount < viewModel.displayedNodes.count {
                Button("Select All") {
                    viewModel.selectAllDisplayedFiles()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Select all visible items (⌘⌥A)")
            }

            Button {
                viewModel.revealNodesInFinder(viewModel.selectedNodesInList)
            } label: {
                Label("Reveal in Finder", systemImage: "arrow.right.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                viewModel.copyPaths(viewModel.selectedNodesInList)
            } label: {
                Label("Copy Paths", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if viewModel.isCleanupModeUnlocked {
                Button {
                    viewModel.requestMoveToTrashForSelection()
                } label: {
                    Label("Move \(effectiveCount) to Trash…", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
                .disabled(viewModel.isExecutingTrash || viewModel.isPreparingTrash)
                .help("Opens explicit confirmation dialog listing exact paths (⌘⌫)")
            } else {
                Button {
                    viewModel.isSafetySheetPresented = true
                } label: {
                    Label("Unlock Cleanup…", systemImage: "lock.shield")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Unlock session-only Move to Trash mode (⌘⇧S)")
            }

            Button("Clear") {
                viewModel.clearFileSelection()
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.1))
    }

    private var truncationBanner: some View {
        HStack {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text("Showing top \(viewModel.displayedNodes.count) of \(viewModel.filterResult.totalMatchedCount.formatted()) matching items. Narrow filters to see more.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
    }

    private var columnHeaderRow: some View {
        HStack(spacing: 10) {
            Button {
                if allVisibleSelected {
                    viewModel.clearFileSelection()
                } else {
                    viewModel.selectAllDisplayedFiles()
                }
            } label: {
                Image(systemName: allVisibleSelected ? "checkmark.circle.fill" : (viewModel.selectedNodesInList.count > 1 ? "minus.circle.fill" : "circle"))
                    .font(.caption)
                    .foregroundStyle(allVisibleSelected || viewModel.selectedNodesInList.count > 1 ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 22)
            .disabled(viewModel.displayedNodes.isEmpty)
            .help(allVisibleSelected ? "Clear selection" : "Select all visible items (⌘⌥A)")
            .accessibilityLabel(allVisibleSelected ? "Clear selection" : "Select all visible items")

            Text("Name")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Type")
                .frame(width: 105, alignment: .leading)
            Text("Format")
                .frame(width: 64, alignment: .leading)
            Text("Size")
                .frame(width: 165, alignment: .trailing)
            Text("Modified")
                .frame(width: 92, alignment: .trailing)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var fileRowsList: some View {
        let maxSize = maxDisplayedSize
        let showPath = viewModel.criteria.scope == .allMatchingFiles
        let folderSize = viewModel.currentFolderBytes

        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(viewModel.displayedNodes) { node in
                    fileRowContainer(
                        node: node,
                        maxSize: maxSize,
                        folderSize: folderSize,
                        showPath: showPath
                    )
                    Divider()
                        .padding(.leading, 64)
                }
            }
        }
    }

    @ViewBuilder
    private func fileRowContainer(
        node: DiskNode,
        maxSize: Int64,
        folderSize: Int64,
        showPath: Bool
    ) -> some View {
        let isSelected = viewModel.isNodeSelected(node)
        let traits: AccessibilityTraits = isSelected ? [.isButton, .isSelected] : [.isButton]
        let defaultAction = {
            if node.isDirectory {
                viewModel.navigateInto(node)
            } else {
                viewModel.selectedNode = node
            }
        }

        HStack(spacing: 10) {
            Button {
                viewModel.toggleFileRowSelection(node)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(node.name)" : "Select \(node.name)")

            FileListRow(
                node: node,
                maxSize: maxSize,
                folderSize: folderSize,
                showPath: showPath
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                if !flags.contains(.command) && !flags.contains(.shift) {
                    viewModel.navigateInto(node)
                }
            }
            .onTapGesture(count: 1) {
                let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                viewModel.handleFileRowClick(
                    node,
                    commandPressed: flags.contains(.command),
                    shiftPressed: flags.contains(.shift)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        .contextMenu {
            rowContextMenu(for: node)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(node.name), \(node.formattedSize), \(node.category.displayName)\(node.junkClassification != nil ? ", potentially unneeded" : "")")
        .accessibilityAddTraits(traits)
        .accessibilityAction(.default, defaultAction)
        .accessibilityAction(named: "Toggle Selection") {
            viewModel.toggleFileRowSelection(node)
        }
        .accessibilityAction(named: "Reveal in Finder") {
            viewModel.revealNodesInFinder(viewModel.contextMenuTargets(for: node))
        }
    }

    @ViewBuilder
    private func rowContextMenu(for node: DiskNode) -> some View {
        let targets = viewModel.contextMenuTargets(for: node)
        if targets.count > 1 {
            let effective = DiskTreeUpdater.collapseNestedTargets(targets)
            let eligibleCount = effective.filter { !viewModel.safetyGuard.isProtectedPath($0.url) }.count
            Button("Reveal \(targets.count) Items in Finder") {
                viewModel.revealNodesInFinder(targets)
            }
            Button("Copy \(targets.count) Paths") {
                viewModel.copyPaths(targets)
            }
            Button("Clear Selection") {
                viewModel.clearFileSelection()
            }
            if viewModel.isCleanupModeUnlocked && eligibleCount > 0 {
                Divider()
                Button("Move \(eligibleCount) Items to Trash…", role: .destructive) {
                    viewModel.requestMoveToTrash(
                        nodes: effective,
                        title: "Move \(eligibleCount) Selected Items to Trash"
                    )
                }
            }
        } else {
            if node.isDirectory {
                Button("Drill Into Folder") {
                    viewModel.navigateInto(node)
                }
            }
            Button("Reveal in Finder") {
                viewModel.revealInFinder(node)
            }
            Button("Copy Path") {
                viewModel.copyPath(node)
            }
            if viewModel.isCleanupModeUnlocked && !viewModel.safetyGuard.isProtectedPath(node.url) {
                Divider()
                Button("Move to Trash…", role: .destructive) {
                    viewModel.requestMoveToTrash(nodes: [node], title: "Move \(node.name) to Trash")
                }
            }
        }
    }
}

private struct FileListRow: View {
    let node: DiskNode
    let maxSize: Int64
    let folderSize: Int64
    let showPath: Bool

    private var barFraction: Double {
        guard maxSize > 0 else { return 0 }
        return min(1.0, max(0.02, Double(node.allocatedSize) / Double(maxSize)))
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: node.isDirectory ? "folder.fill" : node.category.sfSymbol)
                    .font(.subheadline)
                    .foregroundStyle(node.isDirectory ? Color.accentColor : node.category.color)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(node.name)
                            .font(.subheadline.weight(node.isDirectory ? .medium : .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if node.junkClassification != nil {
                            Label("Not Needed", systemImage: "sparkles")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                    }
                    if showPath {
                        Text(node.url.deletingLastPathComponent().path)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if node.isDirectory {
                        Text("\(node.fileCount.formatted()) items")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Circle()
                    .fill(node.category.color)
                    .frame(width: 7, height: 7)
                Text(node.category.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 105, alignment: .leading)

            Text(node.fileExtension.isEmpty ? (node.isDirectory ? "folder" : "—") : ".\(node.fileExtension)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 64, alignment: .leading)

            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(nsColor: .separatorColor).opacity(0.28))
                    Capsule()
                        .fill(node.category.color.opacity(0.85))
                        .frame(width: max(3, 66 * barFraction))
                }
                .frame(width: 66, height: 6)

                VStack(alignment: .trailing, spacing: 0) {
                    Text(node.formattedSize)
                        .font(.caption.weight(.medium).monospacedDigit())
                    if folderSize > 0 {
                        Text(String(format: "%.1f%%", node.percentage(of: folderSize)))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 82, alignment: .trailing)
            }
            .frame(width: 165, alignment: .trailing)

            Text(formattedDate(node.modificationDate))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .trailing)
        }
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
