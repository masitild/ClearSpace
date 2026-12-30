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
    private static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "kext", "plugin", "appex", "xpc",
        "xcodeproj", "xcworkspace", "playground", "photoslibrary",
        "musiclibrary", "tvlibrary", "fcpbundle", "vmwarevm", "parallels",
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

    private static let reverseDNSContainerParents: Set<String> = [
        "caches", "logs", "containers", "crashreporter", "diagnosticreports",
    ]
    private static let reverseDNSSuffixExtensions: Set<String> = [
        "app", "appex", "plugin", "bundle", "framework", "xpc",
    ]

    private static func isInsideOrIsPackage(components: [String], isDirectory: Bool) -> Bool {
        let ancestorCount = isDirectory ? components.count : max(0, components.count - 1)
        for index in 0..<ancestorCount {
            let component = components[index]
            if let dot = component.lastIndex(of: ".") {
                let ext = String(component[component.index(after: dot)...])
                if packageExtensions.contains(ext) {
                    // Cache/log/container folders are frequently named after reverse-DNS bundle IDs
                    // (e.g. `com.vendor.app`, `com.vendor.widget.appex`). Real bundles contain `Contents/` or `Versions/`.
                    if reverseDNSSuffixExtensions.contains(ext), index > 0 {
                        let parent = components[index - 1]
                        let next = (index + 1 < components.count) ? components[index + 1] : ""
                        if reverseDNSContainerParents.contains(parent) && next != "contents" && next != "versions" {
                            continue
                        }
                    }
                    return true
                }
            }
        }
        return false
    }

    private static func isKnownLogPath(_ pathLower: String) -> Bool {
        pathLower.contains("/library/logs/")
            || pathLower.contains("/crashreporter/")
            || pathLower.contains("/diagnosticreports/")
            || pathLower.contains("/var/log/")
            || pathLower.contains("/private/var/log/")
    }

    private static func isKnownCachePath(_ pathLower: String) -> Bool {
        pathLower.contains("/library/caches/")
            || pathLower.contains("/data/library/caches/")
            || pathLower.contains("/.cache/")
            || pathLower.contains("/caches/homebrew/")
            || pathLower.contains("/caches/pip/")
            || pathLower.contains("/.npm/_cacache/")
            || pathLower.contains("/library/developer/xcode/deriveddata/")
            || pathLower.contains("/library/developer/coresimulator/caches/")
            || pathLower.contains("/.gradle/caches/")
    }

    public static func classify(
        url: URL,
        isDirectory: Bool,
        sizeBytes: Int64,
        insidePackage: Bool = false
    ) -> JunkClassification? {
        if insidePackage {
            return nil
        }

        let normalizedPath = (url.path as NSString).standardizingPath
        let pathLower = normalizedPath.lowercased()
        let components = normalizedPath.split(separator: "/").map { String($0).lowercased() }
        let fileName = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()

        // Never classify core OS paths as junk.
        for prefix in protectedPrefixes where pathLower.hasPrefix(prefix) {
            return nil
        }

        // 1. Trash items (checked before package exclusion so trashed .app bundles are classified under .trash).
        if components.contains(".trash") && fileName != ".trash" {
            return JunkClassification(
                category: .trash,
                safety: .reviewRecommended,
                reason: "Item sitting in Trash waiting to be emptied"
            )
        }

        // Never classify macOS bundles or files inside bundles as junk.
        if isInsideOrIsPackage(components: components, isDirectory: isDirectory) {
            return nil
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
        if pathLower.contains("/node_modules/") {
            return JunkClassification(
                category: .developerArtifacts,
                safety: .reviewRecommended,
                reason: "Reinstallable Node.js package dependency (inside node_modules)"
            )
        }
        if pathLower.contains("/__pycache__/")
            || pathLower.contains("/.pytest_cache/")
            || pathLower.contains("/.mypy_cache/")
        {
            return JunkClassification(
                category: .developerArtifacts,
                safety: .highConfidenceSafe,
                reason: "Regenerable Python bytecode or tool cache"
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
        if !isDirectory {
            if isKnownLogPath(pathLower) {
                return JunkClassification(
                    category: .logsAndDiagnostics,
                    safety: .highConfidenceSafe,
                    reason: "Application log or diagnostic crash report"
                )
            }
            if logExtensions.contains(ext) {
                return JunkClassification(
                    category: .logsAndDiagnostics,
                    safety: .reviewRecommended,
                    reason: "Log or diagnostic file outside standard system log folders — verify before removing"
                )
            }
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
        if !isDirectory {
            if metadataNames.contains(fileName) || fileName.hasPrefix("._") {
                return JunkClassification(
                    category: .tempAndMetadata,
                    safety: .highConfidenceSafe,
                    reason: "OS metadata clutter"
                )
            }
            if tempExtensions.contains(ext) {
                if isKnownCachePath(pathLower) {
                    return JunkClassification(
                        category: .tempAndMetadata,
                        safety: .highConfidenceSafe,
                        reason: "Temporary file inside cache folder"
                    )
                }
                return JunkClassification(
                    category: .tempAndMetadata,
                    safety: .reviewRecommended,
                    reason: "Backup or temporary file outside cache folders — verify before removing"
                )
            }
        }

        return nil
    }
}
