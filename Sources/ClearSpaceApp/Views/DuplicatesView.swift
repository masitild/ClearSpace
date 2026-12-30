import ClearSpaceCore
import SwiftUI

struct DuplicatesView: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @State private var expandedGroupIDs: Set<UUID> = []
    @State private var collapsedGroupIDs: Set<UUID> = []

    private let thresholdOptions: [(label: String, bytes: Int64)] = [
        ("≥ 100 KB", 100_000),
        ("≥ 1 MB", 1_000_000),
        ("≥ 10 MB", 10_000_000),
        ("≥ 50 MB", 50_000_000),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerControlsCard

                if viewModel.isScanningDuplicates {
                    progressCard
                }

                if let error = viewModel.duplicateError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }

                if let report = viewModel.duplicateReport {
                    summaryBanner(report)

                    if report.groups.isEmpty {
                        ContentUnavailableView(
                            "No Duplicate Files Found",
                            systemImage: "checkmark.seal.fill",
                            description: Text("No byte-for-byte identical files ≥ \(ByteFormatting.string(from: report.minFileSizeBytes)) were detected in this folder.")
                        )
                        .padding(.top, 30)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(report.groups) { group in
                                duplicateGroupCard(group)
                            }
                        }
                    }
                } else if !viewModel.isScanningDuplicates {
                    ContentUnavailableView {
                        Label("Ready to Detect Duplicate Files", systemImage: "doc.on.doc")
                    } description: {
                        Text("ClearSpace compares files in 3 read-only stages: exact size, hardlink + header/footer fingerprint, and full streaming SHA-256 verification.")
                    } actions: {
                        Button("Scan for Duplicates") {
                            viewModel.startDuplicateScan()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                    }
                    .padding(.top, 36)
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .onChange(of: viewModel.duplicateReport?.groups.map(\.id)) { _, _ in
            expandedGroupIDs.removeAll()
            collapsedGroupIDs.removeAll()
        }
    }

    private var headerControlsCard: some View {
        let unlocked = viewModel.isCleanupModeUnlocked
        return HStack(spacing: 14) {
            Image(systemName: unlocked ? "exclamationmark.shield.fill" : "lock.shield.fill")
                .font(.title2)
                .foregroundStyle(unlocked ? .orange : .green)

            VStack(alignment: .leading, spacing: 2) {
                Text(unlocked ? "Duplicate File Detection — Cleanup Mode (Move to Trash)" : "Duplicate File Detection (Read-Only)")
                    .font(.headline)
                Text(
                    unlocked
                        ? "Exact SHA-256 matches excluding Trash. Keeping the oldest copy is re-verified before moving extras to Trash."
                        : "Finds exact SHA-256 matches without modifying or deleting any file. Trash and hardlinks are excluded."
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

            Picker("Min Size", selection: $viewModel.duplicateMinSizeBytes) {
                ForEach(thresholdOptions, id: \.bytes) { opt in
                    Text(opt.label).tag(opt.bytes)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 112)
            .disabled(viewModel.isScanningDuplicates)

            Toggle("Skip .app internals", isOn: $viewModel.skipInsidePackages)
                .font(.caption)
                .toggleStyle(.checkbox)
                .disabled(viewModel.isScanningDuplicates)

            if viewModel.isScanningDuplicates {
                Button("Stop") {
                    viewModel.cancelDuplicateScan()
                }
                .buttonStyle(.bordered)
            } else {
                Button(viewModel.duplicateReport == nil ? "Scan for Duplicates" : "Rescan") {
                    viewModel.startDuplicateScan()
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }

    private var progressCard: some View {
        let p = viewModel.duplicateProgress
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text(p.stage)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if p.totalCandidates > 0 {
                    Text("\(p.candidatesExamined) / \(p.totalCandidates) files")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if p.totalCandidates > 0 {
                ProgressView(value: Double(p.candidatesExamined), total: Double(max(1, p.totalCandidates)))
            }
            if p.groupsFound > 0 {
                Text("\(p.groupsFound) duplicate groups found so far • \(ByteFormatting.string(from: p.wastedBytesFound)) wasted")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.purple)
            }
        }
        .padding(12)
        .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func summaryBanner(_ report: DuplicateReport) -> some View {
        HStack(spacing: 18) {
            statPill(title: "Wasted Space", value: ByteFormatting.string(from: report.totalWastedBytes), color: .purple)
            statPill(title: "Duplicate Groups", value: report.groups.count.formatted(), color: .primary)
            statPill(title: "Extra Copies", value: report.totalDuplicateFiles.formatted(), color: .primary)
            if report.skippedHardlinkCount > 0 {
                statPill(title: "Hardlinks Skipped", value: report.skippedHardlinkCount.formatted(), color: .secondary)
            }
            Spacer()
            Text(String(format: "Verified in %.2fs", report.durationSeconds))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color.purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.purple.opacity(0.28), lineWidth: 1)
        )
    }

    private func statPill(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(color)
        }
    }

    private func duplicateGroupCard(_ group: DuplicateGroup) -> some View {
        let defaultExpanded = (viewModel.duplicateReport?.groups.count ?? 0) <= 10
        let isExpanded = defaultExpanded
            ? !collapsedGroupIDs.contains(group.id)
            : expandedGroupIDs.contains(group.id)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if defaultExpanded {
                        if collapsedGroupIDs.contains(group.id) {
                            collapsedGroupIDs.remove(group.id)
                        } else {
                            collapsedGroupIDs.insert(group.id)
                        }
                    } else {
                        if expandedGroupIDs.contains(group.id) {
                            expandedGroupIDs.remove(group.id)
                        } else {
                            expandedGroupIDs.insert(group.id)
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Image(systemName: "doc.on.doc.fill")
                            .foregroundStyle(.purple)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(group.files.first?.name ?? "Duplicate Set")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(group.fileCount) copies • \(ByteFormatting.string(from: group.allocatedSize)) each • SHA-256 \(group.shortHash)…")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Text("\(ByteFormatting.string(from: group.wastedBytes)) wasted")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.purple)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if viewModel.isCleanupModeUnlocked && group.files.count > 1 {
                    let kept = group.files[0]
                    let extras = Array(group.files.dropFirst())
                    Button {
                        viewModel.requestMoveToTrash(
                            nodes: extras,
                            title: "Trash \(extras.count) Extra Copies (Keep Oldest)",
                            keepConstraint: DuplicateKeepConstraint(keptURL: kept.url, expectedSHA256: group.sha256)
                        )
                    } label: {
                        Label("Trash Extras…", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                    .help("Moves duplicate copies to Trash while keeping and verifying the oldest copy.")
                }
            }
            .padding(12)

            if isExpanded {
                Divider()
                VStack(spacing: 0) {
                    ForEach(Array(group.files.enumerated()), id: \.element.id) { idx, node in
                        HStack(spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: node.category.sfSymbol)
                                    .foregroundStyle(node.category.color)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(node.name)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        if idx == 0 {
                                            Text("Oldest")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.green)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.green.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    Text(node.url.path)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                if let mod = node.modificationDate {
                                    Text(mod.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.selectedNode = node
                            }

                            Button {
                                viewModel.copyPath(node)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Copy full path to clipboard")
                            .accessibilityLabel("Copy path for \(node.name)")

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
                                let keptPeer = group.files.first(where: { $0.id != node.id })
                                Button {
                                    viewModel.requestMoveToTrash(
                                        nodes: [node],
                                        title: "Move \(node.name) to Trash",
                                        keepConstraint: keptPeer.map {
                                            DuplicateKeepConstraint(keptURL: $0.url, expectedSHA256: group.sha256)
                                        }
                                    )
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
                        .padding(.vertical, 7)

                        if idx < group.files.count - 1 {
                            Divider()
                                .padding(.leading, 42)
                        }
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
