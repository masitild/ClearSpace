import Foundation
import ClearSpaceCore

enum TreemapLayoutTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("TreemapLayout: returns empty for empty or zero-size inputs") {
            runner.expect(TreemapLayout.compute(nodes: [], bounds: (800, 600)).isEmpty)
            let zeros = [makeNode("empty1", size: 0), makeNode("empty2", size: 0)]
            runner.expect(TreemapLayout.compute(nodes: zeros, bounds: (800, 600)).isEmpty)
        }

        await runner.test("TreemapLayout: single item fills entire bounds") {
            let node = makeNode("only", size: 1000)
            let rects = TreemapLayout.compute(nodes: [node], bounds: (800, 500))
            runner.expectEqual(rects.count, 1)
            let r = rects[0]
            runner.expect(abs(r.x) < 0.001)
            runner.expect(abs(r.y) < 0.001)
            runner.expect(abs(r.width - 800) < 0.001)
            runner.expect(abs(r.height - 500) < 0.001)
            runner.expect(abs(r.percentage - 100) < 0.001)
        }

        await runner.test("TreemapLayout: skewed nodes preserve bounds and area proportionality") {
            let sizes: [Int64] = [500, 220, 120, 60, 40, 25, 15, 10, 6, 4]
            let nodes = sizes.enumerated().map { makeNode("item\($0.offset)", size: $0.element) }
            let bounds = (width: 1000.0, height: 600.0)
            let canvasArea = bounds.width * bounds.height
            let totalSize = Double(sizes.reduce(0, +))

            let rects = TreemapLayout.compute(nodes: nodes, bounds: bounds)
            runner.expectEqual(rects.count, nodes.count)

            var sumArea = 0.0
            for rect in rects {
                runner.expect(rect.x >= 0)
                runner.expect(rect.y >= 0)
                runner.expect(rect.width >= 0)
                runner.expect(rect.height >= 0)
                runner.expect(rect.x + rect.width <= bounds.width + 0.001)
                runner.expect(rect.y + rect.height <= bounds.height + 0.001)

                let expectedArea = (Double(rect.node.allocatedSize) / totalSize) * canvasArea
                let relError = abs(rect.area - expectedArea) / expectedArea
                runner.expect(relError < 0.01, "Area drift for \(rect.node.name)")
                sumArea += rect.area
            }

            runner.expect(abs(sumArea - canvasArea) < 1.0)
        }

        await runner.test("TreemapLayout: rejects non-finite bounds without NaN") {
            let nodes = [makeNode("big", size: 1000)]
            runner.expect(TreemapLayout.compute(nodes: nodes, bounds: (.infinity, 500)).isEmpty)
            runner.expect(TreemapLayout.compute(nodes: nodes, bounds: (800, .nan)).isEmpty)
        }
    }

    private static func makeNode(_ name: String, size: Int64) -> DiskNode {
        DiskNode(
            name: name,
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            isDirectory: false,
            allocatedSize: size,
            fileCount: 1
        )
    }
}
