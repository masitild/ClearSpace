import Foundation

public struct CategoryStat: Identifiable, Sendable, Equatable {
    public var id: FileCategory { category }
    public let category: FileCategory
    public let totalBytes: Int64
    public let fileCount: Int
    public let percentage: Double

    public init(category: FileCategory, totalBytes: Int64, fileCount: Int, percentage: Double) {
        self.category = category
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.percentage = percentage
    }
}

public struct ExtensionStat: Identifiable, Sendable, Equatable {
    public var id: String { fileExtension }
    public let fileExtension: String
    public let totalBytes: Int64
    public let fileCount: Int
    public let percentage: Double

    public var displayLabel: String {
        fileExtension.isEmpty ? "(no ext)" : ".\(fileExtension)"
    }

    public init(fileExtension: String, totalBytes: Int64, fileCount: Int, percentage: Double) {
        self.fileExtension = fileExtension
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.percentage = percentage
    }
}

public struct JunkGroupStat: Identifiable, Sendable {
    public var id: JunkCategory { category }
    public let category: JunkCategory
    public let totalBytes: Int64
    public let itemCount: Int
    public let items: [DiskNode]

    public init(category: JunkCategory, totalBytes: Int64, itemCount: Int, items: [DiskNode]) {
        self.category = category
        self.totalBytes = totalBytes
        self.itemCount = itemCount
        self.items = items
    }
}

public struct JunkSummary: Sendable {
    public let totalReclaimableBytes: Int64
    public let totalItemCount: Int
    public let groups: [JunkGroupStat]

    public static let empty = JunkSummary(totalReclaimableBytes: 0, totalItemCount: 0, groups: [])

    public init(totalReclaimableBytes: Int64, totalItemCount: Int, groups: [JunkGroupStat]) {
        self.totalReclaimableBytes = totalReclaimableBytes
        self.totalItemCount = totalItemCount
        self.groups = groups
    }
}

public struct FilterResult: Sendable {
    public let items: [DiskNode]
    public let totalMatchedCount: Int
    public let totalMatchedBytes: Int64
    public let isTruncated: Bool

    public init(items: [DiskNode], totalMatchedCount: Int, totalMatchedBytes: Int64, isTruncated: Bool) {
        self.items = items
        self.totalMatchedCount = totalMatchedCount
        self.totalMatchedBytes = totalMatchedBytes
        self.isTruncated = isTruncated
    }
}

public enum NodeFilterEngine {
    public static func matchesNode(_ node: DiskNode, criteria: FilterCriteria) -> Bool {
        let query = criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            let nameMatch = node.name.lowercased().contains(query)
            let pathMatch = node.url.path.lowercased().contains(query)
            if !nameMatch && !pathMatch {
                return false
            }
        }

        if !criteria.selectedCategories.isEmpty {
            if !criteria.selectedCategories.contains(node.category) {
                return false
            }
        }

        if let minBytes = criteria.effectiveMinBytes, node.allocatedSize < minBytes {
            return false
        }
        if let maxBytes = criteria.effectiveMaxBytes, node.allocatedSize > maxBytes {
            return false
        }

        let exts = criteria.normalizedExtensions
        if !exts.isEmpty {
            if node.fileExtension.isEmpty || !exts.contains(node.fileExtension) {
                return false
            }
        }

        if criteria.onlyNotNeeded {
            guard node.junkClassification != nil else {
                return false
            }
        }

        if !criteria.selectedJunkCategories.isEmpty {
            guard let junk = node.junkClassification,
                  criteria.selectedJunkCategories.contains(junk.category)
            else {
                return false
            }
        }

