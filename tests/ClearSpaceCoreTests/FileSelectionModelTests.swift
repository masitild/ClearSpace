import Foundation
import ClearSpaceCore

enum FileSelectionModelTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("FileSelectionState: single select, Command-toggle, and Shift-range semantics") {
            let root = URL(fileURLWithPath: "/tmp/cs-sel")
            let nodes = (0..<5).map { idx in
                DiskNode(
                    name: "item-\(idx)",
                    url: root.appendingPathComponent("item-\(idx)"),
                    isDirectory: false,
                    allocatedSize: Int64((idx + 1) * 100),
                    fileCount: 1
                )
            }

            var sel = FileSelectionState()
            sel.selectSingle(nodes[1])
            runner.expectEqual(sel.selectedIDs, [nodes[1].id])
            runner.expectEqual(sel.primaryID, nodes[1].id)
            runner.expectEqual(sel.anchorID, nodes[1].id)

            // Shift-click down to index 3 selects 1...3 while keeping anchor at index 1.
            sel.extendRange(to: nodes[3], in: nodes)
            runner.expectEqual(sel.selectedIDs, Set([nodes[1].id, nodes[2].id, nodes[3].id]))
            runner.expectEqual(sel.anchorID, nodes[1].id)
            runner.expectEqual(sel.primaryID, nodes[3].id)

            // Shift-click up to index 0 pivots around anchor 1 -> selects 0...1.
            sel.extendRange(to: nodes[0], in: nodes)
            runner.expectEqual(sel.selectedIDs, Set([nodes[0].id, nodes[1].id]))
            runner.expectEqual(sel.anchorID, nodes[1].id)
            runner.expectEqual(sel.primaryID, nodes[0].id)

            // Command-click toggle adds index 4.
            sel.toggle(nodes[4], in: nodes)
            runner.expectEqual(sel.selectedIDs, Set([nodes[0].id, nodes[1].id, nodes[4].id]))
            runner.expectEqual(sel.primaryID, nodes[4].id)

            // Command-Shift additive range from anchor 4 to index 3 adds index 3 without dropping 0, 1.
            sel.extendRange(to: nodes[3], in: nodes, additive: true)
            runner.expectEqual(sel.selectedIDs, Set([nodes[0].id, nodes[1].id, nodes[3].id, nodes[4].id]))

            // Command-click removes index 4 and promotes first visible selected node (index 0).
            sel.toggle(nodes[4], in: nodes)
            runner.expectEqual(sel.selectedIDs, Set([nodes[0].id, nodes[1].id, nodes[3].id]))
            runner.expect(!sel.contains(nodes[4].id))

            // Context menu inside multi-selection returns all selected in display order.
            let multiTargets = sel.contextMenuTargets(for: nodes[1], in: nodes)
            runner.expectEqual(multiTargets.map(\.name), ["item-0", "item-1", "item-3"])

            // Context menu on unselected row returns only that clicked row.
            let singleTargets = sel.contextMenuTargets(for: nodes[2], in: nodes)
            runner.expectEqual(singleTargets.map(\.name), ["item-2"])

            sel.selectAll(in: nodes)
            runner.expectEqual(sel.count, 5)
            sel.clear()
            runner.expect(sel.isEmpty)
            runner.expectEqual(sel.primaryID, nil)
        }

        await runner.test("FileSelectionState: reconcile drops filtered-out items and collapses nested batches") {
            let root = URL(fileURLWithPath: "/tmp/cs-sel-batch")
            let dir = DiskNode(name: "Dir", url: root.appendingPathComponent("Dir"), isDirectory: true, allocatedSize: 500, fileCount: 1)
            let nested = DiskNode(name: "child.bin", url: root.appendingPathComponent("Dir/child.bin"), isDirectory: false, allocatedSize: 500, fileCount: 1)
            let outside = DiskNode(name: "other.bin", url: root.appendingPathComponent("other.bin"), isDirectory: false, allocatedSize: 200, fileCount: 1)
            let hidden = DiskNode(name: "hidden.bin", url: root.appendingPathComponent("hidden.bin"), isDirectory: false, allocatedSize: 900, fileCount: 1)

            var sel = FileSelectionState()
            sel.selectAll(in: [dir, nested, outside, hidden])
            runner.expectEqual(sel.count, 4)

            // Simulate active filter hiding `hidden`.
            let displayed = [dir, nested, outside]
            sel.reconcile(with: displayed)
            runner.expectEqual(sel.count, 3)
            runner.expect(!sel.contains(hidden.id), "Filtered-out items must not remain selected")

            let effective = sel.effectiveBatchNodes(in: displayed)
            runner.expectEqual(effective.map(\.name), ["Dir", "other.bin"])
        }
    }
}
