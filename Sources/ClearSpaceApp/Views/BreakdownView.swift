import Charts
import ClearSpaceCore
import SwiftUI

struct BreakdownView: View {
    @Bindable var viewModel: DiskExplorerViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                reclaimableBannerCard
                duplicatesBannerCard

                HStack(alignment: .top, spacing: 18) {
                    categoryDonutCard
                        .frame(maxWidth: .infinity)
                    topExtensionsCard
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var reclaimableBannerCard: some View {
        HStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
                .frame(width: 52, height: 52)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 3) {
                Text("Potentially Unneeded / Useless Files")
                    .font(.headline)
                Text("\(ByteFormatting.string(from: viewModel.junkSummary.totalReclaimableBytes)) across \(viewModel.junkSummary.totalItemCount.formatted()) items (caches, build artifacts, logs, installers, Trash)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Inspect Details") {
                viewModel.activeViewMode = .notNeeded
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private var duplicatesBannerCard: some View {
        HStack(spacing: 16) {
            Image(systemName: "doc.on.doc.fill")
                .font(.system(size: 24))
                .foregroundStyle(.purple)
                .frame(width: 52, height: 52)
                .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 3) {
                Text("Duplicate Files (Exact SHA-256)")
                    .font(.headline)
                if let report = viewModel.duplicateReport {
                    Text("\(ByteFormatting.string(from: report.totalWastedBytes)) wasted across \(report.groups.count.formatted()) groups (\(report.totalDuplicateFiles.formatted()) extra copies)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Scan byte-for-byte identical copies (hardlink-safe, read-only).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(viewModel.duplicateReport == nil ? "Find Duplicates" : "View Duplicates") {
                viewModel.activeViewMode = .duplicates
                if viewModel.duplicateReport == nil && !viewModel.isScanningDuplicates {
                    viewModel.startDuplicateScan()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.purple.opacity(0.3), lineWidth: 1)
        )
    }

    private var categoryDonutCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Space by File Type")
                    .font(.headline)
                Spacer()
                Text("Click a type to filter")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if viewModel.categoryStats.isEmpty {
                Text("No file data available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 220)
            } else {
                Chart(viewModel.categoryStats) { stat in
                    SectorMark(
                        angle: .value("Bytes", stat.totalBytes),
                        innerRadius: .ratio(0.58),
                        angularInset: 1.5
                    )
                    .foregroundStyle(stat.category.color)
                    .cornerRadius(4)
                }
                .frame(height: 220)
                .accessibilityLabel("Disk space by file type donut chart")
                .accessibilityValue(viewModel.categoryStats.prefix(5).map { "\($0.category.displayName) \(ByteFormatting.string(from: $0.totalBytes))" }.joined(separator: ", "))

                VStack(spacing: 6) {
                    ForEach(viewModel.categoryStats) { stat in
                        Button {
                            viewModel.toggleCategoryFilter(stat.category)
                            viewModel.activeViewMode = .fileList
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(stat.category.color)
                                    .frame(width: 9, height: 9)
                                Text(stat.category.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(stat.fileCount.formatted()) files")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(ByteFormatting.string(from: stat.totalBytes))
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .frame(width: 72, alignment: .trailing)
                                Text(String(format: "%.1f%%", stat.percentage))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                viewModel.criteria.selectedCategories.contains(stat.category)
                                    ? stat.category.color.opacity(0.15)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var topExtensionsCard: some View {
        let topStats = Array(viewModel.extensionStats.prefix(12))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Top File Formats (Extensions)")
                    .font(.headline)
                Spacer()
                Text("Click a format to filter")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if topStats.isEmpty {
                Text("No extension data available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 220)
            } else {
                Chart(topStats) { stat in
                    BarMark(
                        x: .value("Bytes", stat.totalBytes),
                        y: .value("Format", stat.displayLabel)
                    )
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(4)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let bytes = value.as(Int64.self) {
                                Text(ByteFormatting.string(from: bytes))
                                    .font(.caption2)
                            }
                        }
                    }
                }
                .frame(height: 220)
                .accessibilityLabel("Top file formats bar chart")
                .accessibilityValue(topStats.prefix(5).map { "\($0.displayLabel) \(ByteFormatting.string(from: $0.totalBytes))" }.joined(separator: ", "))

                VStack(spacing: 5) {
                    ForEach(topStats) { stat in
                        Button {
                            if !stat.fileExtension.isEmpty {
                                viewModel.toggleExtensionFilter(stat.fileExtension)
                                viewModel.activeViewMode = .fileList
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(stat.displayLabel)
                                    .font(.caption.monospaced().weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(stat.fileCount.formatted()) files")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(ByteFormatting.string(from: stat.totalBytes))
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .frame(width: 72, alignment: .trailing)
                                Text(String(format: "%.1f%%", stat.percentage))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                viewModel.criteria.selectedExtensions.contains(stat.fileExtension)
                                    ? Color.accentColor.opacity(0.15)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
}
