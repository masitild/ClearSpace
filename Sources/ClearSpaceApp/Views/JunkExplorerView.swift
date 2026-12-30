import ClearSpaceCore
import SwiftUI

struct JunkExplorerView: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @State private var expandedGroups: Set<JunkCategory> = Set(JunkCategory.allCases)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                safetyNoticeBanner

                if viewModel.junkSummary.groups.isEmpty {
                    ContentUnavailableView(
                        "No Potentially Unneeded Files Found",
                        systemImage: "checkmark.seal.fill",
                        description: Text("No caches, logs, temp metadata, installers, or Trash items were detected in this folder.")
                    )
                    .padding(.top, 40)
                } else {
                    summaryGrid

                    VStack(spacing: 12) {
                        ForEach(viewModel.junkSummary.groups) { group in
                            groupCard(group)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var safetyNoticeBanner: some View {
        let unlocked = viewModel.isCleanupModeUnlocked
        return HStack(spacing: 12) {
            Image(systemName: unlocked ? "exclamationmark.shield.fill" : "lock.shield.fill")
                .font(.title2)
                .foregroundStyle(unlocked ? .orange : .green)
            VStack(alignment: .leading, spacing: 2) {
                Text(unlocked ? "Cleanup Mode Unlocked — Move to Trash Only" : "Read-Only Inspection — Nothing Is Deleted")
                    .font(.headline)
                Text(
                    unlocked
                        ? "Found \(ByteFormatting.string(from: viewModel.junkSummary.totalReclaimableBytes)) across \(viewModel.junkSummary.totalItemCount.formatted()) potentially unnecessary items. Every Trash action still requires explicit \"WILL DELETE / WILL MOVE TO TRASH\" confirmation."
                        : "Detected \(ByteFormatting.string(from: viewModel.junkSummary.totalReclaimableBytes)) across \(viewModel.junkSummary.totalItemCount.formatted()) potentially unnecessary items. Click the green shield (⌘⇧S) to unlock Move to Trash."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if unlocked {
                Button("Lock Read-Only") {
                    viewModel.lockReadOnlyMode()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background((unlocked ? Color.orange : Color.green).opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke((unlocked ? Color.orange : Color.green).opacity(0.3), lineWidth: 1)
        )
    }

    private var summaryGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
            ForEach(viewModel.junkSummary.groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: group.category.sfSymbol)
                            .foregroundStyle(group.category.color)
                        Spacer()
                        Text("\(group.itemCount.formatted())")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(ByteFormatting.string(from: group.totalBytes))
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text(group.category.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                )
            }
        }
    }

    private func groupCard(_ group: JunkGroupStat) -> some View {
        let isExpanded = expandedGroups.contains(group.category)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if isExpanded {
                        expandedGroups.remove(group.category)
                    } else {
                        expandedGroups.insert(group.category)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Image(systemName: group.category.sfSymbol)
                            .foregroundStyle(group.category.color)
                        Text(group.category.displayName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("(\(group.itemCount.formatted()) items)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(ByteFormatting.string(from: group.totalBytes))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if viewModel.isCleanupModeUnlocked && !group.items.isEmpty {
                    let isTruncated = group.items.count < group.itemCount
                    Button {
                        viewModel.requestMoveToTrash(
                            nodes: group.items,
                            title: "Move \(group.category.displayName) to Trash"
                        )
                    } label: {
                        Label(
                            isTruncated ? "Trash Top \(group.items.count)…" : "Trash Group…",
                            systemImage: "trash"
                        )
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
            }
            .padding(12)

            if isExpanded {
                Divider()
                if group.items.count < group.itemCount {
                    HStack {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("Showing top \(group.items.count) of \(group.itemCount.formatted()) items. Trash Group only moves the listed items.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.07))
                    Divider()
                }
                LazyVStack(spacing: 0) {
                    ForEach(group.items) { node in
                        HStack(spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                                    .foregroundStyle(node.isDirectory ? Color.accentColor : group.category.color)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(node.name)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        if let safety = node.junkClassification?.safety {
                                            Text(safety.rawValue)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(safety == .highConfidenceSafe ? .green : .orange)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(
                                                    (safety == .highConfidenceSafe ? Color.green : Color.orange).opacity(0.14),
                                                    in: Capsule()
                                                )
                                        }
                                    }
                                    if let reason = node.junkClassification?.reason {
                                        Text(reason)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(node.url.path)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                Text(node.formattedSize)
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .frame(width: 78, alignment: .trailing)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.selectedNode = node
                            }

                            Button {
                                viewModel.revealInFinder(node)
                            } label: {
                                Label("Reveal", systemImage: "arrow.right.circle")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Reveal \(node.name) in Finder")

                            if viewModel.isCleanupModeUnlocked {
                                let protected = viewModel.safetyGuard.isProtectedPath(node.url)
                                Button {
                                    viewModel.requestMoveToTrash(nodes: [node], title: "Move \(node.name) to Trash")
                                } label: {
                                    Label("Trash…", systemImage: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .controlSize(.small)
                                .disabled(protected)
                                .accessibilityLabel("Move \(node.name) to Trash")
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)

                        Divider()
                            .padding(.leading, 40)
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }
}
