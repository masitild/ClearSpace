import ClearSpaceCore
import SwiftUI

struct SafetyPolicySheet: View {
    @Bindable var viewModel: DiskExplorerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deletion Safety Policy & Active Hooks")
                        .font(.title2.weight(.bold))
                    Text("Mode: \(viewModel.safetyGuard.mode.rawValue) • Deletion Enabled: No")
                        .font(.subheadline)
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
                VStack(alignment: .leading, spacing: 14) {
                    Text("LAYER 1 — WORKSPACE AGENT HOOK")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    hookRow(
                        title: ".agents/hooks.json + deletion_guard.py",
                        description: "Intercepts destructive shell commands (rm, rmdir, unlink, find -delete, git clean, Trash moves) and destructive Swift API writes into Sources/, forcing an explicit \"WILL DELETE\" permission prompt.",
                        status: "Active"
                    )

                    Text("LAYER 2 — IN-APP SAFETY GUARD HOOKS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)

                    ForEach(Array(viewModel.safetyGuard.activeHooks.enumerated()), id: \.offset) { _, hook in
                        hookRow(
                            title: hook.name,
                            description: hook.summary,
                            status: "Enforced"
                        )
                    }

                    Text("SAFETY AUDIT LOG")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)

                    let log = viewModel.safetyGuard.auditLog
                    if log.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Zero deletion attempts recorded. ClearSpace is running purely in read-only inspection mode.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        ForEach(log.reversed()) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(entry.outcome.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                    Spacer()
                                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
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
        .padding(22)
        .frame(width: 600, height: 500)
    }

    private func hookRow(title: String, description: String, status: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(.green)
                .font(.title3)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(status)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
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
