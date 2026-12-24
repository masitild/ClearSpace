import Foundation

public struct ScanProgress: Sendable, Equatable {
    public let filesScanned: Int
    public let directoriesScanned: Int
    public let totalBytesFound: Int64
    public let reclaimableBytesFound: Int64
    public let skippedPermissionCount: Int
    public let currentPath: String

    public init(
        filesScanned: Int = 0,
        directoriesScanned: Int = 0,
        totalBytesFound: Int64 = 0,
        reclaimableBytesFound: Int64 = 0,
        skippedPermissionCount: Int = 0,
        currentPath: String = ""
    ) {
        self.filesScanned = filesScanned
        self.directoriesScanned = directoriesScanned
        self.totalBytesFound = totalBytesFound
        self.reclaimableBytesFound = reclaimableBytesFound
        self.skippedPermissionCount = skippedPermissionCount
        self.currentPath = currentPath
    }
}

public struct ScanResult: Sendable {
    public let rootNode: DiskNode
    public let totalFilesScanned: Int
    public let totalDirectoriesScanned: Int
    public let skippedPermissionCount: Int
    public let inaccessiblePaths: [URL]
    public let durationSeconds: TimeInterval

    public init(
        rootNode: DiskNode,
        totalFilesScanned: Int,
        totalDirectoriesScanned: Int,
        skippedPermissionCount: Int,
        inaccessiblePaths: [URL],
        durationSeconds: TimeInterval
    ) {
        self.rootNode = rootNode
        self.totalFilesScanned = totalFilesScanned
        self.totalDirectoriesScanned = totalDirectoriesScanned
        self.skippedPermissionCount = skippedPermissionCount
        self.inaccessiblePaths = inaccessiblePaths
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
/// - Reports APFS allocated block size (`totalFileAllocatedSizeKey` / `fileAllocatedSizeKey`)
/// - Never follows symbolic links (prevents symlink loops & double counting)
/// - Respects volume boundaries when scanning `/` to avoid APFS/mount double counting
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

    public init() {}

    public func scan(
        rootURL: URL,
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

        let rootValues = try? standardizedURL.resourceValues(forKeys: Self.resourceKeySet)
        let rootVolumeID = rootValues?.volumeIdentifier as? NSObject
        let isScanningSystemRoot = standardizedURL.path == "/"

        var state = MutableScanState(startTime: startTime, onProgress: onProgress)
        let rootNode = try scanDirectory(
            url: standardizedURL,
            values: rootValues,
            rootVolumeID: rootVolumeID,
            isScanningSystemRoot: isScanningSystemRoot,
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
            durationSeconds: duration
        )
    }

    private func scanDirectory(
        url: URL,
        values: URLResourceValues?,
        rootVolumeID: NSObject?,
        isScanningSystemRoot: Bool,
        state: inout MutableScanState
    ) throws -> DiskNode {
        try Task.checkCancellation()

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
            let isPackage = values?.isPackage ?? false
            return DiskNode(
                name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                url: url,
                isDirectory: true,
                isPackage: isPackage,
                allocatedSize: 0,
                logicalSize: 0,
                fileCount: 0,
                modificationDate: values?.contentModificationDate,
                junkClassification: JunkClassifier.classify(url: url, isDirectory: true, sizeBytes: 0),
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
            if isScanningSystemRoot && Self.skippedRootSubpaths.contains(childPath) {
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
                    isScanningSystemRoot: isScanningSystemRoot,
                    state: &state
                )
                children.append(dirNode)
                totalAllocated += dirNode.allocatedSize
                totalLogical += dirNode.logicalSize
                totalFileCount += dirNode.fileCount
            } else {
                let allocSize = Self.allocatedSize(from: childValues)
                let logSize = Self.logicalSize(from: childValues, fallback: allocSize)
                let junk = JunkClassifier.classify(url: childURL, isDirectory: false, sizeBytes: allocSize)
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

        let dirIsPackage = values?.isPackage ?? false
        let dirJunk = JunkClassifier.classify(url: url, isDirectory: true, sizeBytes: totalAllocated)
        let dirReclaimable: Int64
        if dirJunk != nil {
            dirReclaimable = totalAllocated
        } else {
            dirReclaimable = children.reduce(0) { $0 + $1.reclaimableSize }
        }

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
        var lastReportTime: CFAbsoluteTime
        var lastReportedItems: Int = 0
        let onProgress: (@Sendable (ScanProgress) -> Void)?

        init(startTime: CFAbsoluteTime, onProgress: (@Sendable (ScanProgress) -> Void)?) {
            self.lastReportTime = startTime
            self.onProgress = onProgress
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
                        currentPath: currentPath
                    )
                )
            }
        }
    }
}
