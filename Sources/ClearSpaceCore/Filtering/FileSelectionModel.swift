import Foundation

/// Pure, testable multi-selection state supporting macOS Finder semantics:
/// single click, Command-click toggle, Shift-click range extension, Command-Shift additive range,
/// Select All, reconciliation against active filters, and nested-target deduplication.
public struct FileSelectionState: Sendable, Equatable {
    public private(set) var selectedIDs: Set<UUID> = []
    public private(set) var primaryID: UUID?
    public private(set) var anchorID: UUID?

    public init() {}

    public var count: Int {
        selectedIDs.count
    }

    public var isEmpty: Bool {
        selectedIDs.isEmpty
    }

    public func contains(_ id: UUID) -> Bool {
        selectedIDs.contains(id)
    }

    public mutating func selectSingle(_ node: DiskNode) {
        selectedIDs = [node.id]
        primaryID = node.id
        anchorID = node.id
    }

    public mutating func toggle(_ node: DiskNode, in displayedNodes: [DiskNode]) {
        if selectedIDs.contains(node.id) {
            selectedIDs.remove(node.id)
            if primaryID == node.id {
                primaryID = displayedNodes.first(where: { selectedIDs.contains($0.id) })?.id
            }
            anchorID = primaryID
        } else {
            selectedIDs.insert(node.id)
            primaryID = node.id
            anchorID = node.id
        }
    }

    public mutating func extendRange(
        to target: DiskNode,
        in displayedNodes: [DiskNode],
        additive: Bool = false
    ) {
        guard let targetIndex = displayedNodes.firstIndex(where: { $0.id == target.id }) else {
            selectSingle(target)
            return
        }

        let effectiveAnchor = anchorID ?? primaryID
        guard let anchor = effectiveAnchor,
              let anchorIndex = displayedNodes.firstIndex(where: { $0.id == anchor })
        else {
            if additive {
                selectedIDs.insert(target.id)
            } else {
                selectedIDs = [target.id]
            }
            anchorID = target.id
            primaryID = target.id
            return
        }

        let lower = min(anchorIndex, targetIndex)
        let upper = max(anchorIndex, targetIndex)
        let rangeIDs = displayedNodes[lower...upper].map(\.id)

        if additive {
            selectedIDs.formUnion(rangeIDs)
        } else {
            selectedIDs = Set(rangeIDs)
        }
        // Keep anchorID fixed per standard macOS Finder Shift-click semantics.
        anchorID = anchor
        primaryID = target.id
    }

    public mutating func selectAll(in displayedNodes: [DiskNode]) {
        selectedIDs = Set(displayedNodes.map(\.id))
        if let primaryID, selectedIDs.contains(primaryID) {
            if anchorID == nil || !selectedIDs.contains(anchorID!) {
                anchorID = primaryID
            }
        } else {
            primaryID = displayedNodes.first?.id
            anchorID = displayedNodes.first?.id
        }
    }

    public mutating func clear() {
        selectedIDs.removeAll()
        primaryID = nil
        anchorID = nil
    }

    /// Drops any selected IDs that are no longer visible in `displayedNodes` so filtered-out
    /// or trashed items can never remain invisibly selected for batch Trash actions.
    public mutating func reconcile(with displayedNodes: [DiskNode], selectFirstIfEmpty: Bool = false) {
        let visibleIDs = Set(displayedNodes.map(\.id))
        selectedIDs.formIntersection(visibleIDs)

        if let currentPrimary = primaryID, !selectedIDs.contains(currentPrimary) {
            primaryID = displayedNodes.first(where: { selectedIDs.contains($0.id) })?.id
        } else if primaryID == nil && !selectedIDs.isEmpty {
            primaryID = displayedNodes.first(where: { selectedIDs.contains($0.id) })?.id
        }

        if let currentAnchor = anchorID, !selectedIDs.contains(currentAnchor) {
            anchorID = primaryID
        }

        if selectFirstIfEmpty && selectedIDs.isEmpty, let first = displayedNodes.first {
            selectSingle(first)
        }
    }

    public func selectedNodes(in displayedNodes: [DiskNode]) -> [DiskNode] {
        displayedNodes.filter { selectedIDs.contains($0.id) }
    }

    /// Returns selected nodes collapsed so children of a selected directory are excluded.
    public func effectiveBatchNodes(in displayedNodes: [DiskNode]) -> [DiskNode] {
        DiskTreeUpdater.collapseNestedTargets(selectedNodes(in: displayedNodes))
    }

    /// For context menus: right-clicking inside a multi-selection operates on the whole selection;
    /// right-clicking an unselected row operates on that single row.
    public func contextMenuTargets(for clickedNode: DiskNode, in displayedNodes: [DiskNode]) -> [DiskNode] {
        if selectedIDs.contains(clickedNode.id) && selectedIDs.count > 1 {
            return selectedNodes(in: displayedNodes)
        }
        return [clickedNode]
    }
}
