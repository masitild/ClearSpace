import Darwin
import Foundation

public struct ScanOptions: Sendable, Equatable, Codable {
    /// When true, skips known cloud-sync directories (iCloud, Google Drive, OneDrive, Dropbox, etc.)
    /// and un-downloaded iCloud placeholder files during scans.
    public var excludeCloudDrives: Bool

    /// Optional maximum depth for building the interactive folder tree.
    /// When set (e.g., `3`), folders at `maxDepth` have their total size and file count
    /// summed rapidly via POSIX traversal without materializing deeper child nodes.
    /// `nil` performs a full deep scan.
    public var maxDepth: Int?

    /// Additional absolute paths to skip during scanning.
    public var customExcludedPaths: [String]

    public init(
        excludeCloudDrives: Bool = true,
        maxDepth: Int? = nil,
        customExcludedPaths: [String] = []
    ) {
        self.excludeCloudDrives = excludeCloudDrives
        self.maxDepth = maxDepth.map { max(1, $0) }
        self.customExcludedPaths = customExcludedPaths
    }

    public static func quickScan(maxDepth: Int = 3, excludeCloudDrives: Bool = true) -> ScanOptions {
        ScanOptions(excludeCloudDrives: excludeCloudDrives, maxDepth: maxDepth)
    }
}

public enum CloudDriveClassifier {
    private static let cloudFolderNames: Set<String> = [
        "dropbox",
        "onedrive",
        "google drive",
        "box",
        "box sync",
        "pcloud drive",
        "mega",
        "nextcloud",
        "owncloud",
        "creative cloud files",
        "protondrive",
        "synologydrive",
        "icloud drive",
    ]

    public static func isCloudDriveDirectory(url: URL) -> Bool {
        isCloudDrivePath(url.standardizedFileURL.path, lastComponent: url.lastPathComponent)
    }

    public static func isCloudDrivePath(_ standardizedPath: String, lastComponent: String? = nil) -> Bool {
        let pathLower = standardizedPath.lowercased()
        if pathLower.hasSuffix("/library/cloudstorage")
            || pathLower.contains("/library/cloudstorage/")
            || pathLower.hasSuffix("/library/mobile documents")
            || pathLower.contains("/library/mobile documents/")
        {
            return true
        }
        let nameLower = (lastComponent ?? (standardizedPath as NSString).lastPathComponent).lowercased()
        if cloudFolderNames.contains(nameLower) || nameLower.hasPrefix("onedrive - ") {
            return true
        }
        return false
    }

    public static func isCloudOnlyPlaceholder(values: URLResourceValues?) -> Bool {
        guard let values else { return false }
        return (values.isUbiquitousItem ?? false)
            && values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// Returns the first cloud-sync directory or un-downloaded cloud placeholder at or inside `url`,
    /// without following symlinks into external folders. Used before Trash confirmation so skipped
    /// cloud items are never silently trashed with a parent folder.
    public static func firstCloudItem(in url: URL) -> URL? {
        let standardized = url.standardizedFileURL
        if isCloudDriveDirectory(url: standardized) {
            return standardized
        }
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        if isCloudOnlyPlaceholder(values: try? standardized.resourceValues(forKeys: keys)) {
            return standardized
        }

        var st = stat()
        guard lstat(standardized.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let enumerator = FileManager.default.enumerator(
            at: standardized,
            includingPropertiesForKeys: Array(keys),
            options: []
        )
        while let child = enumerator?.nextObject() as? URL {
            let vals = try? child.resourceValues(forKeys: keys)
            if vals?.isSymbolicLink == true {
                enumerator?.skipDescendants()
                continue
            }
            if vals?.isDirectory == true && isCloudDriveDirectory(url: child) {
                return child
            }
            if isCloudOnlyPlaceholder(values: vals) {
                return child
            }
        }
        return nil
    }
}
