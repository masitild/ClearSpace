import Foundation

public enum JunkCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case appCaches
    case developerArtifacts
    case logsAndDiagnostics
    case installersAndDiskImages
    case trash
    case tempAndMetadata

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appCaches: return "App & System Caches"
        case .developerArtifacts: return "Developer & Build Caches"
        case .logsAndDiagnostics: return "Logs & Crash Reports"
        case .installersAndDiskImages: return "Installers & Disk Images"
        case .trash: return "Trash"
        case .tempAndMetadata: return "Temp & Metadata Clutter"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .appCaches: return "arrow.triangle.2.circlepath.circle.fill"
        case .developerArtifacts: return "hammer.fill"
        case .logsAndDiagnostics: return "doc.text.magnifyingglass"
        case .installersAndDiskImages: return "opticaldiscdrive.fill"
        case .trash: return "trash.fill"
        case .tempAndMetadata: return "sparkles"
        }
    }

    public var hexColor: String {
        switch self {
        case .appCaches: return "#FF9F0A"
        case .developerArtifacts: return "#5E5CE6"
        case .logsAndDiagnostics: return "#8E8E93"
        case .installersAndDiskImages: return "#FF6B35"
        case .trash: return "#FF375F"
        case .tempAndMetadata: return "#30B0C7"
        }
    }
}

public enum ReclaimSafety: String, Codable, Sendable {
    case highConfidenceSafe = "Safe Cache"
    case reviewRecommended = "Review Recommended"
}

public struct JunkClassification: Hashable, Codable, Sendable {
    public let category: JunkCategory
    public let safety: ReclaimSafety
    public let reason: String

    public init(category: JunkCategory, safety: ReclaimSafety, reason: String) {
        self.category = category
        self.safety = safety
        self.reason = reason
    }
}

/// Safe, read-only macOS junk and reclaimable file classifier inspired by
/// open-source cleanup utilities (`mac-cleanup-py`, `Mole`).
/// Never marks core macOS system binaries or normal user documents as junk.
public struct JunkClassifier {
    private static let protectedPrefixes = [
        "/system/",
        "/usr/",
        "/bin/",
        "/sbin/",
    ]
    private static let logExtensions: Set<String> = ["log", "crash", "diag", "ips"]
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
    private static let metadataNames: Set<String> = [".ds_store", "thumbs.db", "desktop.ini"]
    private static let tempExtensions: Set<String> = [
        "tmp", "temp", "bak", "part", "crdownload", "download", "swp", "old",
    ]
    private static let devCacheDirNames: Set<String> = [
        "deriveddata", "__pycache__", ".pytest_cache", ".mypy_cache",
    ]

