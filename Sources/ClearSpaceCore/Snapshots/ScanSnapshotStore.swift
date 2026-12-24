import CryptoKit
import Foundation

public struct SnapshotMetadata: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let rootPath: String
    public let rootName: String
    public let capturedAt: Date
    public let totalAllocatedBytes: Int64
    public let totalFilesScanned: Int
    public let totalDirectoriesScanned: Int
    public let reclaimableBytes: Int64
    public let skippedPermissionCount: Int
    public let durationSeconds: TimeInterval
    public let snapshotFileName: String

    public init(
        id: UUID = UUID(),
        rootPath: String,
        rootName: String,
        capturedAt: Date = Date(),
        totalAllocatedBytes: Int64,
        totalFilesScanned: Int,
        totalDirectoriesScanned: Int,
        reclaimableBytes: Int64,
        skippedPermissionCount: Int,
        durationSeconds: TimeInterval,
        snapshotFileName: String
    ) {
        self.id = id
        self.rootPath = rootPath
        self.rootName = rootName
        self.capturedAt = capturedAt
        self.totalAllocatedBytes = totalAllocatedBytes
        self.totalFilesScanned = totalFilesScanned
        self.totalDirectoriesScanned = totalDirectoriesScanned
        self.reclaimableBytes = reclaimableBytes
        self.skippedPermissionCount = skippedPermissionCount
        self.durationSeconds = durationSeconds
        self.snapshotFileName = snapshotFileName
    }
}

public struct StoredScanSnapshot: Sendable {
    public let metadata: SnapshotMetadata
    public let scanResult: ScanResult

    public init(metadata: SnapshotMetadata, scanResult: ScanResult) {
        self.metadata = metadata
        self.scanResult = scanResult
    }
}

/// Persistent, compressed on-disk snapshot store shared between ClearSpaceApp and ClearSpaceMCP.
/// Uses atomic overwrites per root path (`<sha256_prefix>.csnap.lzfse`) and zero deletion APIs.
public final class ScanSnapshotStore: @unchecked Sendable {
    public let directoryURL: URL
    private let indexURL: URL
    private let lock = NSLock()

