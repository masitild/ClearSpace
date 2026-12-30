import Darwin
import Foundation

public struct ScanProgress: Sendable, Equatable {
    public let filesScanned: Int
    public let directoriesScanned: Int
    public let totalBytesFound: Int64
    public let reclaimableBytesFound: Int64
    public let skippedPermissionCount: Int
    public let excludedCloudDriveCount: Int
    public let currentPath: String

    public init(
        filesScanned: Int = 0,
        directoriesScanned: Int = 0,
        totalBytesFound: Int64 = 0,
        reclaimableBytesFound: Int64 = 0,
        skippedPermissionCount: Int = 0,
        excludedCloudDriveCount: Int = 0,
        currentPath: String = ""
    ) {
        self.filesScanned = filesScanned
        self.directoriesScanned = directoriesScanned
        self.totalBytesFound = totalBytesFound
        self.reclaimableBytesFound = reclaimableBytesFound
        self.skippedPermissionCount = skippedPermissionCount
        self.excludedCloudDriveCount = excludedCloudDriveCount
        self.currentPath = currentPath
    }
}

public struct ScanResult: Sendable {
    public let rootNode: DiskNode
    public let totalFilesScanned: Int
    public let totalDirectoriesScanned: Int
    public let skippedPermissionCount: Int
    public let inaccessiblePaths: [URL]
    public let excludedCloudDriveCount: Int
    public let excludedCloudDrivePaths: [URL]
    public let maxDepth: Int?
    public let excludedCloudDrives: Bool
    public let durationSeconds: TimeInterval

    public init(
        rootNode: DiskNode,
        totalFilesScanned: Int,
        totalDirectoriesScanned: Int,
        skippedPermissionCount: Int,
        inaccessiblePaths: [URL],
        excludedCloudDriveCount: Int = 0,
        excludedCloudDrivePaths: [URL] = [],
        maxDepth: Int? = nil,
        excludedCloudDrives: Bool = false,
        durationSeconds: TimeInterval
    ) {
        self.rootNode = rootNode
        self.totalFilesScanned = totalFilesScanned
        self.totalDirectoriesScanned = totalDirectoriesScanned
        self.skippedPermissionCount = skippedPermissionCount
        self.inaccessiblePaths = inaccessiblePaths
        self.excludedCloudDriveCount = excludedCloudDriveCount
        self.excludedCloudDrivePaths = excludedCloudDrivePaths
        self.maxDepth = maxDepth
        self.excludedCloudDrives = excludedCloudDrives
        self.durationSeconds = durationSeconds
    }
}

public enum DiskScannerError: Error, LocalizedError, Sendable {
    case targetDoesNotExist(URL)
    case notADirectory(URL)

    public var errorDescription: String? {
        switch self {
        case .targetDoesNotExist(let url):
            return "The selected path does not exist: \(url.path)"
        case .notADirectory(let url):
            return "The selected path is not a folder: \(url.path)"
        }
    }
}

/// Strictly read-only, cancellable macOS disk scanner.
/// - Reports APFS allocated block size (`totalFileAllocatedSizeKey` / `fileAllocatedSizeKey` or `st_blocks * 512`)
/// - Never follows symbolic links (prevents symlink loops & double counting)
/// - Respects volume boundaries when scanning `/` to avoid APFS/mount double counting
/// - Optionally excludes cloud-sync directories and un-downloaded iCloud placeholders
/// - Optionally caps interactive tree depth (`maxDepth`) for fast Quick Scans using POSIX `opendir`/`lstat`
public final class DiskScanner: Sendable {
    private static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .totalFileSizeKey,
        .fileSizeKey,
        .contentModificationDateKey,
        .volumeIdentifierKey,
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    private static let skippedRootSubpaths: Set<String> = [
        "/dev",
        "/Volumes",
        "/System/Volumes/Data",
        "/System/Volumes/Preboot",
        "/System/Volumes/VM",
        "/System/Volumes/Update",
        "/System/Volumes/xarts",
        "/System/Volumes/iSCPreboot",
        "/System/Volumes/Hardware",
    ]

    public static func isSkippedRootSubpath(_ path: String) -> Bool {
        skippedRootSubpaths.contains(path)
    }

