import Foundation
import UniformTypeIdentifiers

public enum FileCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case applications
    case videos
    case images
    case audio
    case documents
    case archives
    case codeAndDev
    case installers
    case cachesAndLogs
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .applications: return "Applications"
        case .videos: return "Videos"
        case .images: return "Images"
        case .audio: return "Audio"
        case .documents: return "Documents"
        case .archives: return "Archives"
        case .codeAndDev: return "Code & Dev"
        case .installers: return "Installers"
        case .cachesAndLogs: return "Caches & Logs"
        case .other: return "Other"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .applications: return "app.badge.fill"
        case .videos: return "film.fill"
        case .images: return "photo.fill"
        case .audio: return "waveform"
        case .documents: return "doc.text.fill"
        case .archives: return "archivebox.fill"
        case .codeAndDev: return "chevron.left.forwardslash.chevron.right"
        case .installers: return "shippingbox.fill"
        case .cachesAndLogs: return "internaldrive.fill"
        case .other: return "doc.fill"
        }
    }

    public var hexColor: String {
        switch self {
        case .applications: return "#5E5CE6"
        case .videos: return "#FF375F"
        case .images: return "#FF9F0A"
        case .audio: return "#BF5AF2"
        case .documents: return "#0A84FF"
        case .archives: return "#30B0C7"
        case .codeAndDev: return "#32D74B"
        case .installers: return "#FF6B35"
        case .cachesAndLogs: return "#8E8E93"
        case .other: return "#636366"
        }
    }

    private static let installerExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "iso", "xip", "cdr",
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst",
    ]
    private static let cacheLogExtensions: Set<String> = [
        "log", "crash", "diag", "ips", "cache", "tmp", "temp", "bak", "swp", "part", "crdownload", "download",
    ]
    private static let codeExtensions: Set<String> = [
        "swift", "py", "js", "ts", "jsx", "tsx", "go", "rs", "c", "cpp", "h", "hpp", "m", "mm",
        "java", "kt", "rb", "php", "sh", "zsh", "bash", "json", "yaml", "yml", "toml", "xml",
        "html", "css", "scss", "sql", "md", "gradle", "xcodeproj", "xcworkspace", "pbxproj",
        "dylib", "a", "o", "framework", "xcarchive", "wasm", "pyc", "class",
    ]
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "mkv", "avi", "wmv", "flv", "webm", "m4v", "mpg", "mpeg", "hevc",
    ]
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg",
        "raw", "cr2", "cr3", "nef", "arw", "dng", "psd", "ico", "icns",
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus", "aiff", "alac", "wma",
    ]
    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "rtfd", "csv",
        "pages", "numbers", "key", "epub", "odt", "ods", "odp", "tex",
    ]

    public static func classify(url: URL, isDirectory: Bool, isPackage: Bool) -> FileCategory {
        let ext = url.pathExtension.lowercased()
        let pathLower = url.path.lowercased()

        if isPackage {
            if ext == "app" || ext == "framework" || ext == "appex" || ext == "plugin" || ext == "bundle" {
                return .applications
            }
            if ext == "xcodeproj" || ext == "xcworkspace" || ext == "xcarchive" || ext == "playground" {
                return .codeAndDev
            }
            if ext == "photoslibrary" || ext == "photolibrary" {
                return .images
            }
        }

        if pathLower.contains("/library/caches/")
            || pathLower.contains("/library/logs/")
            || pathLower.contains("/crashreporter/")
            || pathLower.contains("/diagnosticreports/")
            || pathLower.contains("/.cache/")
        {
            return .cachesAndLogs
        }

        if isDirectory && !isPackage {
            let name = url.lastPathComponent.lowercased()
            if name == "node_modules" || name == "deriveddata" || name == "__pycache__" || name == ".git" {
                return .codeAndDev
            }
            return .other
        }

        if installerExtensions.contains(ext) { return .installers }
        if archiveExtensions.contains(ext) { return .archives }
        if cacheLogExtensions.contains(ext) { return .cachesAndLogs }
        if videoExtensions.contains(ext) { return .videos }
        if imageExtensions.contains(ext) { return .images }
        if audioExtensions.contains(ext) { return .audio }
        if codeExtensions.contains(ext) { return .codeAndDev }
        if documentExtensions.contains(ext) { return .documents }

        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            if utType.conforms(to: .application) || utType.conforms(to: .applicationBundle) {
                return .applications
            }
            if utType.conforms(to: .movie) || utType.conforms(to: .video) {
                return .videos
            }
            if utType.conforms(to: .image) {
                return .images
            }
            if utType.conforms(to: .audio) {
                return .audio
            }
            if utType.conforms(to: .archive) || utType.conforms(to: .diskImage) {
                return .archives
            }
            if utType.conforms(to: .sourceCode) {
                return .codeAndDev
            }
            if utType.conforms(to: .pdf) || utType.conforms(to: .presentation) || utType.conforms(to: .spreadsheet) || utType.conforms(to: .text) {
                return .documents
            }
        }

        return .other
    }
}
