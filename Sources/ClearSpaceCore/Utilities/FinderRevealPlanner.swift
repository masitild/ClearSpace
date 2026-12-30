import Darwin
import Foundation

public enum DirectOpenReason: Equatable, Sendable {
    case volumeRoot
    case hiddenDirectory
}

public enum FinderRevealAction: Equatable, Sendable {
    case revealItem(url: URL, isHiddenFile: Bool)
    case openDirectoryDirectly(url: URL, reason: DirectOpenReason)
    case openExistingParent(url: URL)
}

/// Pure, testable planner for safely revealing files and folders in macOS Finder.
/// - Uses `lstat` so broken leaf symlinks are recognized as existing entries.
/// - Resolves symlinked ancestor directories (e.g. `/var` → `/private/var`, `/tmp` → `/private/tmp`)
///   without following a leaf symlink.
/// - Opens hidden non-package directories (e.g. `~/Library`, `~/.Trash`, `~/.cache`) and `/`
///   directly, because Finder hides them when `AppleShowAllFiles` is off.
/// - Walks up to the nearest existing parent directory for stale snapshot paths.
public enum FinderRevealPlanner {
    public static func plan(for url: URL, isDirectory: Bool, isPackage: Bool) -> FinderRevealAction {
        let standardized = url.standardizedFileURL

        var st = stat()
        let exists = lstat(standardized.path, &st) == 0

        if !exists {
            var parent = standardized.deletingLastPathComponent()
            while parent.path != "/" {
                var pst = stat()
                // Use stat (not lstat) so symlinked ancestor directories (/tmp, /var, user symlinks)
                // are recognized as existing directories before resolving symlinks.
                if stat(parent.path, &pst) == 0 && (pst.st_mode & S_IFMT) == S_IFDIR {
                    break
                }
                let nextParent = parent.deletingLastPathComponent()
                if nextParent.path == parent.path {
                    break
                }
                parent = nextParent
            }
            var realPathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let resolvedParent: URL
            if let realPtr = realpath(parent.path, &realPathBuffer) {
                resolvedParent = URL(fileURLWithPath: String(cString: realPtr), isDirectory: true)
            } else {
                resolvedParent = parent.resolvingSymlinksInPath().standardizedFileURL
            }
            return .openExistingParent(url: resolvedParent)
        }

        if standardized.path == "/" {
            return .openDirectoryDirectly(url: URL(fileURLWithPath: "/"), reason: .volumeRoot)
        }

        let resolvedURL = standardized
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appendingPathComponent(standardized.lastPathComponent)
            .standardizedFileURL

        let isRealDirectory = (st.st_mode & S_IFMT) == S_IFDIR
        let name = resolvedURL.lastPathComponent
        let isDotHidden = name.hasPrefix(".") && name != "." && name != ".."
        let isFlagHidden = (st.st_flags & UInt32(UF_HIDDEN)) != 0
        let isResourceHidden = (try? resolvedURL.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true
        let isHidden = isDotHidden || isFlagHidden || isResourceHidden

        if isRealDirectory && !isPackage && isHidden {
            return .openDirectoryDirectly(url: resolvedURL, reason: .hiddenDirectory)
        }

        _ = isDirectory
        return .revealItem(url: resolvedURL, isHiddenFile: isHidden)
    }
}