    public init() {}

    /// Rapidly summarizes a directory at a Quick Scan shallow boundary via POSIX traversal,
    /// returning a `DiskNode` with `isShallowSummary = true` and empty `children`.
    public func summarizeShallowDirectory(
        url: URL,
        existingID: UUID? = nil,
        displayName: String? = nil,
        insidePackage: Bool = false,
        options: ScanOptions = ScanOptions()
    ) throws -> DiskNode {
        try Task.checkCancellation()
        let standardizedURL = url.standardizedFileURL
        let resolvedURL = standardizedURL.resolvingSymlinksInPath().standardizedFileURL
        let values = try? standardizedURL.resourceValues(forKeys: Self.resourceKeySet)
        let dirIsPackage = values?.isPackage ?? false
        let childInsidePackage = insidePackage || dirIsPackage
        let customExclusions = Set(options.customExcludedPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        var rootStat = stat()
        let rootDev: dev_t? = (stat(resolvedURL.path, &rootStat) == 0) ? rootStat.st_dev : nil

        let dirJunk = JunkClassifier.classify(
            url: standardizedURL,
            isDirectory: true,
            sizeBytes: 0,
            insidePackage: insidePackage
        )
        var state = MutableScanState(startTime: CFAbsoluteTimeGetCurrent(), onProgress: nil)
        let totals = try accumulateSubtreePOSIX(
            rootPath: standardizedURL.path,
            rootDev: rootDev,
            rootInsideJunk: dirJunk != nil,
            rootInsidePackage: childInsidePackage,
            options: options,
            customExclusions: customExclusions,
            state: &state
        )
        let finalDirJunk = JunkClassifier.classify(
            url: standardizedURL,
            isDirectory: true,
            sizeBytes: totals.allocated,
            insidePackage: insidePackage
        )
        let dirReclaimable: Int64 = finalDirJunk != nil ? totals.allocated : totals.reclaimable
        let name = displayName ?? (standardizedURL.lastPathComponent.isEmpty ? standardizedURL.path : standardizedURL.lastPathComponent)

        return DiskNode(
            id: existingID ?? UUID(),
            name: name,
            url: standardizedURL,
            isDirectory: true,
            isPackage: dirIsPackage,
            allocatedSize: totals.allocated,
            logicalSize: totals.logical,
            fileCount: totals.fileCount,
            modificationDate: values?.contentModificationDate,
            junkClassification: finalDirJunk,
            reclaimableSize: dirReclaimable,
            isShallowSummary: true,
            children: []
        )
    }

    /// Stats a single non-directory file or symbolic link for targeted incremental refreshes.
    /// Returns `nil` when the path no longer exists or is excluded as a cloud placeholder.
    public func scanSingleFileOrSymlink(
        url: URL,
        existingID: UUID? = nil,
        insidePackage: Bool = false,
        options: ScanOptions = ScanOptions()
    ) -> DiskNode? {
        let standardizedURL = url.standardizedFileURL
        guard let values = try? standardizedURL.resourceValues(forKeys: Self.resourceKeySet) else {
            return nil
        }
        let isSymlink = values.isSymbolicLink ?? false
        if isSymlink {
            let allocSize = Self.allocatedSize(from: values)
            let logSize = Self.logicalSize(from: values, fallback: allocSize)
            return DiskNode(
                id: existingID ?? UUID(),
                name: standardizedURL.lastPathComponent,
                url: standardizedURL,
                isDirectory: false,
                isPackage: false,
                allocatedSize: allocSize,
                logicalSize: logSize,
                fileCount: 1,
                modificationDate: values.contentModificationDate,
                junkClassification: nil,
                children: []
            )
        }
        if options.excludeCloudDrives && CloudDriveClassifier.isCloudOnlyPlaceholder(values: values) {
            return nil
        }
        let isPackage = values.isPackage ?? false
        let allocSize = Self.allocatedSize(from: values)
        let logSize = Self.logicalSize(from: values, fallback: allocSize)
        let junk = JunkClassifier.classify(
            url: standardizedURL,
            isDirectory: false,
            sizeBytes: allocSize,
            insidePackage: insidePackage
        )
        return DiskNode(
            id: existingID ?? UUID(),
            name: standardizedURL.lastPathComponent,
            url: standardizedURL,
            isDirectory: false,
            isPackage: isPackage,
            allocatedSize: allocSize,
            logicalSize: logSize,
            fileCount: 1,
            modificationDate: values.contentModificationDate,
            junkClassification: junk,
            children: []
        )
    }

    public func scan(
        rootURL: URL,
        options: ScanOptions = ScanOptions(),
        onProgress: (@Sendable (ScanProgress) -> Void)? = nil
    ) async throws -> ScanResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        let standardizedURL = rootURL.standardizedFileURL

        let fm = FileManager.default
        var isDirObjC: ObjCBool = false
        guard fm.fileExists(atPath: standardizedURL.path, isDirectory: &isDirObjC) else {
            throw DiskScannerError.targetDoesNotExist(standardizedURL)
        }
        guard isDirObjC.boolValue else {
            throw DiskScannerError.notADirectory(standardizedURL)
        }

        let resolvedRootURL = standardizedURL.resolvingSymlinksInPath().standardizedFileURL
        let rootValues = try? resolvedRootURL.resourceValues(forKeys: Self.resourceKeySet)
        let rootVolumeID = rootValues?.volumeIdentifier as? NSObject

        var rootStat = stat()
        let rootDev: dev_t? = (stat(resolvedRootURL.path, &rootStat) == 0) ? rootStat.st_dev : nil
        let customExclusions = Set(options.customExcludedPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        var state = MutableScanState(startTime: startTime, onProgress: onProgress)
        let rootNode = try scanDirectory(
            url: standardizedURL,
            values: rootValues,
            rootVolumeID: rootVolumeID,
            rootDev: rootDev,
            depth: 0,
            insidePackage: rootValues?.isPackage ?? false,
            options: options,
            customExclusions: customExclusions,
            state: &state
        )

        state.emitProgress(currentPath: standardizedURL.path, force: true)
        let duration = max(0, CFAbsoluteTimeGetCurrent() - startTime)

        return ScanResult(
            rootNode: rootNode,
            totalFilesScanned: state.filesScanned,
            totalDirectoriesScanned: state.directoriesScanned,
            skippedPermissionCount: state.skippedPermissionCount,
            inaccessiblePaths: state.inaccessiblePaths,
            excludedCloudDriveCount: state.excludedCloudDriveCount,
            excludedCloudDrivePaths: state.excludedCloudDrivePaths,
            maxDepth: options.maxDepth,
            excludedCloudDrives: options.excludeCloudDrives,
            durationSeconds: duration
        )
    }

    /// Rapidly scans high-value macOS cleanup hotspots (Downloads, Caches, DerivedData, Logs, Trash, etc.)
    /// without walking unrelated user documents or cloud folders.
    public func scanHotspots(
        homeDirectory: String = NSHomeDirectory(),
        options: ScanOptions = ScanOptions(),
        onProgress: (@Sendable (ScanProgress) -> Void)? = nil
    ) async throws -> ScanResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        let hotspots = HotspotCatalog.existingHotspots(homeDirectory: homeDirectory)

        var childNodes: [DiskNode] = []
        var totalFiles = 0
        var totalDirs = 0
        var totalSkipped = 0
        var inaccessible: [URL] = []
        var totalExcludedCloud = 0
        var excludedCloudPaths: [URL] = []

        for hotspot in hotspots {
            try Task.checkCancellation()
            let baseFiles = totalFiles
            let baseDirs = totalDirs
            let baseBytes = childNodes.reduce(Int64(0)) { $0 + $1.allocatedSize }
            let baseReclaimable = childNodes.reduce(Int64(0)) { $0 + $1.reclaimableSize }
            let baseSkipped = totalSkipped
            let baseExcluded = totalExcludedCloud

            do {
                let res = try await scan(
                    rootURL: hotspot.url,
                    options: options
                ) { p in
                    onProgress?(
                        ScanProgress(
                            filesScanned: baseFiles + p.filesScanned,
                            directoriesScanned: baseDirs + p.directoriesScanned,
                            totalBytesFound: baseBytes + p.totalBytesFound,
                            reclaimableBytesFound: baseReclaimable + p.reclaimableBytesFound,
                            skippedPermissionCount: baseSkipped + p.skippedPermissionCount,
                            excludedCloudDriveCount: baseExcluded + p.excludedCloudDriveCount,
                            currentPath: p.currentPath
                        )
                    )
                }

                // Present each hotspot with its friendly display name while keeping its real URL.
                let namedNode = DiskNode(
                    name: hotspot.title,
                    url: res.rootNode.url,
                    isDirectory: true,
                    isPackage: res.rootNode.isPackage,
                    allocatedSize: res.rootNode.allocatedSize,
                    logicalSize: res.rootNode.logicalSize,
                    fileCount: res.rootNode.fileCount,
                    modificationDate: res.rootNode.modificationDate,
                    junkClassification: res.rootNode.junkClassification,
                    reclaimableSize: res.rootNode.reclaimableSize,
                    isShallowSummary: res.rootNode.isShallowSummary,
                    children: res.rootNode.children
                )
                childNodes.append(namedNode)
                totalFiles += res.totalFilesScanned
                totalDirs += res.totalDirectoriesScanned
                totalSkipped += res.skippedPermissionCount
                inaccessible.append(contentsOf: res.inaccessiblePaths.prefix(max(0, 50 - inaccessible.count)))
                totalExcludedCloud += res.excludedCloudDriveCount
                excludedCloudPaths.append(contentsOf: res.excludedCloudDrivePaths.prefix(max(0, 50 - excludedCloudPaths.count)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                totalSkipped += 1
                if inaccessible.count < 50 {
                    inaccessible.append(hotspot.url)
                }
            }
        }

        childNodes.sort { $0.allocatedSize > $1.allocatedSize }
        let sumAllocated = childNodes.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let sumLogical = childNodes.reduce(Int64(0)) { $0 + $1.logicalSize }
        let sumFiles = childNodes.reduce(0) { $0 + $1.fileCount }
        let sumReclaimable = childNodes.reduce(Int64(0)) { $0 + $1.reclaimableSize }
        let duration = max(0, CFAbsoluteTimeGetCurrent() - startTime)

        let virtualRoot = DiskNode(
            name: "Big Unneeded Hotspots",
            url: URL(fileURLWithPath: homeDirectory).standardizedFileURL,
            isDirectory: true,
            allocatedSize: sumAllocated,
            logicalSize: sumLogical,
            fileCount: sumFiles,
            reclaimableSize: sumReclaimable,
            children: childNodes
        )

        onProgress?(
            ScanProgress(
                filesScanned: totalFiles,
                directoriesScanned: totalDirs,
                totalBytesFound: sumAllocated,
                reclaimableBytesFound: sumReclaimable,
                skippedPermissionCount: totalSkipped,
                excludedCloudDriveCount: totalExcludedCloud,
                currentPath: virtualRoot.url.path
            )
        )

        return ScanResult(
            rootNode: virtualRoot,
            totalFilesScanned: totalFiles,
            totalDirectoriesScanned: totalDirs,
            skippedPermissionCount: totalSkipped,
            inaccessiblePaths: inaccessible,
            excludedCloudDriveCount: totalExcludedCloud,
            excludedCloudDrivePaths: excludedCloudPaths,
            maxDepth: options.maxDepth,
            excludedCloudDrives: options.excludeCloudDrives,
            durationSeconds: duration
        )
    }

    private func scanDirectory(
        url: URL,
        values: URLResourceValues?,
        rootVolumeID: NSObject?,
        rootDev: dev_t?,
        depth: Int,
        insidePackage: Bool = false,
        options: ScanOptions,
        customExclusions: Set<String>,
        state: inout MutableScanState
    ) throws -> DiskNode {
        try Task.checkCancellation()

        let dirIsPackage = values?.isPackage ?? false
        let childInsidePackage = insidePackage || dirIsPackage

        // Quick Scan shallow boundary: sum subtree rapidly via POSIX without materializing deeper nodes.
        if let maxDepth = options.maxDepth, depth >= maxDepth {
            let dirJunk = JunkClassifier.classify(
                url: url,
                isDirectory: true,
                sizeBytes: 0,
                insidePackage: insidePackage
            )
            let totals = try accumulateSubtreePOSIX(
                rootPath: url.path,
                rootDev: rootDev,
                rootInsideJunk: dirJunk != nil,
                rootInsidePackage: childInsidePackage,
                options: options,
                customExclusions: customExclusions,
                state: &state
            )
            let finalDirJunk = JunkClassifier.classify(
                url: url,
                isDirectory: true,
                sizeBytes: totals.allocated,
                insidePackage: insidePackage
            )
            let dirReclaimable: Int64 = finalDirJunk != nil ? totals.allocated : totals.reclaimable
            if finalDirJunk != nil {
                state.reclaimableBytesFound += max(0, totals.allocated - totals.reclaimable)
            }

            return DiskNode(
                name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                url: url,
                isDirectory: true,
                isPackage: dirIsPackage,
                allocatedSize: totals.allocated,
                logicalSize: totals.logical,
                fileCount: totals.fileCount,
                modificationDate: values?.contentModificationDate,
                junkClassification: finalDirJunk,
                reclaimableSize: dirReclaimable,
                isShallowSummary: true,
                children: []
            )
        }

        state.directoriesScanned += 1
        state.emitProgress(currentPath: url.path, force: false)

        let fm = FileManager.default
        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: Self.resourceKeys,
                options: []
            )
        } catch {
            state.skippedPermissionCount += 1
            if state.inaccessiblePaths.count < 50 {
                state.inaccessiblePaths.append(url)
            }
            return DiskNode(
                name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                url: url,
                isDirectory: true,
                isPackage: dirIsPackage,
                allocatedSize: 0,
                logicalSize: 0,
                fileCount: 0,
                modificationDate: values?.contentModificationDate,
                junkClassification: JunkClassifier.classify(
                    url: url,
                    isDirectory: true,
                    sizeBytes: 0,
                    insidePackage: insidePackage
                ),
                children: []
            )
        }

        var children: [DiskNode] = []
        children.reserveCapacity(contents.count)

        var totalAllocated: Int64 = 0
        var totalLogical: Int64 = 0
        var totalFileCount = 0

        for childURL in contents {
            try Task.checkCancellation()

            let childPath = childURL.standardizedFileURL.path
            if Self.skippedRootSubpaths.contains(childPath) {
                continue
            }
            if customExclusions.contains(childPath) {
                continue
            }

            let childValues = try? childURL.resourceValues(forKeys: Self.resourceKeySet)
            let isSymlink = childValues?.isSymbolicLink ?? false
            let isDir = childValues?.isDirectory ?? false
            let isPackage = childValues?.isPackage ?? false

            if isSymlink {
                let allocSize = Self.allocatedSize(from: childValues)
                let logSize = Self.logicalSize(from: childValues, fallback: allocSize)
                let node = DiskNode(
                    name: childURL.lastPathComponent,
                    url: childURL,
                    isDirectory: false,
                    isPackage: false,
                    allocatedSize: allocSize,
                    logicalSize: logSize,
                    fileCount: 1,
                    modificationDate: childValues?.contentModificationDate,
                    junkClassification: nil,
                    children: []
                )
                children.append(node)
                totalAllocated += allocSize
                totalLogical += logSize
                totalFileCount += 1
                state.filesScanned += 1
                state.totalBytesFound += allocSize
                continue
            }

            if isDir {
                if options.excludeCloudDrives && CloudDriveClassifier.isCloudDriveDirectory(url: childURL) {
                    state.recordExcludedCloud(url: childURL)
                    continue
                }
                if let rootVol = rootVolumeID,
                   let childVol = childValues?.volumeIdentifier as? NSObject,
                   !rootVol.isEqual(childVol)
                {
                    continue
                }
                let dirNode = try scanDirectory(
                    url: childURL,
                    values: childValues,
                    rootVolumeID: rootVolumeID,
                    rootDev: rootDev,
                    depth: depth + 1,
                    insidePackage: childInsidePackage,
                    options: options,
                    customExclusions: customExclusions,
                    state: &state
                )
                children.append(dirNode)
                totalAllocated += dirNode.allocatedSize
                totalLogical += dirNode.logicalSize
                totalFileCount += dirNode.fileCount
            } else {
                if options.excludeCloudDrives && CloudDriveClassifier.isCloudOnlyPlaceholder(values: childValues) {
                    state.recordExcludedCloud(url: childURL)
                    continue
                }
                let allocSize = Self.allocatedSize(from: childValues)
                let logSize = Self.logicalSize(from: childValues, fallback: allocSize)
                let junk = JunkClassifier.classify(
                    url: childURL,
                    isDirectory: false,
                    sizeBytes: allocSize,
                    insidePackage: childInsidePackage
                )
                let fileNode = DiskNode(
                    name: childURL.lastPathComponent,
                    url: childURL,
                    isDirectory: false,
                    isPackage: isPackage,
                    allocatedSize: allocSize,
                    logicalSize: logSize,
                    fileCount: 1,
                    modificationDate: childValues?.contentModificationDate,
                    junkClassification: junk,
                    children: []
                )
                children.append(fileNode)
                totalAllocated += allocSize
                totalLogical += logSize
                totalFileCount += 1
                state.filesScanned += 1
                state.totalBytesFound += allocSize
                if junk != nil {
                    state.reclaimableBytesFound += allocSize
                }
                state.emitProgress(currentPath: childURL.path, force: false)
            }
        }

        children.sort { $0.allocatedSize > $1.allocatedSize }

        let dirJunk = JunkClassifier.classify(
            url: url,
            isDirectory: true,
            sizeBytes: totalAllocated,
            insidePackage: insidePackage
        )
        let dirReclaimable: Int64 = dirJunk != nil
            ? totalAllocated
            : children.reduce(0) { $0 + $1.reclaimableSize }

        return DiskNode(
            name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
            url: url,
            isDirectory: true,
            isPackage: dirIsPackage,
            allocatedSize: totalAllocated,
            logicalSize: totalLogical,
            fileCount: totalFileCount,
            modificationDate: values?.contentModificationDate,
            junkClassification: dirJunk,
            reclaimableSize: dirReclaimable,
            children: children
        )
    }

