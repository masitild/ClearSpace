import ClearSpaceCore
import SwiftUI

struct PendingTrashBatch: Identifiable {
    let id = UUID()
    let title: String
    let nodes: [DiskNode]
    let totalBytes: Int64
    let skippedProtectedCount: Int
    let disclosureStatement: String
    let keepConstraint: DuplicateKeepConstraint?

    init(
        title: String,
        nodes: [DiskNode],
        totalBytes: Int64,
        skippedProtectedCount: Int,
        disclosureStatement: String,
        keepConstraint: DuplicateKeepConstraint? = nil
    ) {
        self.title = title
        self.nodes = nodes
        self.totalBytes = totalBytes
        self.skippedProtectedCount = skippedProtectedCount
        self.disclosureStatement = disclosureStatement
        self.keepConstraint = keepConstraint
    }
}

struct TrashConfirmationSheet: View {
    @Bindable var viewModel: DiskExplorerViewModel
    let batch: PendingTrashBatch

    @Environment(\.dismiss) private var dismiss
    @State private var userConfirmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "trash.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("WILL MOVE TO TRASH")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.red)
                    Text("WILL DELETE from current location — \(batch.nodes.count) item(s) totaling \(ByteFormatting.string(from: batch.totalBytes))")
                        .font(.subheadline.weight(.semibold))
                    Text("Items are moved to macOS Trash (recoverable with \"Put Back\" in Finder). No permanent deletion is performed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let keep = batch.keepConstraint {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                    Text("Keeping verified copy (SHA-256 re-checked before moving extras): \(keep.keptURL.path)")
                        .font(.caption2.monospaced())
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }

            if batch.skippedProtectedCount > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.blue)
                    Text("\(batch.skippedProtectedCount) protected system path(s) were automatically excluded by SafetyGuard.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            Text("EXACT PATHS (\(batch.nodes.count))")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(batch.nodes) { node in
                        HStack(spacing: 8) {
                            Image(systemName: node.isDirectory ? "folder.fill" : node.category.sfSymbol)
                                .foregroundStyle(node.isDirectory ? Color.accentColor : node.category.color)
                                .frame(width: 16)
                            Text(node.url.path)
                                .font(.caption2.monospaced())
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer()
                            Text(node.formattedSize)
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .frame(maxHeight: 220)

            Divider()

            Toggle(isOn: $userConfirmed) {
                Text("I confirm this action WILL DELETE from current location and WILL MOVE TO TRASH the \(batch.nodes.count) listed item(s) (\(ByteFormatting.string(from: batch.totalBytes))).")
                    .font(.caption.weight(.medium))
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel("Confirm moving \(batch.nodes.count) items totaling \(ByteFormatting.string(from: batch.totalBytes)) to Trash")

            HStack {
                Button("Cancel") {
                    viewModel.activeSheet = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(viewModel.isExecutingTrash)

                Spacer()

                if viewModel.isExecutingTrash {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    viewModel.confirmAndExecutePendingTrash(expectedBatchID: batch.id)
                } label: {
                    Label("Move to Trash", systemImage: "trash.fill")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!userConfirmed || viewModel.isExecutingTrash)
                .accessibilityHint("Moves the explicitly confirmed items to macOS Trash.")
            }
        }
        .padding(22)
        .frame(width: 640, height: 500)
        .onChange(of: batch.id) { _, _ in
            userConfirmed = false
        }
    }
}