    public static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ClearSpace/snapshots", isDirectory: true)
    }

    public init(directoryURL: URL = ScanSnapshotStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.indexURL = self.directoryURL.appendingPathComponent("index.json")
    }

    public func listMetadata() -> [SnapshotMetadata] {
        lock.lock()
        defer { lock.unlock() }
        return readIndexLocked().sorted { $0.capturedAt > $1.capturedAt }
    }

    @discardableResult
    public func save(scanResult: ScanResult, capturedAt: Date = Date()) throws -> SnapshotMetadata {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }

        let normalizedPath = scanResult.rootNode.url.standardizedFileURL.path
        let fileName = Self.snapshotFileName(for: normalizedPath)
        let fileURL = directoryURL.appendingPathComponent(fileName)

        let metadata = SnapshotMetadata(
            rootPath: normalizedPath,
            rootName: scanResult.rootNode.name.isEmpty ? normalizedPath : scanResult.rootNode.name,
            capturedAt: capturedAt,
            totalAllocatedBytes: scanResult.rootNode.allocatedSize,
            totalFilesScanned: scanResult.totalFilesScanned,
            totalDirectoriesScanned: scanResult.totalDirectoriesScanned,
            reclaimableBytes: scanResult.rootNode.reclaimableSize,
            skippedPermissionCount: scanResult.skippedPermissionCount,
            durationSeconds: scanResult.durationSeconds,
            snapshotFileName: fileName
        )

        let payload = CodableScanSnapshot(
            metadata: metadata,
            rootNode: CodableDiskNode(from: scanResult.rootNode),
            totalFilesScanned: scanResult.totalFilesScanned,
            totalDirectoriesScanned: scanResult.totalDirectoriesScanned,
            skippedPermissionCount: scanResult.skippedPermissionCount,
            inaccessiblePaths: scanResult.inaccessiblePaths.map(\.path),
            excludedCloudDriveCount: scanResult.excludedCloudDriveCount,
            excludedCloudDrivePaths: scanResult.excludedCloudDrivePaths.map(\.path),
            maxDepth: scanResult.maxDepth,
            excludedCloudDrives: scanResult.excludedCloudDrives,
            durationSeconds: scanResult.durationSeconds
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(payload)
        let compressed = try (jsonData as NSData).compressed(using: .lzfse) as Data
        try compressed.write(to: fileURL, options: [.atomic])

        var index = readIndexLocked()
        index.removeAll { $0.rootPath == normalizedPath }
        index.append(metadata)
        index.sort { $0.capturedAt > $1.capturedAt }
        try writeIndexLocked(index)

        return metadata
    }

    public func loadLatest(for rootURL: URL) throws -> StoredScanSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        let normalizedPath = rootURL.standardizedFileURL.path
        let index = readIndexLocked()
        guard let meta = index.first(where: { $0.rootPath == normalizedPath }) else {
            return nil
        }
        return try loadSnapshotFileLocked(metadata: meta)
    }

    public func loadMostRecent() throws -> StoredScanSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        guard let meta = readIndexLocked().sorted(by: { $0.capturedAt > $1.capturedAt }).first else {
            return nil
        }
        return try loadSnapshotFileLocked(metadata: meta)
    }

    private func loadSnapshotFileLocked(metadata: SnapshotMetadata) throws -> StoredScanSnapshot? {
        let fileURL = directoryURL.appendingPathComponent(metadata.snapshotFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let compressed = try Data(contentsOf: fileURL)
        let jsonData = try (compressed as NSData).decompressed(using: .lzfse) as Data
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(CodableScanSnapshot.self, from: jsonData)
        let scanResult = ScanResult(
            rootNode: payload.rootNode.toDiskNode(),
            totalFilesScanned: payload.totalFilesScanned,
            totalDirectoriesScanned: payload.totalDirectoriesScanned,
            skippedPermissionCount: payload.skippedPermissionCount,
            inaccessiblePaths: payload.inaccessiblePaths.map { URL(fileURLWithPath: $0) },
            excludedCloudDriveCount: payload.excludedCloudDriveCount ?? 0,
            excludedCloudDrivePaths: (payload.excludedCloudDrivePaths ?? []).map { URL(fileURLWithPath: $0) },
            maxDepth: payload.maxDepth,
            excludedCloudDrives: payload.excludedCloudDrives ?? false,
            durationSeconds: payload.durationSeconds
        )
        return StoredScanSnapshot(metadata: payload.metadata, scanResult: scanResult)
    }

    private func readIndexLocked() -> [SnapshotMetadata] {
        guard FileManager.default.fileExists(atPath: indexURL.path),
              let data = try? Data(contentsOf: indexURL)
        else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SnapshotMetadata].self, from: data)) ?? []
    }

    private func writeIndexLocked(_ entries: [SnapshotMetadata]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        try data.write(to: indexURL, options: [.atomic])
    }

    private static func snapshotFileName(for normalizedPath: String) -> String {
        let digest = SHA256.hash(data: Data(normalizedPath.utf8))
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(prefix).csnap.lzfse"
    }
}

private struct CodableScanSnapshot: Codable {
    let metadata: SnapshotMetadata
    let rootNode: CodableDiskNode
    let totalFilesScanned: Int
    let totalDirectoriesScanned: Int
    let skippedPermissionCount: Int
    let inaccessiblePaths: [String]
    let excludedCloudDriveCount: Int?
    let excludedCloudDrivePaths: [String]?
    let maxDepth: Int?
    let excludedCloudDrives: Bool?
    let durationSeconds: TimeInterval
}

private struct CodableDiskNode: Codable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isPackage: Bool
    let allocatedSize: Int64
    let logicalSize: Int64
    let fileCount: Int
    let modificationDate: Date?
    let fileExtension: String
    let category: FileCategory
    let junkClassification: JunkClassification?
    let reclaimableSize: Int64
    let isShallowSummary: Bool?
    let children: [CodableDiskNode]

    init(from node: DiskNode) {
        self.name = node.name
        self.path = node.url.path
        self.isDirectory = node.isDirectory
        self.isPackage = node.isPackage
        self.allocatedSize = node.allocatedSize
        self.logicalSize = node.logicalSize
        self.fileCount = node.fileCount
        self.modificationDate = node.modificationDate
        self.fileExtension = node.fileExtension
        self.category = node.category
        self.junkClassification = node.junkClassification
        self.reclaimableSize = node.reclaimableSize
        self.isShallowSummary = node.isShallowSummary
        self.children = node.children.map(CodableDiskNode.init(from:))
    }

    func toDiskNode() -> DiskNode {
        DiskNode(
            name: name,
            url: URL(fileURLWithPath: path),
            isDirectory: isDirectory,
            isPackage: isPackage,
            allocatedSize: allocatedSize,
            logicalSize: logicalSize,
            fileCount: fileCount,
            modificationDate: modificationDate,
            fileExtension: fileExtension,
            category: category,
            junkClassification: junkClassification,
            reclaimableSize: reclaimableSize,
            isShallowSummary: isShallowSummary ?? false,
            children: children.map { $0.toDiskNode() }
        )
    }
}
