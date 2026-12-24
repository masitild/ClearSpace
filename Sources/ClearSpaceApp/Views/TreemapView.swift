import ClearSpaceCore
import SwiftUI

struct TreemapView: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @State private var hoveredNode: DiskNode?

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.displayedNodes.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    let pad = 8.0
                    let usableW = max(1, Double(geo.size.width) - pad * 2)
                    let usableH = max(1, Double(geo.size.height) - pad * 2)
                    let rects = TreemapLayout.compute(
                        nodes: viewModel.displayedNodes,
                        bounds: (width: usableW, height: usableH),
                        maxItems: 64
                    )

                    ZStack(alignment: .topLeading) {
                        ForEach(rects) { rect in
                            TreemapTileView(
                                rect: rect,
                                isSelected: viewModel.selectedNode?.id == rect.node.id,
                                isHovered: hoveredNode?.id == rect.node.id
                            )
                            .frame(width: max(0, rect.width - 2), height: max(0, rect.height - 2))
                            .offset(x: pad + rect.x + 1, y: pad + rect.y + 1)
                            .onHover { inside in
                                if inside {
                                    hoveredNode = rect.node
                                } else if hoveredNode?.id == rect.node.id {
                                    hoveredNode = nil
                                }
                            }
                            .onTapGesture(count: 2) {
                                viewModel.navigateInto(rect.node)
                            }
                            .onTapGesture(count: 1) {
                                viewModel.selectedNode = rect.node
                            }
                            .contextMenu {
                                if rect.node.isDirectory {
                                    Button("Drill Into Folder") {
                                        viewModel.navigateInto(rect.node)
                                    }
                                }
                                Button("Reveal in Finder") {
                                    viewModel.revealInFinder(rect.node)
                                }
                                Button("Copy Path") {
                                    viewModel.copyPath(rect.node)
                                }
                                if viewModel.isCleanupModeUnlocked && !viewModel.safetyGuard.isProtectedPath(rect.node.url) {
                                    Divider()
                                    Button("Move to Trash…", role: .destructive) {
                                        viewModel.requestMoveToTrash(nodes: [rect.node], title: "Move \(rect.node.name) to Trash")
                                    }
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(tileAccessibilityLabel(rect.node))
                            .accessibilityValue(String(format: "%.1f percent of folder", rect.percentage))
                            .accessibilityHint(rect.node.isDirectory ? "Double-click to open folder, or click to inspect." : "Click to inspect item details.")
                            .accessibilityAddTraits(viewModel.selectedNode?.id == rect.node.id ? [.isButton, .isSelected] : [.isButton])
                            .accessibilityAction(named: rect.node.isDirectory ? "Open Folder" : "Select") {
                                if rect.node.isDirectory {
                                    viewModel.navigateInto(rect.node)
                                } else {
                                    viewModel.selectedNode = rect.node
                                }
                            }
                            .accessibilityAction(named: "Reveal in Finder") {
                                viewModel.revealInFinder(rect.node)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .background(Color(nsColor: .underPageBackgroundColor))

                Divider()
                hoverStatusBar
                Divider()
                legendBar
            }
        }
    }

    private func tileAccessibilityLabel(_ node: DiskNode) -> String {
        var parts = [node.name, node.formattedSize, node.category.displayName]
        if node.isDirectory {
            parts.append("folder with \(node.fileCount.formatted()) files")
        }
        if let junk = node.junkClassification {
            parts.append("potentially unneeded: \(junk.category.displayName)")
        }
        return parts.joined(separator: ", ")
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "No Matching Items",
            systemImage: "square.grid.2x2",
            description: Text(
                viewModel.criteria.isActive
                    ? "Try adjusting or resetting your active filters."
                    : "This folder appears to be empty or restricted."
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hoverStatusBar: some View {
        HStack(spacing: 10) {
            if let active = hoveredNode ?? viewModel.selectedNode {
                Circle()
                    .fill(active.category.color)
                    .frame(width: 9, height: 9)
                Text(active.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(active.formattedSize)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if viewModel.currentFolderBytes > 0 {
                    Text(String(format: "(%.1f%% of folder)", active.percentage(of: viewModel.currentFolderBytes)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                if active.isDirectory {
                    Text("• \(active.fileCount.formatted()) files (double-click to open)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let junk = active.junkClassification {
                    Label(junk.category.displayName, systemImage: "sparkles")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
            } else {
                Text("Hover to inspect • Click to select • Double-click a folder to zoom in")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var legendBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(FileCategory.allCases) { category in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(category.color)
                            .frame(width: 10, height: 10)
                        Text(category.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("Potentially Unneeded")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct TreemapTileView: View {
    let rect: TreemapRect
    let isSelected: Bool
    let isHovered: Bool

    private var showTitle: Bool {
        rect.width >= 58 && rect.height >= 26
    }

    private var showSize: Bool {
        rect.width >= 64 && rect.height >= 42
    }

    private var showJunkBadge: Bool {
        rect.node.reclaimableSize > 0 && rect.width >= 40 && rect.height >= 24
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5)
                .fill(
                    LinearGradient(
                        colors: [
                            rect.node.category.color.opacity(isHovered ? 0.98 : 0.84),
                            rect.node.category.color.opacity(isHovered ? 0.82 : 0.68),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if isSelected || isHovered {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.8), lineWidth: isSelected ? 2.5 : 1.5)
            } else {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.black.opacity(0.16), lineWidth: 0.75)
            }

            if showTitle {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if rect.node.isDirectory {
                            Image(systemName: "folder.fill")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        Text(rect.node.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if showJunkBadge {
                            Image(systemName: "sparkles")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                        }
                    }
                    if showSize {
                        Text(rect.node.formattedSize)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                }
                .padding(6)
            } else if showJunkBadge {
                Image(systemName: "sparkles")
                    .font(.system(size: 9))
                    .foregroundStyle(.yellow)
                    .padding(3)
            }
        }
        .contentShape(Rectangle())
    }
}
