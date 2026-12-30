import CryptoKit
import Darwin
import Foundation

// Call BSD flock(2) directly because Darwin.flock resolves to `struct flock` in Swift.
@_silgen_name("flock")
private func snapshotFlock(_ fd: Int32, _ operation: Int32) -> Int32

private func snapshotFlockRetry(_ fd: Int32, _ operation: Int32) -> Int32 {
    while true {
        let res = snapshotFlock(fd, operation)
        if res == 0 || errno != EINTR {
            return res
        }
    }
}

public enum ScanSnapshotStoreError: Error, LocalizedError, Sendable {
    case lockFailed(Int32)
    case corruptIndex(URL)

    public var errorDescription: String? {
        switch self {
        case .lockFailed(let code):
            return "Failed to acquire snapshot index lock (errno \(code))."
        case .corruptIndex(let url):
            return "Snapshot index at '\(url.path)' is unreadable or corrupted; refusing to overwrite existing snapshot records."
        }
    }
}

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
    public let maxDepth: Int?
    public let excludedCloudDrives: Bool

    public var snapshotKey: String {
        Self.makeSnapshotKey(
            rootPath: rootPath,
            maxDepth: maxDepth,
            excludedCloudDrives: excludedCloudDrives
        )
    }

    public static func makeSnapshotKey(
        rootPath: String,
        maxDepth: Int?,
        excludedCloudDrives: Bool
    ) -> String {
        let depthKey = maxDepth.map(String.init) ?? "full"
        return "\(rootPath)|depth=\(depthKey)|cloud=\(excludedCloudDrives)"
    }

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
        snapshotFileName: String,
        maxDepth: Int? = nil,
        excludedCloudDrives: Bool = false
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
        self.maxDepth = maxDepth
        self.excludedCloudDrives = excludedCloudDrives
    }

    private enum CodingKeys: String, CodingKey {
        case id, rootPath, rootName, capturedAt, totalAllocatedBytes, totalFilesScanned
        case totalDirectoriesScanned, reclaimableBytes, skippedPermissionCount
        case durationSeconds, snapshotFileName, maxDepth, excludedCloudDrives
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.rootPath = try c.decode(String.self, forKey: .rootPath)
        self.rootName = try c.decode(String.self, forKey: .rootName)
        self.capturedAt = try c.decode(Date.self, forKey: .capturedAt)
        self.totalAllocatedBytes = try c.decode(Int64.self, forKey: .totalAllocatedBytes)
        self.totalFilesScanned = try c.decode(Int.self, forKey: .totalFilesScanned)
        self.totalDirectoriesScanned = try c.decode(Int.self, forKey: .totalDirectoriesScanned)
        self.reclaimableBytes = try c.decode(Int64.self, forKey: .reclaimableBytes)
        self.skippedPermissionCount = try c.decode(Int.self, forKey: .skippedPermissionCount)
        self.durationSeconds = try c.decode(TimeInterval.self, forKey: .durationSeconds)
        self.snapshotFileName = try c.decode(String.self, forKey: .snapshotFileName)
        self.maxDepth = try c.decodeIfPresent(Int.self, forKey: .maxDepth)
        self.excludedCloudDrives = try c.decodeIfPresent(Bool.self, forKey: .excludedCloudDrives) ?? false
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

/// Persistent, compressed on-disk snapshot store with cross-process `flock` index locking.
/// Keys snapshots by `(rootPath, maxDepth, excludedCloudDrives)` so Quick Scans never overwrite
/// full scans, and uses atomic overwrites per key with zero deletion APIs.
public final class ScanSnapshotStore: @unchecked Sendable {
    public let directoryURL: URL
    private let indexURL: URL
    private let indexLockURL: URL
    private let lock = NSLock()

    public static func defaultDirectoryURL() -> URL {
        SafetyGuard.defaultAppSupportDirectoryURL().appendingPathComponent("snapshots", isDirectory: true)
    }

    public static func defaultMCPDirectoryURL() -> URL {
        SafetyGuard.defaultAppSupportDirectoryURL().appendingPathComponent("mcp-snapshots", isDirectory: true)
    }

    public init(directoryURL: URL = ScanSnapshotStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.indexURL = self.directoryURL.appendingPathComponent("index.json")
        self.indexLockURL = self.directoryURL.appendingPathComponent(".index.lock")
    }

    public func listMetadata() -> [SnapshotMetadata] {
        lock.lock()
        defer { lock.unlock() }
        return (try? withFileLock(exclusive: false) {
            readIndexLocked().sorted { $0.capturedAt > $1.capturedAt }
        }) ?? []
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
        let key = SnapshotMetadata.makeSnapshotKey(
            rootPath: normalizedPath,
            maxDepth: scanResult.maxDepth,
            excludedCloudDrives: scanResult.excludedCloudDrives
        )
        let fileName = Self.snapshotFileName(forKey: key)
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
            snapshotFileName: fileName,
            maxDepth: scanResult.maxDepth,
            excludedCloudDrives: scanResult.excludedCloudDrives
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

        let encoder = Self.makeEncoder()
        let jsonData = try encoder.encode(payload)
        let compressed = try (jsonData as NSData).compressed(using: .lzfse) as Data

        return try withFileLock(exclusive: true) {
            try compressed.write(to: fileURL, options: [.atomic])
            var index = try readIndexLockedForWrite()
            index.removeAll { $0.snapshotKey == metadata.snapshotKey }
            index.append(metadata)
            index.sort { $0.capturedAt > $1.capturedAt }
            try writeIndexLocked(index)
            return metadata
        }
    }

    public func loadLatest(
        for rootURL: URL,
        maxDepth: Int? = nil,
        excludedCloudDrives: Bool? = nil
    ) throws -> StoredScanSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        let normalizedPath = rootURL.standardizedFileURL.path
        return try withFileLock(exclusive: false) {
            let matching = readIndexLocked()
                .filter { $0.rootPath == normalizedPath }
                .sorted { $0.capturedAt > $1.capturedAt }

            let chosen: SnapshotMetadata?
            if let excludedCloudDrives {
                chosen = matching.first {
                    $0.maxDepth == maxDepth && $0.excludedCloudDrives == excludedCloudDrives
                }
            } else if let maxDepth {
                chosen = matching.first { $0.maxDepth == maxDepth }
            } else {
                // Default: prefer newest full-depth snapshot; fall back to newest snapshot of any depth.
                chosen = matching.first { $0.maxDepth == nil } ?? matching.first
            }

            guard let meta = chosen else {
                return nil
            }
            return try loadSnapshotFileLocked(metadata: meta)
        }
    }

    public func load(metadata: SnapshotMetadata) throws -> StoredScanSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        return try withFileLock(exclusive: false) {
            try loadSnapshotFileLocked(metadata: metadata)
        }
    }

    public func loadMostRecent() throws -> StoredScanSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        return try withFileLock(exclusive: false) {
            guard let meta = readIndexLocked().sorted(by: { $0.capturedAt > $1.capturedAt }).first else {
                return nil
            }
            return try loadSnapshotFileLocked(metadata: meta)
        }
    }

    private func loadSnapshotFileLocked(metadata: SnapshotMetadata) throws -> StoredScanSnapshot? {
        let fileURL = directoryURL.appendingPathComponent(metadata.snapshotFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let compressed = try Data(contentsOf: fileURL)
        let jsonData = try (compressed as NSData).decompressed(using: .lzfse) as Data
        let decoder = Self.makeDecoder()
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

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(fmt.string(from: date))
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let raw = try container.decode(String.self)
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = frac.date(from: raw) {
                return date
            }
            let basic = ISO8601DateFormatter()
            basic.formatOptions = [.withInternetDateTime]
            if let date = basic.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date string: \(raw)"
            )
        }
        return decoder
    }

    private func readIndexLocked() -> [SnapshotMetadata] {
        (try? readIndexLockedForWrite()) ?? []
    }

    private func readIndexLockedForWrite() throws -> [SnapshotMetadata] {
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            return []
        }
        let data = try Data(contentsOf: indexURL)
        if data.trimmingWhitespaceIsEmpty {
            return []
        }
        let decoder = Self.makeDecoder()
        if let decoded = try? decoder.decode([SnapshotMetadata].self, from: data) {
            return decoded
        }
        // Attempt resilient per-entry decode before failing hard.
        if let rawArray = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            var recovered: [SnapshotMetadata] = []
            for element in rawArray {
                if let itemData = try? JSONSerialization.data(withJSONObject: element),
                   let meta = try? decoder.decode(SnapshotMetadata.self, from: itemData)
                {
                    recovered.append(meta)
                }
            }
            if !recovered.isEmpty || rawArray.isEmpty {
                return recovered
            }
        }
        throw ScanSnapshotStoreError.corruptIndex(indexURL)
    }

    private func writeIndexLocked(_ entries: [SnapshotMetadata]) throws {
        let encoder = Self.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        try data.write(to: indexURL, options: [.atomic])
    }

    private func withFileLock<T>(exclusive: Bool, _ body: () throws -> T) throws -> T {
        if !exclusive && !FileManager.default.fileExists(atPath: directoryURL.path) {
            return try body()
        }
        let fd = Darwin.open(indexLockURL.path, O_CREAT | O_RDWR, 0o600)
        if fd < 0 {
            if exclusive {
                throw ScanSnapshotStoreError.lockFailed(errno)
            }
            return try body()
        }
        defer {
            _ = snapshotFlockRetry(fd, LOCK_UN)
            Darwin.close(fd)
        }
        if snapshotFlockRetry(fd, exclusive ? LOCK_EX : LOCK_SH) != 0 {
            if exclusive {
                throw ScanSnapshotStoreError.lockFailed(errno)
            }
        }
        return try body()
    }

    private static func snapshotFileName(forKey key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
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

private extension Data {
    var trimmingWhitespaceIsEmpty: Bool {
        for byte in self {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                continue
            default:
                return false
            }
        }
        return true
    }
}