    private func accumulateSubtreePOSIX(
        rootPath: String,
        rootDev: dev_t?,
        rootInsideJunk: Bool,
        rootInsidePackage: Bool,
        options: ScanOptions,
        customExclusions: Set<String>,
        state: inout MutableScanState
    ) throws -> (allocated: Int64, logical: Int64, fileCount: Int, reclaimable: Int64) {
        var totalAllocated: Int64 = 0
        var totalLogical: Int64 = 0
        var totalReclaimable: Int64 = 0
        var totalFiles = 0
        var entryCounter = 0

        var stack: [(path: String, insideJunk: Bool, insidePackage: Bool)] = [
            (rootPath, rootInsideJunk, rootInsidePackage),
        ]
        while let current = stack.popLast() {
            let currentDir = current.path
            state.directoriesScanned += 1
            guard let dir = opendir(currentDir) else {
                state.skippedPermissionCount += 1
                if state.inaccessiblePaths.count < 50 {
                    state.inaccessiblePaths.append(URL(fileURLWithPath: currentDir))
                }
                continue
            }
            defer { closedir(dir) }

            while let entryPtr = readdir(dir) {
                entryCounter += 1
                if entryCounter % 512 == 0 {
                    try Task.checkCancellation()
                }

                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." {
                    continue
                }

                let childPath = currentDir == "/" ? "/\(name)" : "\(currentDir)/\(name)"
                if Self.skippedRootSubpaths.contains(childPath) {
                    continue
                }
                if customExclusions.contains(childPath) {
                    continue
                }

                var st = stat()
                if lstat(childPath, &st) != 0 {
                    continue
                }

                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK {
                    let alloc = Int64(st.st_blocks) * 512
                    let log = Int64(st.st_size)
                    totalAllocated += alloc
                    totalLogical += log
                    totalFiles += 1
                    state.filesScanned += 1
                    state.totalBytesFound += alloc
                    continue
                }

                if mode == S_IFDIR {
                    if let rootDev, st.st_dev != rootDev {
                        continue
                    }
                    if options.excludeCloudDrives && CloudDriveClassifier.isCloudDrivePath(childPath, lastComponent: name) {
                        state.recordExcludedCloud(url: URL(fileURLWithPath: childPath))
                        continue
                    }
                    let childURL = URL(fileURLWithPath: childPath)
                    let isPkg = current.insidePackage || childURL.pathExtension.lowercased() == "app"
                    let dirIsJunk = current.insideJunk || (
                        !current.insidePackage
                            && JunkClassifier.classify(url: childURL, isDirectory: true, sizeBytes: 0, insidePackage: current.insidePackage) != nil
                    )
                    stack.append((childPath, dirIsJunk, isPkg))
                } else {
                    if options.excludeCloudDrives && (st.st_flags & UInt32(SF_DATALESS)) != 0 {
                        state.recordExcludedCloud(url: URL(fileURLWithPath: childPath))
                        continue
                    }
                    let alloc = Int64(st.st_blocks) * 512
                    let log = Int64(st.st_size)
                    totalAllocated += alloc
                    totalLogical += log
                    totalFiles += 1
                    state.filesScanned += 1
                    state.totalBytesFound += alloc
                    if current.insideJunk || (
                        !current.insidePackage
                            && JunkClassifier.classify(url: URL(fileURLWithPath: childPath), isDirectory: false, sizeBytes: alloc, insidePackage: current.insidePackage) != nil
                    ) {
                        totalReclaimable += alloc
                        state.reclaimableBytesFound += alloc
                    }
                }
            }

            state.emitProgress(currentPath: currentDir, force: false)
        }

