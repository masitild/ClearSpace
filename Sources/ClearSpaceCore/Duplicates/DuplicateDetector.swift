import CryptoKit
import Darwin
import Foundation

public struct DuplicateGroup: Identifiable, Sendable {
    public let id: UUID
    public let sha256: String
    public let logicalSize: Int64
    public let allocatedSize: Int64
    public let files: [DiskNode]
    public var fileCount: Int { files.count }
    public let wastedBytes: Int64

    public var shortHash: String {
        String(sha256.prefix(12))
    }

    public init(
        id: UUID = UUID(),
        sha256: String,
        logicalSize: Int64,
        allocatedSize: Int64,
        files: [DiskNode]
    ) {
        self.id = id
        self.sha256 = sha256
        self.logicalSize = max(0, logicalSize)
        self.allocatedSize = max(0, allocatedSize)
        self.files = files
        self.wastedBytes = max(0, allocatedSize) * Int64(max(0, files.count - 1))
    }
}

public struct DuplicateScanProgress: Sendable, Equatable {
    public let stage: String
    public let candidatesExamined: Int
    public let totalCandidates: Int
    public let groupsFound: Int
    public let wastedBytesFound: Int64

    public init(
        stage: String = "Idle",
        candidatesExamined: Int = 0,
        totalCandidates: Int = 0,
        groupsFound: Int = 0,
        wastedBytesFound: Int64 = 0
    ) {
        self.stage = stage
        self.candidatesExamined = candidatesExamined
        self.totalCandidates = totalCandidates
        self.groupsFound = groupsFound
        self.wastedBytesFound = wastedBytesFound
    }
}

public struct DuplicateScanOptions: Sendable, Equatable {
    public var minFileSizeBytes: Int64
    public var skipInsidePackages: Bool
    public var maxGroups: Int

    public init(
        minFileSizeBytes: Int64 = 100_000,
        skipInsidePackages: Bool = true,
        maxGroups: Int = 500
    ) {
        self.minFileSizeBytes = max(1, minFileSizeBytes)
        self.skipInsidePackages = skipInsidePackages
        self.maxGroups = max(1, maxGroups)
    }
}

public struct DuplicateReport: Sendable {
    public let groups: [DuplicateGroup]
    public let totalDuplicateFiles: Int
    public let totalWastedBytes: Int64
    public let minFileSizeBytes: Int64
    public let skippedHardlinkCount: Int
    public let durationSeconds: TimeInterval

    public init(
        groups: [DuplicateGroup],
        totalDuplicateFiles: Int,
        totalWastedBytes: Int64,
        minFileSizeBytes: Int64,
        skippedHardlinkCount: Int,
        durationSeconds: TimeInterval
    ) {
        self.groups = groups
        self.totalDuplicateFiles = totalDuplicateFiles
        self.totalWastedBytes = totalWastedBytes
        self.minFileSizeBytes = minFileSizeBytes
        self.skippedHardlinkCount = skippedHardlinkCount
        self.durationSeconds = durationSeconds
    }
}

public struct DuplicateKeepConstraint: Sendable, Equatable {
    public let keptURL: URL
    public let expectedSHA256: String

    public init(keptURL: URL, expectedSHA256: String) {
        self.keptURL = keptURL.standardizedFileURL
        self.expectedSHA256 = expectedSHA256.lowercased()
    }
}

/// Strictly read-only, 3-stage duplicate file detector using CryptoKit SHA-256:
/// 1) Group by exact logical byte size + deduplicate hardlinks (same physical inode)
///    while excluding `.Trash` / `.Trashes` so trashed files are never kept over live copies
/// 2) Partial hash (first 4 KB + last 4 KB)
/// 3) Full streaming SHA-256 (64 KB chunks, constant memory)
public final class DuplicateDetector: Sendable {
    private static let partialChunkSize = 4_096
    private static let streamChunkSize = 65_536

    public init() {}

