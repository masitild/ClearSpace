import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct ClearSpaceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = DiskExplorerViewModel()

    var body: some Scene {
        WindowGroup("ClearSpace") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 1080, minHeight: 700)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder to Scan…") {
                    viewModel.chooseCustomFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(viewModel.isExecutingTrash)

                Button("Scan Big Unneeded Hotspots") {
                    viewModel.startHotspotsScan()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(viewModel.isAnyScanRunning)

                Button("Quick Scan (Upper Folders)") {
                    viewModel.startQuickScanAll()
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(viewModel.isAnyScanRunning)

                Button("Scan All (Full Mac + Duplicates)") {
                    viewModel.startScanAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(viewModel.isAnyScanRunning)

                Button("Rescan Current Location") {
                    viewModel.rescanCurrentRoot()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(viewModel.rootNode == nil || viewModel.isAnyScanRunning)
            }

            CommandMenu("Navigate") {
                Button("Go Up One Folder") {
                    viewModel.navigateUp()
                }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(!viewModel.canNavigateUp)

                Button("Go Back to Root") {
                    viewModel.navigateToBreadcrumb(index: 0)
                }
                .keyboardShortcut(.home, modifiers: [.command])
                .disabled(!viewModel.canNavigateUp)

                Button("Reveal Selected in Finder") {
                    if viewModel.activeViewMode == .fileList && viewModel.selectedNodesInList.count > 1 {
                        viewModel.revealNodesInFinder(viewModel.selectedNodesInList)
                    } else if let node = viewModel.selectedNode {
                        viewModel.revealInFinder(node)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(viewModel.selectedNode == nil && viewModel.selectedNodesInList.isEmpty)

                Button("Select All Visible Files") {
                    viewModel.activeViewMode = .fileList
                    viewModel.selectAllDisplayedFiles()
                }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(viewModel.displayedNodes.isEmpty)

                Button("Clear Selection") {
                    viewModel.clearFileSelection()
                }
                .disabled(viewModel.selectedNodesInList.count <= 1)

                Divider()

                Button("Treemap View") {
                    viewModel.activeViewMode = .treemap
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Breakdown Charts") {
                    viewModel.activeViewMode = .breakdown
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Files List") {
                    viewModel.activeViewMode = .fileList
                }
                .keyboardShortcut("3", modifiers: [.command])

                Button("Not Needed Files") {
                    viewModel.activeViewMode = .notNeeded
                }
                .keyboardShortcut("4", modifiers: [.command])

                Button("Duplicate Files") {
                    viewModel.activeViewMode = .duplicates
                }
                .keyboardShortcut("5", modifiers: [.command])
            }

            CommandMenu("Safety") {
                Button("Show Safety Policy & Hooks…") {
                    viewModel.isSafetySheetPresented = true
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(viewModel.isExecutingTrash)

                Button("Check Folder Access…") {
                    viewModel.isAccessSheetPresented = true
                    viewModel.refreshAccessStatus()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(viewModel.isExecutingTrash)

                Button("Move Selected to Trash…") {
                    viewModel.requestMoveToTrashForSelection()
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(
                    !viewModel.isCleanupModeUnlocked
                        || viewModel.effectiveSelectedBatchNodes.isEmpty
                        || viewModel.isExecutingTrash
                        || viewModel.activeSheet != nil
                )

                Divider()

                Button("Toggle Inspector") {
                    viewModel.isInspectorVisible.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
    }
}
