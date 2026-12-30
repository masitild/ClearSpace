import ClearSpaceCore
import SwiftUI

struct FileListView: View {
    @Bindable var viewModel: DiskExplorerViewModel

    private var maxDisplayedSize: Int64 {
        viewModel.displayedNodes.map(\.allocatedSize).max() ?? 1
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.filterResult.isTruncated {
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
                Divider()
            }

            // Header Row
            HStack(spacing: 10) {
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

            Divider()

            if viewModel.displayedNodes.isEmpty {
                ContentUnavailableView(
                    "No Matching Files",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Adjust your search or filters to see files in this location.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let maxSize = maxDisplayedSize
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(viewModel.displayedNodes) { node in
                            FileListRow(
                                node: node,
                                maxSize: maxSize,
                                folderSize: viewModel.currentFolderBytes,
                                isSelected: viewModel.selectedNode?.id == node.id,
                                showPath: viewModel.criteria.scope == .allMatchingFiles
                            )
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                viewModel.navigateInto(node)
                            }
                            .onTapGesture(count: 1) {
                                viewModel.selectedNode = node
                            }
                            .contextMenu {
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
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(node.name), \(node.formattedSize), \(node.category.displayName)\(node.junkClassification != nil ? ", potentially unneeded" : "")")
                            .accessibilityAddTraits(viewModel.selectedNode?.id == node.id ? [.isButton, .isSelected] : [.isButton])
                            .accessibilityAction {
                                if node.isDirectory {
                                    viewModel.navigateInto(node)
                                } else {
                                    viewModel.selectedNode = node
                                }
                            }
                            .accessibilityAction(named: "Reveal in Finder") {
                                viewModel.revealInFinder(node)
                            }
                            Divider()
                                .padding(.leading, 36)
                        }
                    }
                }
            }
        }
    }
}

private struct FileListRow: View {
    let node: DiskNode
    let maxSize: Int64
    let folderSize: Int64
    let isSelected: Bool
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
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