    public func findDuplicates(
        in root: DiskNode,
        options: DuplicateScanOptions = DuplicateScanOptions(),
        onProgress: (@Sendable (DuplicateScanProgress) -> Void)? = nil
    ) async throws -> DuplicateReport {
        let startTime = CFAbsoluteTimeGetCurrent()

        // Stage 1: Group candidate files by exact logical size.
        onProgress?(DuplicateScanProgress(stage: "Grouping files by size…"))
        var bySize: [Int64: [DiskNode]] = [:]
        try collectCandidates(
            from: root,
            minSize: options.minFileSizeBytes,
            skipInsidePackages: options.skipInsidePackages,
            isRoot: true,
            into: &bySize
        )

        var sizeBuckets: [[DiskNode]] = bySize.values.filter { $0.count >= 2 }
        var skippedHardlinks = 0

        // Stage 1b: Deduplicate hardlinks pointing to the same physical inode.
        var distinctBuckets: [[DiskNode]] = []
        distinctBuckets.reserveCapacity(sizeBuckets.count)
        for bucket in sizeBuckets {
            try Task.checkCancellation()
            var seenIDs: [NSObject] = []
            var unique: [DiskNode] = []
            for node in bucket {
                if let vals = try? node.url.resourceValues(forKeys: [.fileResourceIdentifierKey, .isSymbolicLinkKey]) {
                    if vals.isSymbolicLink == true {
                        continue
                    }
                    if let resourceID = vals.fileResourceIdentifier as? NSObject {
                        if seenIDs.contains(where: { $0.isEqual(resourceID) }) {
                            skippedHardlinks += 1
                            continue
                        }
                        seenIDs.append(resourceID)
                    }
                }
                unique.append(node)
            }
            if unique.count >= 2 {
                distinctBuckets.append(unique)
            }
        }
        sizeBuckets = distinctBuckets

        let totalPartialCandidates = sizeBuckets.reduce(0) { $0 + $1.count }
        var partialExamined = 0
        var partialBuckets: [[DiskNode]] = []

        // Stage 2: Partial hash (first 4 KB + last 4 KB).
        for bucket in sizeBuckets {
            var byPartial: [String: [DiskNode]] = [:]
            for node in bucket {
                try Task.checkCancellation()
                partialExamined += 1
                if partialExamined == 1 || partialExamined % 25 == 0 || partialExamined == totalPartialCandidates {
                    onProgress?(
                        DuplicateScanProgress(
                            stage: "Quick header/footer fingerprint…",
                            candidatesExamined: partialExamined,
                            totalCandidates: totalPartialCandidates
                        )
                    )
                }
                guard let hash = try Self.partialSHA256(url: node.url, logicalSize: node.logicalSize) else {
                    continue
                }
                byPartial[hash, default: []].append(node)
            }
            for matchBucket in byPartial.values where matchBucket.count >= 2 {
                partialBuckets.append(matchBucket)
            }
        }

        let totalFullCandidates = partialBuckets.reduce(0) { $0 + $1.count }
        var fullExamined = 0
        var confirmedGroups: [DuplicateGroup] = []
        var runningWasted: Int64 = 0

        // Stage 3: Full streaming SHA-256 verification.
        for bucket in partialBuckets {
            var byFullHash: [String: [DiskNode]] = [:]
            for node in bucket {
                try Task.checkCancellation()
                fullExamined += 1
                if fullExamined == 1 || fullExamined % 10 == 0 || fullExamined == totalFullCandidates {
                    onProgress?(
                        DuplicateScanProgress(
                            stage: "Verifying full SHA-256…",
                            candidatesExamined: fullExamined,
                            totalCandidates: totalFullCandidates,
                            groupsFound: confirmedGroups.count,
                            wastedBytesFound: runningWasted
                        )
                    )
                }
                guard let fullHash = try Self.fullSHA256(url: node.url) else {
                    continue
                }
                byFullHash[fullHash, default: []].append(node)
            }

            for (hash, matchingNodes) in byFullHash where matchingNodes.count >= 2 {
                let sortedFiles = matchingNodes.sorted { lhs, rhs in
                    let d0 = lhs.modificationDate ?? .distantFuture
                    let d1 = rhs.modificationDate ?? .distantFuture
                    if d0 != d1 { return d0 < d1 }
                    if lhs.url.path.count != rhs.url.path.count {
                        return lhs.url.path.count < rhs.url.path.count
                    }
                    return lhs.url.path.localizedCaseInsensitiveCompare(rhs.url.path) == .orderedAscending
                }
                let representativeAllocated = sortedFiles.map(\.allocatedSize).max() ?? sortedFiles[0].allocatedSize
                let group = DuplicateGroup(
                    sha256: hash,
                    logicalSize: sortedFiles[0].logicalSize,
                    allocatedSize: representativeAllocated,
                    files: sortedFiles
                )
                confirmedGroups.append(group)
                runningWasted += group.wastedBytes
            }
        }

        confirmedGroups.sort {
            if $0.wastedBytes == $1.wastedBytes {
                return $0.logicalSize > $1.logicalSize
            }
            return $0.wastedBytes > $1.wastedBytes
        }

        let limitedGroups = confirmedGroups.count > options.maxGroups
            ? Array(confirmedGroups.prefix(options.maxGroups))
            : confirmedGroups

        let totalWasted = limitedGroups.reduce(Int64(0)) { $0 + $1.wastedBytes }
        let totalDupFiles = limitedGroups.reduce(0) { $0 + max(0, $1.fileCount - 1) }
        let duration = max(0, CFAbsoluteTimeGetCurrent() - startTime)

        onProgress?(
            DuplicateScanProgress(
                stage: "Complete",
                candidatesExamined: totalFullCandidates,
                totalCandidates: totalFullCandidates,
                groupsFound: limitedGroups.count,
                wastedBytesFound: totalWasted
            )
        )

        return DuplicateReport(
            groups: limitedGroups,
            totalDuplicateFiles: totalDupFiles,
            totalWastedBytes: totalWasted,
            minFileSizeBytes: options.minFileSizeBytes,
            skippedHardlinkCount: skippedHardlinks,
            durationSeconds: duration
        )
    }