    public static func classify(
        url: URL,
        isDirectory: Bool,
        sizeBytes: Int64
    ) -> JunkClassification? {
        let normalizedPath = (url.path as NSString).standardizingPath
        let pathLower = normalizedPath.lowercased()
        let components = normalizedPath.split(separator: "/").map { String($0).lowercased() }
        let fileName = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()

        // Never classify core OS paths or .app bundles as junk.
        for prefix in protectedPrefixes where pathLower.hasPrefix(prefix) {
            return nil
        }
        if ext == "app" && isDirectory {
            return nil
        }

        // 1. Trash items
        if components.contains(".trash") && fileName != ".trash" {
            return JunkClassification(
                category: .trash,
                safety: .reviewRecommended,
                reason: "Item sitting in Trash waiting to be emptied"
            )
        }

        // 2. Developer & build artifacts (whole directory or nested cache)
        if isDirectory {
            if fileName == "node_modules" {
                return JunkClassification(
                    category: .developerArtifacts,
                    safety: .reviewRecommended,
                    reason: "Reinstallable Node.js package dependencies (node_modules)"
                )
            }
            if devCacheDirNames.contains(fileName) {
                return JunkClassification(
                    category: .developerArtifacts,
                    safety: .highConfidenceSafe,
                    reason: "Regenerable developer build or bytecode cache (\(url.lastPathComponent))"
                )
            }
            if pathLower.hasSuffix("/.gradle/caches") {
                return JunkClassification(
                    category: .developerArtifacts,
                    safety: .highConfidenceSafe,
                    reason: "Regenerable Gradle dependency cache"
                )
            }
            if pathLower.hasSuffix("/.npm/_cacache") {
                return JunkClassification(
                    category: .appCaches,
                    safety: .highConfidenceSafe,
                    reason: "Regenerable npm download cache"
                )
            }
            if pathLower.hasSuffix("/library/developer/xcode/deriveddata")
                || pathLower.hasSuffix("/library/developer/coresimulator/caches")
            {
                return JunkClassification(
                    category: .developerArtifacts,
                    safety: .highConfidenceSafe,
                    reason: "Regenerable Xcode or Simulator build cache"
                )
            }
            if pathLower.hasSuffix("/library/developer/xcode/ios devicesupport") {
                return JunkClassification(
                    category: .developerArtifacts,
                    safety: .reviewRecommended,
                    reason: "Cached iOS device debugging symbols (re-downloaded if needed)"
                )
            }
        }

        if pathLower.contains("/library/developer/xcode/deriveddata/")
            || pathLower.contains("/library/developer/coresimulator/caches/")
        {
            return JunkClassification(
                category: .developerArtifacts,
                safety: .highConfidenceSafe,
                reason: "Regenerable Xcode or Simulator build cache"
            )
        }
        if pathLower.contains("/library/developer/xcode/ios devicesupport/") {
            return JunkClassification(
                category: .developerArtifacts,
                safety: .reviewRecommended,
                reason: "Cached iOS device debugging symbols (re-downloaded if needed)"
            )
        }
        if pathLower.contains("/.gradle/caches/") {
            return JunkClassification(
                category: .developerArtifacts,
                safety: .highConfidenceSafe,
                reason: "Regenerable Gradle dependency cache"
            )
        }

        // 3. App & system caches
        if pathLower.contains("/library/caches/") && !isDirectory {
            return JunkClassification(
                category: .appCaches,
                safety: .highConfidenceSafe,
                reason: "Regenerable application cache data"
            )
        }
        if isDirectory && (pathLower.hasSuffix("/caches/homebrew") || pathLower.hasSuffix("/caches/pip") || pathLower.hasSuffix("/.cache")) {
            return JunkClassification(
                category: .appCaches,
                safety: .highConfidenceSafe,
                reason: "Regenerable package manager or CLI cache"
            )
        }
        if !isDirectory && (
            pathLower.contains("/containers/") && pathLower.contains("/data/library/caches/")
                || pathLower.contains("/.cache/")
                || pathLower.contains("/caches/homebrew/")
                || pathLower.contains("/caches/pip/")
                || pathLower.contains("/.npm/_cacache/")
        ) {
            return JunkClassification(
                category: .appCaches,
                safety: .highConfidenceSafe,
                reason: "Regenerable cache data"
            )
        }

        // 4. Logs & crash reports
        if !isDirectory && (
            pathLower.contains("/library/logs/")
                || pathLower.contains("/crashreporter/")
                || pathLower.contains("/diagnosticreports/")
                || logExtensions.contains(ext)
        ) {
            return JunkClassification(
                category: .logsAndDiagnostics,
                safety: .highConfidenceSafe,
                reason: "Application log or diagnostic crash report"
            )
        }

        // 5. Installers & disk images
        if !isDirectory && installerExtensions.contains(ext) {
            return JunkClassification(
                category: .installersAndDiskImages,
                safety: .reviewRecommended,
                reason: "Installer package or disk image (often unused after installation)"
            )
        }

        // 6. Temp files & OS metadata clutter
        if !isDirectory && (
            metadataNames.contains(fileName)
                || fileName.hasPrefix("._")
                || tempExtensions.contains(ext)
        ) {
            return JunkClassification(
                category: .tempAndMetadata,
                safety: .highConfidenceSafe,
                reason: "Temporary file or OS metadata clutter"
            )
        }

        return nil
    }
}
