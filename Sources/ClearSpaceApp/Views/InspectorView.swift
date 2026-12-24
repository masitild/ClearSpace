import ClearSpaceCore
import SwiftUI

struct InspectorView: View {
    @Bindable var viewModel: DiskExplorerViewModel

    var body: some View {
        ScrollView {
            if let node = viewModel.selectedNode {
                VStack(alignment: .leading, spacing: 16) {
                    header(node)
                    Divider()
                    metadataGrid(node)

                    if node.isShallowSummary {
                        Divider()
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Quick Scan Summary")
                                    .font(.caption.weight(.semibold))
                                Text("Total size and count are summed accurately. Open to inspect deeper files inside.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let junk = node.junkClassification {
                        Divider()
                        junkCard(junk, reclaimable: node.reclaimableSize)
                    } else if node.reclaimableSize > 0 {
                        Divider()
                        nestedReclaimableCard(node.reclaimableSize)
                    }

                    Divider()
                    safetyCard(node)
                    Divider()
                    actionsSection(node)
                }
                .padding(16)
            } else {
                ContentUnavailableView(
                    "Nothing Selected",
                    systemImage: "cursorarrow.click",
                    description: Text("Select any file or folder to inspect its size, format, and safety status.")
                )
                .frame(maxWidth: .infinity, minHeight: 300)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func header(_ node: DiskNode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: node.isDirectory ? "folder.fill" : node.category.sfSymbol)
                    .font(.title)
                    .foregroundStyle(node.isDirectory ? Color.accentColor : node.category.color)
                    .frame(width: 42, height: 42)
                    .background(
                        (node.isDirectory ? Color.accentColor : node.category.color).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text(node.category.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(node.url.path)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
    }

    private func metadataGrid(_ node: DiskNode) -> some View {
        VStack(spacing: 8) {
            infoRow("Size on Disk", node.formattedSize)
            infoRow("Logical Size", node.formattedLogicalSize)
            if viewModel.currentFolderBytes > 0 {
                infoRow("Share of Folder", String(format: "%.2f%%", node.percentage(of: viewModel.currentFolderBytes)))
            }
            infoRow("Kind", node.isPackage ? "macOS Package" : (node.isDirectory ? "Folder" : "File"))
            infoRow("Format", node.fileExtension.isEmpty ? "—" : ".\(node.fileExtension)")
            infoRow("Files Inside", node.fileCount.formatted())
            if let modified = node.modificationDate {
                infoRow("Modified", modified.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
                .multilineTextAlignment(.trailing)
        }
    }

    private func junkCard(_ junk: JunkClassification, reclaimable: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(junk.category.displayName, systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Text(junk.safety.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(junk.safety == .highConfidenceSafe ? .green : .orange)
            }
            Text(junk.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Estimated space: \(ByteFormatting.string(from: reclaimable))")
                .font(.caption.weight(.medium).monospacedDigit())
        }
        .padding(10)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func nestedReclaimableCard(_ reclaimable: Int64) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Contains Potentially Unneeded Files")
                    .font(.caption.weight(.semibold))
                Text("\(ByteFormatting.string(from: reclaimable)) nested inside")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func safetyCard(_ node: DiskNode) -> some View {
        let protected = viewModel.safetyGuard.isProtectedPath(node.url)
        let unlocked = viewModel.isCleanupModeUnlocked
        let tint: Color = protected ? .blue : (unlocked ? .orange : .green)
        let icon = protected ? "shield.lefthalf.filled" : (unlocked ? "exclamationmark.shield.fill" : "lock.shield.fill")
        let title = protected ? "Protected System Path" : (unlocked ? "Cleanup Mode Unlocked" : "Read-Only Lock Active")
        let subtitle = protected
            ? "Blocked by ProtectedSystemPathHook."
            : (unlocked ? "Move to Trash requires explicit confirmation." : "Nothing can be deleted while locked.")
        return HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func actionsSection(_ node: DiskNode) -> some View {
        VStack(spacing: 8) {
            if node.isDirectory {
                Button {
                    viewModel.navigateInto(node)
                } label: {
                    Label(
                        node.isShallowSummary ? "Deep Scan Folder" : "Open Folder in ClearSpace",
                        systemImage: node.isShallowSummary ? "bolt.badge.clock.fill" : "folder.badge.gearshape"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            Button {
                viewModel.revealInFinder(node)
            } label: {
                Label("Reveal in Finder", systemImage: "arrow.right.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                viewModel.copyPath(node)
            } label: {
                Label("Copy Full Path", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            if viewModel.isCleanupModeUnlocked {
                let protected = viewModel.safetyGuard.isProtectedPath(node.url)
                Button {
                    viewModel.requestMoveToTrash(nodes: [node], title: "Move \(node.name) to Trash")
                } label: {
                    Label("Move to Trash…", systemImage: "trash.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(protected)
                .help(protected ? "Protected system path cannot be moved to Trash." : "Opens explicit confirmation dialog before moving to Trash.")
            } else {
                Text("Read-Only Mode active. Click the green shield (⌘⇧S) to unlock Move to Trash.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
    }
}
