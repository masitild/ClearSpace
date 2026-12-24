import ClearSpaceCore
import SwiftUI

struct BreadcrumbBar: View {
    @Bindable var viewModel: DiskExplorerViewModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.navigateUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!viewModel.canNavigateUp)
            .help("Go up one folder (⌘↑)")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(viewModel.navigationStack.enumerated()), id: \.element.id) { index, node in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            viewModel.navigateToBreadcrumb(index: index)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: index == 0 ? "internaldrive" : "folder.fill")
                                    .font(.caption2)
                                    .foregroundStyle(index == viewModel.navigationStack.count - 1 ? Color.accentColor : .secondary)
                                Text(node.name)
                                    .font(.caption.weight(index == viewModel.navigationStack.count - 1 ? .semibold : .regular))
                                    .foregroundStyle(index == viewModel.navigationStack.count - 1 ? .primary : .secondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                index == viewModel.navigationStack.count - 1 ? Color.accentColor.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            if viewModel.skippedPermissionCount > 0 {
                Text("\(viewModel.skippedPermissionCount) restricted")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Some macOS folders require Full Disk Access in System Settings > Privacy & Security.")
            }

            Text("\(viewModel.filterResult.totalMatchedCount.formatted()) items · \(ByteFormatting.string(from: viewModel.filterResult.totalMatchedBytes))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Picker("Scope", selection: $viewModel.criteria.scope) {
                ForEach(BrowseScope.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 145)

            Picker("Sort", selection: $viewModel.criteria.sortOption) {
                ForEach(SortOption.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 165)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }
}
