import Darwin
import Foundation

public struct TreePruneResult: Sendable {
    public let scanResult: ScanResult
    public let removedNodeCount: Int
    public let removedFileCount: Int
    public let removedDirectoryCount: Int
    public let removedAllocatedBytes: Int64

    public init(
        scanResult: ScanResult,
        removedNodeCount: Int,
        removedFileCount: Int,
        removedDirectoryCount: Int,
        removedAllocatedBytes: Int64
    ) {
        self.scanResult = scanResult
        self.removedNodeCount = removedNodeCount
        self.removedFileCount = removedFileCount
        self.removedDirectoryCount = removedDirectoryCount
        self.removedAllocatedBytes = removedAllocatedBytes
    }
}

/// Pure, immutable tree-update helpers for instant post-Trash pruning and targeted
/// `FSEvents`-driven incremental refreshes without rescanning untouched subtrees.
public enum DiskTreeUpdater {
    private static let refreshResourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
    ]
    private static let refreshResourceKeySet = Set(refreshResourceKeys)

    // MARK: - Path Normalization

    public static func canonicalPathKey(_ url: URL) -> String {
        canonicalPathKey(path: url.standardizedFileURL.path)
    }

    public static func canonicalPathKey(path: String) -> String {
        let trimmed = stripTrailingSlash(path)
        return trimmed.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func realPathString(_ path: String) -> String {
        let standardized = stripTrailingSlash(path)
        if let realPtr = realpath(standardized, nil) {
            defer { free(realPtr) }
            return stripTrailingSlash(String(cString: realPtr))
        }
        return standardized
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result.isEmpty ? "/" : result
    }

    private static func buildRealToLiteralRootMap(
        rootNode: DiskNode,
        isHotspotsVirtualRoot: Bool
    ) -> [(realKey: String, realPath: String, literalPath: String)] {
        let anchors: [URL] = isHotspotsVirtualRoot ? rootNode.children.map(\.url) : [rootNode.url]
        var mappings: [(realKey: String, realPath: String, literalPath: String)] = []
        var seen = Set<String>()
        for anchor in anchors {
            let literal = stripTrailingSlash(anchor.standardizedFileURL.path)
            let real = realPathString(literal)
            let realKey = canonicalPathKey(path: real)
            guard realKey != canonicalPathKey(path: literal), seen.insert(realKey).inserted else {
                continue
            }
            mappings.append((realKey: realKey, realPath: real, literalPath: literal))
        }
        // Longest real path prefix first so nested mappings resolve accurately.
        mappings.sort { $0.realPath.count > $1.realPath.count }
        return mappings
    }

    private static func mapToLiteralPath(
        _ rawPath: String,
        using mappings: [(realKey: String, realPath: String, literalPath: String)]
    ) -> String {
        let clean = stripTrailingSlash(rawPath)
        let key = canonicalPathKey(path: clean)
        for mapping in mappings {
            if key == mapping.realKey {
                return mapping.literalPath
            }
            if mapping.realKey == "/" {
                continue
            }
            if key.hasPrefix(mapping.realKey + "/") {
                let dropCount = mapping.realPath.count
                let suffixIndex = clean.index(clean.startIndex, offsetBy: min(dropCount, clean.count))
                return mapping.literalPath + String(clean[suffixIndex...])
            }
        }
        return clean
    }

    private static func ancestorKeys(of key: String) -> [String] {
        guard key != "/" else { return [] }
        var ancestors: [String] = []
        var current = key
        while current != "/" {
            let parent = (current as NSString).deletingLastPathComponent
            let clean = stripTrailingSlash(parent.isEmpty ? "/" : parent)
            ancestors.append(clean)
            if clean == current { break }
            current = clean
        }
        return ancestors
    }

    private static func isStrictDescendant(_ childKey: String, of parentKey: String) -> Bool {
        if parentKey == "/" {
            return childKey != "/"
        }
        return childKey.hasPrefix(parentKey + "/")
    }

    private static func countScannedDirectories(in node: DiskNode) -> Int {
        guard node.isDirectory else { return 0 }
        if node.isShallowSummary || node.children.isEmpty {
            return 1
        }
        return 1 + node.children.reduce(0) { $0 + countScannedDirectories(in: $1) }
    }

    // MARK: - Nested Selection Deduplication

    /// Deduplicates exact paths and drops any item strictly contained inside another selected
    /// directory so batch Trash actions never double-count bytes or fail on already-trashed children.
    public static func collapseNestedTargets(_ nodes: [DiskNode]) -> [DiskNode] {
        var seenKeys = Set<String>()
        var deduplicated: [DiskNode] = []
        deduplicated.reserveCapacity(nodes.count)

        for node in nodes {
            let key = canonicalPathKey(node.url)
            if seenKeys.insert(key).inserted {
                deduplicated.append(node)
            }
        }

        let directoryKeys = deduplicated
            .filter(\.isDirectory)
            .map { canonicalPathKey($0.url) }

        guard !directoryKeys.isEmpty else {
            return deduplicated
        }

        return deduplicated.filter { node in
            let key = canonicalPathKey(node.url)
            for dirKey in directoryKeys where dirKey != key {
                if isStrictDescendant(key, of: dirKey) {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Instant In-Memory Pruning

    /// Removes `removedURLs` from `scanResult.rootNode`, short-circuiting untouched subtrees
    /// with reference equality (`===`) and accurately recomputing ancestor sizes and counts.
    public static func prune(
        scanResult: ScanResult,
        removedURLs: [URL],
        isHotspotsVirtualRoot: Bool = false
    ) -> TreePruneResult {
        guard !removedURLs.isEmpty else {
            return TreePruneResult(
                scanResult: scanResult,
                removedNodeCount: 0,
                removedFileCount: 0,
                removedDirectoryCount: 0,
                removedAllocatedBytes: 0
            )
        }

        let rootMappings = buildRealToLiteralRootMap(
            rootNode: scanResult.rootNode,
            isHotspotsVirtualRoot: isHotspotsVirtualRoot
        )
        let rootKey = canonicalPathKey(scanResult.rootNode.url)

        // Collapse nested removed paths so descendants of a removed directory aren't double-counted.
        let mappedKeys = removedURLs.map { url -> String in
            let mapped = mapToLiteralPath(url.standardizedFileURL.path, using: rootMappings)
            return canonicalPathKey(path: mapped)
        }
        var uniqueRemovedKeys: [String] = []
        var seen = Set<String>()
        for key in mappedKeys where seen.insert(key).inserted {
            if !isHotspotsVirtualRoot && key == rootKey {
                // Never remove the scanned root node itself.
                continue
            }
            uniqueRemovedKeys.append(key)
        }

        let removedKeySet = Set(uniqueRemovedKeys).filter { candidate in
            !uniqueRemovedKeys.contains { other in other != candidate && isStrictDescendant(candidate, of: other) }
        }

        guard !removedKeySet.isEmpty else {
            return TreePruneResult(
                scanResult: scanResult,
                removedNodeCount: 0,
                removedFileCount: 0,
                removedDirectoryCount: 0,
                removedAllocatedBytes: 0
            )
        }

        var ancestorKeySet = Set<String>()
        for key in removedKeySet {
            for anc in ancestorKeys(of: key) {
                ancestorKeySet.insert(anc)
            }
        }

        var removedNodeCount = 0
        var removedFileCount = 0
        var removedDirectoryCount = 0
        var removedAllocatedBytes: Int64 = 0

        func pruneNode(_ node: DiskNode, isRoot: Bool) -> DiskNode {
            let nodeKey = canonicalPathKey(node.url)
            if !isRoot && !ancestorKeySet.contains(nodeKey) {
                return node
            }
            guard node.isDirectory, !node.children.isEmpty else {
                return node
            }

            var newChildren: [DiskNode] = []
            newChildren.reserveCapacity(node.children.count)
            var didChange = false

            for child in node.children {
                let childKey = canonicalPathKey(child.url)
                if removedKeySet.contains(childKey) {
                    didChange = true
                    removedNodeCount += 1
                    removedAllocatedBytes += child.allocatedSize
                    removedFileCount += child.isDirectory ? child.fileCount : 1
                    removedDirectoryCount += child.isDirectory ? countScannedDirectories(in: child) : 0
                    continue
                }

                let updatedChild = pruneNode(child, isRoot: false)
                if updatedChild !== child {
                    didChange = true
                }
                newChildren.append(updatedChild)
            }

            guard didChange else {
                return node
            }

            newChildren.sort { $0.allocatedSize > $1.allocatedSize }
            let totalAllocated = newChildren.reduce(Int64(0)) { $0 + $1.allocatedSize }
            let totalLogical = newChildren.reduce(Int64(0)) { $0 + $1.logicalSize }
            let totalFiles = newChildren.reduce(0) { $0 + $1.fileCount }
            let totalReclaimable: Int64 = node.junkClassification != nil
                ? totalAllocated
                : newChildren.reduce(0) { $0 + $1.reclaimableSize }

            return DiskNode(
                id: node.id,
                name: node.name,
                url: node.url,
                isDirectory: true,
                isPackage: node.isPackage,
                allocatedSize: totalAllocated,
                logicalSize: totalLogical,
                fileCount: totalFiles,
                modificationDate: node.modificationDate,
                fileExtension: node.fileExtension,
                category: node.category,
                junkClassification: node.junkClassification,
                reclaimableSize: totalReclaimable,
                isShallowSummary: node.isShallowSummary,
                children: newChildren
            )
        }

        let newRoot = pruneNode(scanResult.rootNode, isRoot: true)
        guard newRoot !== scanResult.rootNode else {
            return TreePruneResult(
                scanResult: scanResult,
                removedNodeCount: 0,
                removedFileCount: 0,
                removedDirectoryCount: 0,
                removedAllocatedBytes: 0
            )
        }

        let updatedScanResult = ScanResult(
            rootNode: newRoot,
            totalFilesScanned: newRoot.fileCount,
            totalDirectoriesScanned: max(1, scanResult.totalDirectoriesScanned - removedDirectoryCount),
            skippedPermissionCount: scanResult.skippedPermissionCount,
            inaccessiblePaths: scanResult.inaccessiblePaths,
            excludedCloudDriveCount: scanResult.excludedCloudDriveCount,
            excludedCloudDrivePaths: scanResult.excludedCloudDrivePaths,
            maxDepth: scanResult.maxDepth,
            excludedCloudDrives: scanResult.excludedCloudDrives,
            durationSeconds: scanResult.durationSeconds
        )

        return TreePruneResult(
            scanResult: updatedScanResult,
            removedNodeCount: removedNodeCount,
            removedFileCount: removedFileCount,
            removedDirectoryCount: removedDirectoryCount,
            removedAllocatedBytes: removedAllocatedBytes
        )
    }

    // MARK: - Navigation Stack Reconciliation

    /// Rebuilds the navigation stack against `newRoot`, preserving each surviving level by ID
    /// (falling back to canonical path) and stepping up cleanly if the current folder was removed.
    public static func reconcileNavigationStack(_ stack: [DiskNode], in newRoot: DiskNode) -> [DiskNode] {
        var reconciled: [DiskNode] = [newRoot]
        var current = newRoot

        for item in stack.dropFirst() {
            let itemKey = canonicalPathKey(item.url)
            if let match = current.children.first(where: { $0.id == item.id })
                ?? current.children.first(where: { canonicalPathKey($0.url) == itemKey })
            {
                reconciled.append(match)
                current = match
            } else {
                break
            }
        }
        return reconciled
    }

    // MARK: - Targeted FSEvents Incremental Refresh

    /// Applies filesystem change paths reported by `DiskFSEventsWatcher` to `scanResult`
    /// by refreshing only the affected directories and shallow summaries, reusing untouched
    /// sibling subtrees via reference identity (`===`). Returns `nil` if no relevant change
    /// occurred or if the task was cancelled.
    public static func applyFilesystemEvents(
        to scanResult: ScanResult,
        eventPaths: [String],
        isHotspotsVirtualRoot: Bool = false,
        scanner: DiskScanner = DiskScanner()
    ) async -> ScanResult? {
        guard !eventPaths.isEmpty else { return nil }
        let rootNode = scanResult.rootNode
        let rootMappings = buildRealToLiteralRootMap(
            rootNode: rootNode,
            isHotspotsVirtualRoot: isHotspotsVirtualRoot
        )
        let rootKey = canonicalPathKey(rootNode.url)
        let hotspotRootKeys: [String] = isHotspotsVirtualRoot
            ? rootNode.children.map { canonicalPathKey($0.url) }
            : []

        // Filter & rewrite incoming paths to literal root space.
        var relevantPaths: [(path: String, key: String)] = []
        var seenKeys = Set<String>()
        for raw in eventPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let mapped = mapToLiteralPath(trimmed, using: rootMappings)
            let key = canonicalPathKey(path: mapped)
            guard seenKeys.insert(key).inserted else { continue }
            if DiskScanner.isSkippedRootSubpath(mapped) { continue }
            if scanResult.excludedCloudDrives && CloudDriveClassifier.isInsideCloudDrive(url: URL(fileURLWithPath: mapped)) {
                continue
            }
            if isHotspotsVirtualRoot {
                let insideAnyHotspot = hotspotRootKeys.contains { $0 == key || isStrictDescendant(key, of: $0) }
                guard insideAnyHotspot else { continue }
            } else {
                guard key == rootKey || isStrictDescendant(key, of: rootKey) else { continue }
            }
            relevantPaths.append((path: mapped, key: key))
        }

        guard !relevantPaths.isEmpty else { return nil }

        var directoriesToRefresh = Set<String>()
        var shallowSummariesToRefresh = Set<String>()

        func pathExistsOnDisk(_ path: String) -> Bool {
            var st = stat()
            return lstat(path, &st) == 0
        }

        // Locate the deepest existing tree node covering each event path and mark the minimal
        // directory or shallow summary that needs refreshing.
        func markEvent(path: String, key: String, in node: DiskNode, parentKey: String?, isRoot: Bool) {
            let nodeKey = canonicalPathKey(node.url)
            let isHotspotContainer = isHotspotsVirtualRoot && isRoot

            if !isHotspotContainer {
                if node.isShallowSummary {
                    if !pathExistsOnDisk(node.url.path), let parentKey {
                        directoriesToRefresh.insert(parentKey)
                    } else {
                        shallowSummariesToRefresh.insert(nodeKey)
                    }
                    return
                }

                if key == nodeKey {
                    if !isRoot && !pathExistsOnDisk(node.url.path), let parentKey {
                        directoriesToRefresh.insert(parentKey)
                    } else if node.isDirectory {
                        directoriesToRefresh.insert(nodeKey)
                    } else if let parentKey {
                        directoriesToRefresh.insert(parentKey)
                    }
                    return
                }
            }

            // Event is strictly inside `node`. Find a matching direct child if materialized.
            for child in node.children {
                let childKey = canonicalPathKey(child.url)
                if key == childKey || (child.isDirectory && isStrictDescendant(key, of: childKey)) {
                    markEvent(path: path, key: key, in: child, parentKey: nodeKey, isRoot: false)
                    return
                }
            }

            // No existing child matched: this is a new/renamed direct entry or nested path under a new dir.
            if !isHotspotContainer {
                if !isRoot && !pathExistsOnDisk(node.url.path), let parentKey {
                    directoriesToRefresh.insert(parentKey)
                } else {
                    directoriesToRefresh.insert(nodeKey)
                }
            }
        }

        for entry in relevantPaths {
            markEvent(path: entry.path, key: entry.key, in: rootNode, parentKey: nil, isRoot: true)
        }

        guard !directoriesToRefresh.isEmpty || !shallowSummariesToRefresh.isEmpty else {
            return nil
        }

        var ancestorOfTargets = Set<String>()
        for key in directoriesToRefresh.union(shallowSummariesToRefresh) {
            for anc in ancestorKeys(of: key) {
                ancestorOfTargets.insert(anc)
            }
        }

        let options = ScanOptions(excludeCloudDrives: scanResult.excludedCloudDrives, maxDepth: scanResult.maxDepth)

        func refreshNode(
            _ node: DiskNode,
            depth: Int,
            insidePackage: Bool,
            isRoot: Bool
        ) async -> DiskNode? {
            if Task.isCancelled { return node }
            let nodeKey = canonicalPathKey(node.url)

            if isHotspotsVirtualRoot && isRoot {
                var newChildren: [DiskNode] = []
                newChildren.reserveCapacity(node.children.count)
                var didChange = false
                for child in node.children {
                    let childKey = canonicalPathKey(child.url)
                    if !pathExistsOnDisk(child.url.path) && (directoriesToRefresh.contains(childKey) || shallowSummariesToRefresh.contains(childKey) || ancestorOfTargets.contains(childKey)) {
                        didChange = true
                        continue
                    }
                    if let updated = await refreshNode(child, depth: 0, insidePackage: false, isRoot: false) {
                        if updated !== child { didChange = true }
                        newChildren.append(updated)
                    } else {
                        didChange = true
                    }
                }
                guard didChange else { return node }
                newChildren.sort { $0.allocatedSize > $1.allocatedSize }
                let sumAllocated = newChildren.reduce(Int64(0)) { $0 + $1.allocatedSize }
                let sumLogical = newChildren.reduce(Int64(0)) { $0 + $1.logicalSize }
                let sumFiles = newChildren.reduce(0) { $0 + $1.fileCount }
                let sumReclaimable = newChildren.reduce(Int64(0)) { $0 + $1.reclaimableSize }
                return DiskNode(
                    id: node.id,
                    name: node.name,
                    url: node.url,
                    isDirectory: true,
                    allocatedSize: sumAllocated,
                    logicalSize: sumLogical,
                    fileCount: sumFiles,
                    reclaimableSize: sumReclaimable,
                    children: newChildren
                )
            }

            if shallowSummariesToRefresh.contains(nodeKey) {
                guard pathExistsOnDisk(node.url.path) else {
                    return nil
                }
                let updated = try? scanner.summarizeShallowDirectory(
                    url: node.url,
                    existingID: node.id,
                    displayName: node.name,
                    insidePackage: insidePackage,
                    options: options
                )
                return updated ?? node
            }

            let needsDirectRefresh = directoriesToRefresh.contains(nodeKey)
            let needsChildRecurse = ancestorOfTargets.contains(nodeKey)

            if !needsDirectRefresh && !needsChildRecurse {
                return node
            }
            guard node.isDirectory else {
                return node
            }

            let childInsidePackage = insidePackage || node.isPackage

            if !needsDirectRefresh {
                // Only an ancestor: recurse into children that need updating and short-circuit the rest.
                var newChildren: [DiskNode] = []
                newChildren.reserveCapacity(node.children.count)
                var didChange = false
                for child in node.children {
                    if let updated = await refreshNode(child, depth: depth + 1, insidePackage: childInsidePackage, isRoot: false) {
                        if updated !== child { didChange = true }
                        newChildren.append(updated)
                    } else {
                        didChange = true
                    }
                }
                guard didChange else { return node }
                return rebuildDirectoryNode(from: node, newChildren: newChildren, insidePackage: insidePackage)
            }

            // Direct refresh of directory `node`.
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: node.url,
                includingPropertiesForKeys: refreshResourceKeys,
                options: []
            ) else {
                // Avoid wiping a previously known directory on transient permission error.
                return pathExistsOnDisk(node.url.path) ? node : (isRoot ? node : nil)
            }

            var existingByKey: [String: DiskNode] = [:]
            existingByKey.reserveCapacity(node.children.count)
            for child in node.children {
                existingByKey[canonicalPathKey(child.url)] = child
            }

            var newChildren: [DiskNode] = []
            newChildren.reserveCapacity(contents.count)

            for childURL in contents {
                if Task.isCancelled { return node }
                let childStd = childURL.standardizedFileURL
                let childPath = childStd.path
                if DiskScanner.isSkippedRootSubpath(childPath) { continue }
                let childKey = canonicalPathKey(path: childPath)
                let vals = try? childStd.resourceValues(forKeys: refreshResourceKeySet)
                let isSymlink = vals?.isSymbolicLink ?? false
                let isDir = vals?.isDirectory ?? false
                let existing = existingByKey[childKey]

                if !isSymlink && isDir {
                    if scanResult.excludedCloudDrives && CloudDriveClassifier.isCloudDriveDirectory(url: childStd) {
                        continue
                    }
                    if let existingDir = existing, existingDir.isDirectory {
                        if let updated = await refreshNode(
                            existingDir,
                            depth: depth + 1,
                            insidePackage: childInsidePackage,
                            isRoot: false
                        ) {
                            newChildren.append(updated)
                        }
                    } else {
                        // Brand-new directory discovered via FSEvents.
                        let nextDepth = depth + 1
                        if let maxDepth = scanResult.maxDepth, nextDepth >= maxDepth {
                            if let summary = try? scanner.summarizeShallowDirectory(
                                url: childStd,
                                insidePackage: childInsidePackage,
                                options: options
                            ) {
                                newChildren.append(summary)
                            }
                        } else {
                            let childMaxDepth = scanResult.maxDepth.map { max(1, $0 - nextDepth) }
                            let childOptions = ScanOptions(
                                excludeCloudDrives: scanResult.excludedCloudDrives,
                                maxDepth: childMaxDepth
                            )
                            if let scanned = try? await scanner.scan(rootURL: childStd, options: childOptions) {
                                newChildren.append(scanned.rootNode)
                            }
                        }
                    }
                } else {
                    if let fileNode = scanner.scanSingleFileOrSymlink(
                        url: childStd,
                        existingID: existing?.id,
                        insidePackage: childInsidePackage,
                        options: options
                    ) {
                        newChildren.append(fileNode)
                    }
                }
            }

            return rebuildDirectoryNode(from: node, newChildren: newChildren, insidePackage: insidePackage)
        }

        guard let updatedRoot = await refreshNode(rootNode, depth: 0, insidePackage: rootNode.isPackage, isRoot: true),
              !Task.isCancelled
        else {
            return nil
        }

        return ScanResult(
            rootNode: updatedRoot,
            totalFilesScanned: updatedRoot.fileCount,
            totalDirectoriesScanned: max(1, countScannedDirectories(in: updatedRoot)),
            skippedPermissionCount: scanResult.skippedPermissionCount,
            inaccessiblePaths: scanResult.inaccessiblePaths,
            excludedCloudDriveCount: scanResult.excludedCloudDriveCount,
            excludedCloudDrivePaths: scanResult.excludedCloudDrivePaths,
            maxDepth: scanResult.maxDepth,
            excludedCloudDrives: scanResult.excludedCloudDrives,
            durationSeconds: scanResult.durationSeconds
        )
    }

    private static func rebuildDirectoryNode(
        from node: DiskNode,
        newChildren: [DiskNode],
        insidePackage: Bool
    ) -> DiskNode {
        var sorted = newChildren
        sorted.sort { $0.allocatedSize > $1.allocatedSize }
        let totalAllocated = sorted.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let totalLogical = sorted.reduce(Int64(0)) { $0 + $1.logicalSize }
        let totalFiles = sorted.reduce(0) { $0 + $1.fileCount }
        let dirJunk = node.junkClassification ?? JunkClassifier.classify(
            url: node.url,
            isDirectory: true,
            sizeBytes: totalAllocated,
            insidePackage: insidePackage
        )
        let totalReclaimable: Int64 = dirJunk != nil
            ? totalAllocated
            : sorted.reduce(0) { $0 + $1.reclaimableSize }

        return DiskNode(
            id: node.id,
            name: node.name,
            url: node.url,
            isDirectory: true,
            isPackage: node.isPackage,
            allocatedSize: totalAllocated,
            logicalSize: totalLogical,
            fileCount: totalFiles,
            modificationDate: node.modificationDate,
            fileExtension: node.fileExtension,
            category: node.category,
            junkClassification: dirJunk,
            reclaimableSize: totalReclaimable,
            isShallowSummary: node.isShallowSummary,
            children: sorted
        )
    }
}
