import ClearSpaceCore
import SwiftUI

struct AccessPrecheckSheet: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised.shield.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Folder Access & Permissions (Read-Only)")
                        .font(.title2.weight(.bold))
                    Text("Pre-approve folders you want to inspect so scans run uninterrupted. ClearSpace never asks for root or modifies files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            ScrollView {
                VStack(spacing: 8) {
                    if viewModel.accessItems.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Checking folder access…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                    } else {
                        ForEach(viewModel.accessItems) { item in
                            accessRow(item)
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    viewModel.refreshAccessStatus()
                } label: {
                    Label("Check & Request Access", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .help("Probes standard folders so macOS can show any needed permission prompts up front.")
                .accessibilityHint("Checks readability of standard folders and prompts macOS for access if required.")

                Button {
                    viewModel.openFullDiskAccessSettings()
                } label: {
                    Label("Full Disk Access Settings…", systemImage: "gearshape")
                }
                .buttonStyle(.bordered)
                .help("Optional: opens System Settings > Privacy & Security > Full Disk Access.")

                Spacer()

                Button {
                    dismiss()
                    viewModel.startHotspotsScan()
                } label: {
                    Label("Scan Hotspots Now", systemImage: "flame.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isAnyScanRunning)
            }
        }
        .padding(22)
        .frame(width: 620, height: 480)
        .onAppear {
            viewModel.refreshAccessStatus()
        }
    }

    private func accessRow(_ item: FolderAccessItem) -> some View {
        let statusColor: Color
        let statusIcon: String
        switch item.status {
        case .accessible:
            statusColor = .green
            statusIcon = "checkmark.circle.fill"
        case .restricted:
            statusColor = .orange
            statusIcon = "lock.fill"
        case .notPresent:
            statusColor = .secondary
            statusIcon = "minus.circle"
        }

        return HStack(spacing: 12) {
            Image(systemName: item.sfSymbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                    if item.isOptionalFullDiskAccess {
                        Text("Optional")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color(nsColor: .separatorColor).opacity(0.25), in: Capsule())
                    }
                }
                Text(item.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(item.url.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Label(item.status.rawValue, systemImage: statusIcon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(statusColor.opacity(0.14), in: Capsule())
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.status.rawValue)\(item.isOptionalFullDiskAccess ? ", optional" : "")")
    }
}