        return true
    }

    public static func filteredItems(
        root: DiskNode,
        currentFolder: DiskNode,
        criteria: FilterCriteria,
        flatLimit: Int = 500
    ) -> FilterResult {
        if criteria.scope == .allMatchingFiles {
            var matched: [DiskNode] = []
            collectMatchingNodes(
                from: currentFolder,
                criteria: criteria,
                isRoot: true,
                into: &matched
            )
            let totalCount = matched.count
            let totalBytes = matched.reduce(0) { $0 + $1.allocatedSize }
            let sorted = sortNodes(matched, by: criteria.sortOption)
            let isTruncated = sorted.count > flatLimit
            let sliced = isTruncated ? Array(sorted.prefix(flatLimit)) : sorted
            return FilterResult(
                items: sliced,
                totalMatchedCount: totalCount,
                totalMatchedBytes: totalBytes,
                isTruncated: isTruncated
            )
        }

        // Hierarchical currentFolder scope
        if !criteria.isActive {
            let sorted = sortNodes(currentFolder.children, by: criteria.sortOption)
            let totalBytes = sorted.reduce(0) { $0 + $1.allocatedSize }
            return FilterResult(
                items: sorted,
                totalMatchedCount: sorted.count,
                totalMatchedBytes: totalBytes,
                isTruncated: false
            )
        }

        var matchedChildren: [DiskNode] = []
        for child in currentFolder.children {
            if matchesNode(child, criteria: criteria) || hasMatchingDescendant(child, criteria: criteria) {
                matchedChildren.append(child)
            }
        }
        let sorted = sortNodes(matchedChildren, by: criteria.sortOption)
        let totalBytes = sorted.reduce(0) { $0 + $1.allocatedSize }
        return FilterResult(
            items: sorted,
            totalMatchedCount: sorted.count,
            totalMatchedBytes: totalBytes,
            isTruncated: false
        )
    }

    private static func hasMatchingDescendant(_ node: DiskNode, criteria: FilterCriteria) -> Bool {
        guard node.isDirectory else { return false }
        for child in node.children {
            if matchesNode(child, criteria: criteria) || hasMatchingDescendant(child, criteria: criteria) {
                return true
            }
        }
        return false
    }

    private static func collectMatchingNodes(
        from node: DiskNode,
        criteria: FilterCriteria,
        isRoot: Bool,
        into results: inout [DiskNode]
    ) {
        let filteringJunk = criteria.onlyNotNeeded || !criteria.selectedJunkCategories.isEmpty

        if !isRoot && node.isDirectory && node.junkClassification != nil && filteringJunk {
            if matchesNode(node, criteria: criteria) {
                results.append(node)
                return
            }
        }

        if !isRoot && (!node.isDirectory || node.isPackage || (node.isShallowSummary && node.children.isEmpty)) {
            if matchesNode(node, criteria: criteria) {
                results.append(node)
            }
            if (node.isPackage || node.isShallowSummary) && filteringJunk == false {
                return
            }
        }

        for child in node.children {
            collectMatchingNodes(from: child, criteria: criteria, isRoot: false, into: &results)
        }
    }

    public static func sortNodes(_ nodes: [DiskNode], by option: SortOption) -> [DiskNode] {
        switch option {
        case .sizeDescending:
            return nodes.sorted {
                if $0.allocatedSize == $1.allocatedSize {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.allocatedSize > $1.allocatedSize
            }
        case .sizeAscending:
            return nodes.sorted {
                if $0.allocatedSize == $1.allocatedSize {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.allocatedSize < $1.allocatedSize
            }
        case .nameAscending:
            return nodes.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .fileCountDescending:
            return nodes.sorted {
                if $0.fileCount == $1.fileCount {
                    return $0.allocatedSize > $1.allocatedSize
                }
                return $0.fileCount > $1.fileCount
            }
        case .modifiedDescending:
            return nodes.sorted {
                let d0 = $0.modificationDate ?? .distantPast
                let d1 = $1.modificationDate ?? .distantPast
                if d0 == d1 { return $0.allocatedSize > $1.allocatedSize }
                return d0 > d1
            }
        case .reclaimableDescending:
            return nodes.sorted {
                if $0.reclaimableSize == $1.reclaimableSize {
                    return $0.allocatedSize > $1.allocatedSize
                }
                return $0.reclaimableSize > $1.reclaimableSize
            }
        }
    }

    public static func categoryBreakdown(for root: DiskNode) -> [CategoryStat] {
        var bytesByCategory: [FileCategory: Int64] = [:]
        var countsByCategory: [FileCategory: Int] = [:]

        func walk(_ node: DiskNode, isRoot: Bool) {
            if !isRoot && node.isPackage {
                bytesByCategory[node.category, default: 0] += node.allocatedSize
                countsByCategory[node.category, default: 0] += 1
                return
            }
            if !isRoot && node.isShallowSummary && node.children.isEmpty {
                bytesByCategory[node.category, default: 0] += node.allocatedSize
                countsByCategory[node.category, default: 0] += max(1, node.fileCount)
                return
            }
            if !node.isDirectory {
                bytesByCategory[node.category, default: 0] += node.allocatedSize
                countsByCategory[node.category, default: 0] += 1
                return
            }
            for child in node.children {
                walk(child, isRoot: false)
            }
        }

        walk(root, isRoot: true)
        let total = bytesByCategory.values.reduce(0, +)
        return bytesByCategory.compactMap { category, bytes in
            guard bytes > 0 else { return nil }
            let pct = total > 0 ? (Double(bytes) / Double(total)) * 100.0 : 0
            return CategoryStat(
                category: category,
                totalBytes: bytes,
                fileCount: countsByCategory[category] ?? 0,
                percentage: pct
            )
        }.sorted { $0.totalBytes > $1.totalBytes }
    }

    public static func extensionBreakdown(for root: DiskNode, limit: Int = 30) -> [ExtensionStat] {
        var bytesByExt: [String: Int64] = [:]
        var countsByExt: [String: Int] = [:]
        var unenumeratedBytes: Int64 = 0

        func walk(_ node: DiskNode, isRoot: Bool) {
            if !isRoot && node.isPackage {
                let ext = node.fileExtension
                bytesByExt[ext, default: 0] += node.allocatedSize
                countsByExt[ext, default: 0] += 1
                return
            }
            if !isRoot && node.isShallowSummary && node.children.isEmpty {
                // Keep summarized Quick Scan bytes in the percentage denominator without misattributing extensions.
                unenumeratedBytes += node.allocatedSize
                return
            }
            if !node.isDirectory {
                let ext = node.fileExtension
                bytesByExt[ext, default: 0] += node.allocatedSize
                countsByExt[ext, default: 0] += 1
                return
            }
            for child in node.children {
                walk(child, isRoot: false)
            }
        }

        walk(root, isRoot: true)
        let total = bytesByExt.values.reduce(0, +) + unenumeratedBytes
        let allStats = bytesByExt.compactMap { ext, bytes -> ExtensionStat? in
            guard bytes > 0 else { return nil }
            let pct = total > 0 ? (Double(bytes) / Double(total)) * 100.0 : 0
            return ExtensionStat(
                fileExtension: ext,
                totalBytes: bytes,
                fileCount: countsByExt[ext] ?? 0,
                percentage: pct
            )
        }.sorted { $0.totalBytes > $1.totalBytes }

        return limit > 0 ? Array(allStats.prefix(limit)) : allStats
    }

    /// Groups reclaimable items by `JunkCategory` without double-counting nested files
    /// inside a directory that is already classified as junk (e.g., `node_modules` or `DerivedData`).
    public static func junkBreakdown(for root: DiskNode, maxItemsPerGroup: Int = 100) -> JunkSummary {
        var itemsByGroup: [JunkCategory: [DiskNode]] = [:]

        func walk(_ node: DiskNode, isRoot: Bool) {
            if !isRoot, let junk = node.junkClassification {
                itemsByGroup[junk.category, default: []].append(node)
                return
            }
            if node.isDirectory {
                for child in node.children {
                    walk(child, isRoot: false)
                }
            }
        }

        walk(root, isRoot: true)

        var groups: [JunkGroupStat] = []
        var grandTotalBytes: Int64 = 0
        var grandTotalCount = 0

        for (category, nodes) in itemsByGroup {
            let sorted = nodes.sorted { $0.allocatedSize > $1.allocatedSize }
            let totalBytes = sorted.reduce(0) { $0 + $1.allocatedSize }
            grandTotalBytes += totalBytes
            grandTotalCount += sorted.count
            let limited = maxItemsPerGroup > 0 ? Array(sorted.prefix(maxItemsPerGroup)) : sorted
            groups.append(
                JunkGroupStat(
                    category: category,
                    totalBytes: totalBytes,
                    itemCount: sorted.count,
                    items: limited
                )
            )
        }

        groups.sort { $0.totalBytes > $1.totalBytes }
        return JunkSummary(
            totalReclaimableBytes: grandTotalBytes,
            totalItemCount: grandTotalCount,
            groups: groups
        )
    }
}