        return (totalAllocated, totalLogical, totalFiles, totalReclaimable)
    }

    private static func allocatedSize(from values: URLResourceValues?) -> Int64 {
        guard let values else { return 0 }
        if let totalAlloc = values.totalFileAllocatedSize, totalAlloc >= 0 {
            return Int64(totalAlloc)
        }
        if let fileAlloc = values.fileAllocatedSize, fileAlloc >= 0 {
            return Int64(fileAlloc)
        }
        if let total = values.totalFileSize, total >= 0 {
            return Int64(total)
        }
        if let size = values.fileSize, size >= 0 {
            return Int64(size)
        }
        return 0
    }

    private static func logicalSize(from values: URLResourceValues?, fallback: Int64) -> Int64 {
        guard let values else { return fallback }
        if let total = values.totalFileSize, total >= 0 {
            return Int64(total)
        }
        if let size = values.fileSize, size >= 0 {
            return Int64(size)
        }
        return fallback
    }

    private struct MutableScanState {
        var filesScanned: Int = 0
        var directoriesScanned: Int = 0
        var totalBytesFound: Int64 = 0
        var reclaimableBytesFound: Int64 = 0
        var skippedPermissionCount: Int = 0
        var inaccessiblePaths: [URL] = []
        var excludedCloudDriveCount: Int = 0
        var excludedCloudDrivePaths: [URL] = []
        var lastReportTime: CFAbsoluteTime
        var lastReportedItems: Int = 0
        let onProgress: (@Sendable (ScanProgress) -> Void)?

        init(startTime: CFAbsoluteTime, onProgress: (@Sendable (ScanProgress) -> Void)?) {
            self.lastReportTime = startTime
            self.onProgress = onProgress
        }

        mutating func recordExcludedCloud(url: URL) {
            excludedCloudDriveCount += 1
            if excludedCloudDrivePaths.count < 50 {
                excludedCloudDrivePaths.append(url)
            }
        }

        mutating func emitProgress(currentPath: String, force: Bool) {
            guard let onProgress else { return }
            let totalItems = filesScanned + directoriesScanned
            let now = CFAbsoluteTimeGetCurrent()
            if force || (totalItems - lastReportedItems >= 250) || (now - lastReportTime >= 0.1) {
                lastReportTime = now
                lastReportedItems = totalItems
                onProgress(
                    ScanProgress(
                        filesScanned: filesScanned,
                        directoriesScanned: directoriesScanned,
                        totalBytesFound: totalBytesFound,
                        reclaimableBytesFound: reclaimableBytesFound,
                        skippedPermissionCount: skippedPermissionCount,
                        excludedCloudDriveCount: excludedCloudDriveCount,
                        currentPath: currentPath
                    )
                )
            }
        }
    }
}
