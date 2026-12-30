import Foundation

public struct TreemapRect: Identifiable, Sendable {
    public let id: UUID
    public let node: DiskNode
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let percentage: Double

    public var area: Double { width * height }

    public init(
        id: UUID,
        node: DiskNode,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        percentage: Double
    ) {
        self.id = id
        self.node = node
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.percentage = percentage
    }
}

/// Squarified Treemap layout algorithm (Bruls, Huizing, van Wijk).
/// Produces aspect-ratio-friendly rectangles guaranteed to lie strictly within `bounds`.
public enum TreemapLayout {
    private struct WeightedItem {
        let node: DiskNode
        let rawSize: Int64
        var area: Double
    }

    private struct Rect {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var shortestSide: Double { min(width, height) }
    }

    public static func compute(
        nodes: [DiskNode],
        bounds: (width: Double, height: Double),
        maxItems: Int = 60
    ) -> [TreemapRect] {
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { return [] }

        let canvasArea = bounds.width * bounds.height
        guard canvasArea.isFinite, canvasArea > 0 else { return [] }

        let positive = nodes.filter { $0.allocatedSize > 0 }.sorted { $0.allocatedSize > $1.allocatedSize }
        guard !positive.isEmpty else { return [] }

        let visibleNodes = maxItems > 0 ? Array(positive.prefix(maxItems)) : positive
        let totalBytes = visibleNodes.reduce(0.0) { $0 + Double($1.allocatedSize) }
        guard totalBytes.isFinite, totalBytes > 0 else { return [] }

        let fullTotalBytes = positive.reduce(0.0) { $0 + Double($1.allocatedSize) }

        let items = visibleNodes.map { node in
            WeightedItem(
                node: node,
                rawSize: node.allocatedSize,
                area: (Double(node.allocatedSize) / totalBytes) * canvasArea
            )
        }

        var remaining = Rect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        var row: [WeightedItem] = []
        var output: [TreemapRect] = []
        output.reserveCapacity(items.count)

        var idx = 0
        while idx < items.count {
            let item = items[idx]
            if row.isEmpty {
                row.append(item)
                idx += 1
                continue
            }

            let side = remaining.shortestSide
            if side <= 0 {
                break
            }

            let currentWorst = worstAspectRatio(row: row, sideLength: side)
            var candidate = row
            candidate.append(item)
            let newWorst = worstAspectRatio(row: candidate, sideLength: side)

            if newWorst <= currentWorst {
                row.append(item)
                idx += 1
            } else {
                layoutRow(
                    row: row,
                    rect: &remaining,
                    bounds: bounds,
                    fullTotalBytes: fullTotalBytes,
                    into: &output
                )
                row.removeAll(keepingCapacity: true)
            }
        }

        if !row.isEmpty {
            layoutRow(
                row: row,
                rect: &remaining,
                bounds: bounds,
                fullTotalBytes: fullTotalBytes,
                into: &output
            )
        }

        return output
    }

    private static func worstAspectRatio(row: [WeightedItem], sideLength: Double) -> Double {
        guard !row.isEmpty, sideLength > 0 else { return .infinity }
        var sumArea = 0.0
        var maxArea = 0.0
        var minArea = Double.infinity

        for item in row {
            let a = item.area
            sumArea += a
            if a > maxArea { maxArea = a }
            if a < minArea { minArea = a }
        }

        guard sumArea > 0, minArea > 0 else { return .infinity }
        let sideSquared = sideLength * sideLength
        let sumSquared = sumArea * sumArea
        let ratio1 = (sideSquared * maxArea) / sumSquared
        let ratio2 = sumSquared / (sideSquared * minArea)
        return max(ratio1, ratio2)
    }

    private static func layoutRow(
        row: [WeightedItem],
        rect: inout Rect,
        bounds: (width: Double, height: Double),
        fullTotalBytes: Double,
        into output: inout [TreemapRect]
    ) {
        let rowArea = row.reduce(0.0) { $0 + $1.area }
        guard rowArea > 0, rect.width > 0, rect.height > 0 else { return }

        let horizontalStrip = rect.width >= rect.height

        if horizontalStrip {
            let stripWidth = min(rect.width, rowArea / rect.height)
            var currentY = rect.y
            for (index, item) in row.enumerated() {
                let isLast = index == row.count - 1
                let h = isLast
                    ? max(0, (rect.y + rect.height) - currentY)
                    : max(0, stripWidth > 0 ? item.area / stripWidth : 0)
                let clampedX = min(max(0, rect.x), bounds.width)
                let clampedY = min(max(0, currentY), bounds.height)
                let clampedW = min(max(0, stripWidth), bounds.width - clampedX)
                let clampedH = min(max(0, h), bounds.height - clampedY)

                output.append(
                    TreemapRect(
                        id: item.node.id,
                        node: item.node,
                        x: clampedX,
                        y: clampedY,
                        width: clampedW,
                        height: clampedH,
                        percentage: fullTotalBytes > 0 ? (Double(item.rawSize) / fullTotalBytes) * 100.0 : 0
                    )
                )
                currentY += clampedH
            }
            rect.x = min(bounds.width, rect.x + stripWidth)
            rect.width = max(0, rect.width - stripWidth)
        } else {
            let stripHeight = min(rect.height, rowArea / rect.width)
            var currentX = rect.x
            for (index, item) in row.enumerated() {
                let isLast = index == row.count - 1
                let w = isLast
                    ? max(0, (rect.x + rect.width) - currentX)
                    : max(0, stripHeight > 0 ? item.area / stripHeight : 0)
                let clampedX = min(max(0, currentX), bounds.width)
                let clampedY = min(max(0, rect.y), bounds.height)
                let clampedW = min(max(0, w), bounds.width - clampedX)
                let clampedH = min(max(0, stripHeight), bounds.height - clampedY)

                output.append(
                    TreemapRect(
                        id: item.node.id,
                        node: item.node,
                        x: clampedX,
                        y: clampedY,
                        width: clampedW,
                        height: clampedH,
                        percentage: fullTotalBytes > 0 ? (Double(item.rawSize) / fullTotalBytes) * 100.0 : 0
                    )
                )
                currentX += clampedW
            }
            rect.y = min(bounds.height, rect.y + stripHeight)
            rect.height = max(0, rect.height - stripHeight)
        }
    }
}