    private func collectCandidates(
        from node: DiskNode,
        minSize: Int64,
        skipInsidePackages: Bool,
        isRoot: Bool,
        into buckets: inout [Int64: [DiskNode]]
    ) throws {
        try Task.checkCancellation()
        if Self.isInsideTrash(node.url) {
            return
        }
        if !isRoot && skipInsidePackages && node.isPackage {
            return
        }
        if !node.isDirectory {
            // Skip zero-block / dataless cloud placeholder files (0 bytes on disk; opening them
            // can force macOS FileProvider/iCloud to download gigabytes onto the SSD).
            if node.allocatedSize > 0 && node.logicalSize >= minSize {
                buckets[node.logicalSize, default: []].append(node)
            }
            return
        }
        for child in node.children {
            try collectCandidates(
                from: child,
                minSize: minSize,
                skipInsidePackages: skipInsidePackages,
                isRoot: false,
                into: &buckets
            )
        }
    }

    /// Re-verifies that the copy designated to be kept still exists locally as a regular file
    /// (not a symlink) outside Trash and matches the expected SHA-256.
    public static func verifyKeptCopy(_ constraint: DuplicateKeepConstraint) throws -> Bool {
        let keptURL = constraint.keptURL.standardizedFileURL
        let resolvedURL = keptURL.resolvingSymlinksInPath().standardizedFileURL
        guard !isInsideTrash(keptURL), !isInsideTrash(resolvedURL) else {
            return false
        }
        var st = stat()
        guard lstat(keptURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        guard !isCloudPlaceholder(keptURL) else {
            return false
        }
        guard let currentHash = try fullSHA256(url: keptURL) else {
            return false
        }
        return currentHash.lowercased() == constraint.expectedSHA256.lowercased()
    }

    private static func isInsideTrash(_ url: URL) -> Bool {
        for component in url.standardizedFileURL.pathComponents {
            let lower = component.lowercased()
            if lower == ".trash" || lower == ".trashes" {
                return true
            }
        }
        return false
    }

    private static func isCloudPlaceholder(_ url: URL) -> Bool {
        let vals = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return CloudDriveClassifier.isCloudOnlyPlaceholder(values: vals)
    }

    private static func partialSHA256(url: URL, logicalSize: Int64) throws -> String? {
        try Task.checkCancellation()
        if isCloudPlaceholder(url) {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        guard let head = try? handle.read(upToCount: partialChunkSize), !head.isEmpty else {
            return nil
        }
        hasher.update(data: head)

        if logicalSize > Int64(partialChunkSize * 2) {
            try Task.checkCancellation()
            let tailOffset = UInt64(logicalSize - Int64(partialChunkSize))
            if (try? handle.seek(toOffset: tailOffset)) != nil,
               let tail = try? handle.read(upToCount: partialChunkSize)
            {
                hasher.update(data: tail)
            }
        }
        return hexString(from: hasher.finalize())
    }

    private static func fullSHA256(url: URL) throws -> String? {
        if isCloudPlaceholder(url) {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: streamChunkSize)
            } catch {
                return nil
            }
            // Foundation's FileHandle.read(upToCount:) returns `nil` at EOF.
            guard let data = chunk, !data.isEmpty else {
                break
            }
            hasher.update(data: data)
        }
        return hexString(from: hasher.finalize())
    }

    private static func hexString(from digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
