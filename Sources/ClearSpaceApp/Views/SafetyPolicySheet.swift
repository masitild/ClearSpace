import ClearSpaceCore
import SwiftUI

struct SafetyPolicySheet: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var auditEntries: [SafetyAuditEntry] = []

    var body: some View {
        let unlocked = viewModel.isCleanupModeUnlocked
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: unlocked ? "exclamationmark.shield.fill" : "lock.shield.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(unlocked ? .orange : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deletion Safety Policy & Mode")
                        .font(.title2.weight(.bold))
                    Text("Mode: \(viewModel.safetyGuard.mode.rawValue) • Move to Trash: \(unlocked ? "Unlocked (this session)" : "Locked")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            // Phase 2 Session Mode Toggle Card
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(unlocked ? "Cleanup Mode Is Active (Move to Trash Only)" : "Read-Only Safe Mode Is Active")
                        .font(.headline)
                        .foregroundStyle(unlocked ? .orange : .green)
                    Text(
                        unlocked
                            ? "You can move non-protected items to macOS Trash after confirming an explicit \"WILL DELETE / WILL MOVE TO TRASH\" dialog. Resets to Read-Only on restart."
                            : "Unlock Cleanup Mode for this session to enable Move to Trash buttons. Protected paths and explicit \"WILL DELETE\" confirmations stay enforced."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if unlocked {
                    Button {
                        viewModel.lockReadOnlyMode()
                    } label: {
                        Label("Lock Read-Only", systemImage: "lock.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                } else {
                    Button {
                        viewModel.unlockCleanupMode()
                    } label: {
                        Label("Unlock Cleanup Mode", systemImage: "lock.open.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
            }
            .padding(14)
            .background((unlocked ? Color.orange : Color.green).opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke((unlocked ? Color.orange : Color.green).opacity(0.35), lineWidth: 1)
            )

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("LAYER 1 — WORKSPACE AGENT HOOK")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    hookRow(
                        title: ".agents/hooks.json + deletion_guard.py",
                        description: "Intercepts destructive shell commands and destructive Swift API writes into Sources/, forcing an explicit \"WILL DELETE\" permission prompt.",
                        status: "Active"
                    )

                    Text("LAYER 2 — IN-APP SAFETY GUARD HOOKS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)

                    ForEach(Array(viewModel.safetyGuard.activeHooks.enumerated()), id: \.offset) { _, hook in
                        let statusText: String = {
                            if hook.name.contains("Read-Only") && unlocked {
                                return "Unlocked"
                            }
                            return "Enforced"
                        }()
                        hookRow(
                            title: hook.name,
                            description: hook.summary,
                            status: statusText,
                            tint: statusText == "Unlocked" ? .orange : .green
                        )
                    }

                    Text("SAFETY AUDIT LOG")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)

                    if auditEntries.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Zero mode changes or Trash actions recorded.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(auditEntries) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(entry.outcome.rawValue)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(entry.outcome == .trashFailed ? .red : .orange)
                                        Spacer()
                                        Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(entry.targetSummary)
                                        .font(.caption2.monospaced())
                                    Text(entry.reason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 640, height: 560)
        .task {
            await reloadAuditLog()
        }
        .onChange(of: viewModel.isCleanupModeUnlocked) { _, _ in
            Task { await reloadAuditLog() }
        }
    }

    private func reloadAuditLog() async {
        let guardRef = viewModel.safetyGuard
        let loaded = await Task.detached(priority: .utility) {
            Array(guardRef.auditLog.reversed())
        }.value
        auditEntries = loaded
    }

    private func hookRow(title: String, description: String, status: String, tint: Color = .green) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: tint == .orange ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                .foregroundStyle(tint)
                .font(.title3)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(status)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.14), in: Capsule())
                }
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
    }
}
