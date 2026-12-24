import Foundation

public struct CleanupHotspot: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let sfSymbol: String
    public let url: URL
    public let category: JunkCategory

    public init(
        id: String,
        title: String,
        subtitle: String,
        sfSymbol: String,
        url: URL,
        category: JunkCategory
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.url = url
        self.category = category
    }
}

/// Curated macOS directories where large unneeded/reclaimable files typically live.
/// Informed by open-source macOS cleanup tools (`mac-cleanup-py`, `Mole`).
public enum HotspotCatalog {
    public static func defaultHotspots(homeDirectory: String = NSHomeDirectory()) -> [CleanupHotspot] {
        let home = URL(fileURLWithPath: homeDirectory)
        return [
            CleanupHotspot(
                id: "downloads",
                title: "Downloads",
                subtitle: "Old installers (.dmg, .pkg), archives, and large media",
                sfSymbol: "arrow.down.circle.fill",
                url: home.appendingPathComponent("Downloads"),
                category: .installersAndDiskImages
            ),
            CleanupHotspot(
                id: "user_caches",
                title: "App & System Caches",
                subtitle: "Regenerable app, browser, Homebrew, and pip caches",
                sfSymbol: "arrow.triangle.2.circlepath.circle.fill",
                url: home.appendingPathComponent("Library/Caches"),
                category: .appCaches
            ),
            CleanupHotspot(
                id: "xcode_derived",
                title: "Xcode DerivedData",
                subtitle: "Regenerable Xcode build intermediates",
                sfSymbol: "hammer.fill",
                url: home.appendingPathComponent("Library/Developer/Xcode/DerivedData"),
                category: .developerArtifacts
            ),
            CleanupHotspot(
                id: "xcode_archives",
                title: "Xcode Archives",
                subtitle: "Old exported app build archives",
                sfSymbol: "archivebox.fill",
                url: home.appendingPathComponent("Library/Developer/Xcode/Archives"),
                category: .developerArtifacts
            ),
            CleanupHotspot(
                id: "sim_caches",
                title: "Simulator Caches",
                subtitle: "iOS/watchOS simulator caches",
                sfSymbol: "iphone",
                url: home.appendingPathComponent("Library/Developer/CoreSimulator/Caches"),
                category: .developerArtifacts
            ),
            CleanupHotspot(
                id: "dot_cache",
                title: "CLI & Tool Caches",
                subtitle: "Developer CLI caches (~/.cache)",
                sfSymbol: "terminal.fill",
                url: home.appendingPathComponent(".cache"),
                category: .appCaches
            ),
            CleanupHotspot(
                id: "npm_cache",
                title: "npm Download Cache",
                subtitle: "Cached JavaScript tarballs (~/.npm/_cacache)",
                sfSymbol: "shippingbox.fill",
                url: home.appendingPathComponent(".npm/_cacache"),
                category: .appCaches
            ),
            CleanupHotspot(
                id: "user_logs",
                title: "Application Logs",
                subtitle: "Diagnostic and app log files",
                sfSymbol: "doc.text.magnifyingglass",
                url: home.appendingPathComponent("Library/Logs"),
                category: .logsAndDiagnostics
            ),
            CleanupHotspot(
                id: "crash_reports",
                title: "Crash Reports",
                subtitle: "Old crash and hang diagnostics",
                sfSymbol: "exclamationmark.triangle.fill",
                url: home.appendingPathComponent("Library/Application Support/CrashReporter"),
                category: .logsAndDiagnostics
            ),
            CleanupHotspot(
                id: "trash",
                title: "Trash",
                subtitle: "Items already moved to Trash",
                sfSymbol: "trash.fill",
                url: home.appendingPathComponent(".Trash"),
                category: .trash
            ),
            CleanupHotspot(
                id: "ios_backups",
                title: "iOS Device Backups",
                subtitle: "Local Finder iPhone/iPad backups",
                sfSymbol: "iphone.and.arrow.forward",
                url: home.appendingPathComponent("Library/Application Support/MobileSync/Backup"),
                category: .installersAndDiskImages
            ),
        ]
    }

    public static func existingHotspots(homeDirectory: String = NSHomeDirectory()) -> [CleanupHotspot] {
        let fm = FileManager.default
        return defaultHotspots(homeDirectory: homeDirectory).filter { hotspot in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: hotspot.url.path, isDirectory: &isDir) && isDir.boolValue
        }
    }
}

public enum FolderAccessStatus: String, Sendable, Equatable {
    case accessible = "Accessible"
    case restricted = "Permission Needed"
    case notPresent = "Not Present"
}

public struct FolderAccessItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let sfSymbol: String
    public let url: URL
    public let isOptionalFullDiskAccess: Bool
    public let status: FolderAccessStatus

    public init(
        id: String,
        title: String,
        subtitle: String,
        sfSymbol: String,
        url: URL,
        isOptionalFullDiskAccess: Bool,
        status: FolderAccessStatus
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.url = url
        self.isOptionalFullDiskAccess = isOptionalFullDiskAccess
        self.status = status
    }
}

/// Strictly read-only preflight checker that tests folder readability up front
/// so macOS TCC permission dialogs can be approved before a long scan begins.
public enum AccessPrecheck {
    public static func checkAccess(for url: URL) -> FolderAccessStatus {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return .notPresent
        }
        do {
            _ = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
            return .accessible
        } catch {
            return .restricted
        }
    }

    public static func inspectStandardLocations(homeDirectory: String = NSHomeDirectory()) -> [FolderAccessItem] {
        let home = URL(fileURLWithPath: homeDirectory)
        let specs: [(id: String, title: String, subtitle: String, sfSymbol: String, url: URL, optionalFDA: Bool)] = [
            ("downloads", "Downloads", "Installers, archives, and media", "arrow.down.circle.fill", home.appendingPathComponent("Downloads"), false),
            ("documents", "Documents", "Projects and personal files", "doc.fill", home.appendingPathComponent("Documents"), false),
            ("desktop", "Desktop", "Desktop files and screenshots", "menubar.dock.rectangle", home.appendingPathComponent("Desktop"), false),
            ("library", "Library & Caches", "App caches, logs, and dev builds", "books.vertical.fill", home.appendingPathComponent("Library"), false),
            ("trash", "Trash", "Requires Full Disk Access on some macOS versions", "trash.fill", home.appendingPathComponent(".Trash"), true),
            ("applications", "Applications", "Installed macOS applications", "app.badge.fill", URL(fileURLWithPath: "/Applications"), false),
            ("mail", "Mail (Optional)", "Only needed if inspecting email attachments", "envelope.fill", home.appendingPathComponent("Library/Mail"), true),
        ]

        return specs.map { spec in
            FolderAccessItem(
                id: spec.id,
                title: spec.title,
                subtitle: spec.subtitle,
                sfSymbol: spec.sfSymbol,
                url: spec.url,
                isOptionalFullDiskAccess: spec.optionalFDA,
                status: checkAccess(for: spec.url)
            )
        }
    }
}
