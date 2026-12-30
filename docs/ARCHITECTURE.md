# ClearSpace Architecture

ClearSpace is structured as a modular Swift 6 package targeting macOS 14+, with a strictly read-only shared core library powering both a native SwiftUI GUI and a stdio MCP server for LLM/agentic querying.

## Module Layout

```
ClearSpace/
├── Sources/
│   ├── ClearSpaceCore/        # Shared headless engine (zero UI dependencies)
│   │   ├── Safety/            # SafetyGuard, SafeTrashExecutor (isolated trashItem), protected paths, audit log
│   │   ├── Models/            # DiskNode, FileCategory, JunkClassification, FilterCriteria, ScanOptions, VolumeInfo
│   │   ├── Scanner/           # DiskScanner (APFS allocated size, symlink/volume/cloud safe) & HotspotCatalog/AccessPrecheck
│   │   ├── Snapshots/         # ScanSnapshotStore (persistent LZFSE snapshots shared by GUI & MCP)
│   │   ├── Duplicates/        # DuplicateDetector (3-stage CryptoKit SHA-256, hardlink & cloud-placeholder safe)
│   │   ├── Filtering/         # NodeFilterEngine (hierarchy/flat filters, breakdowns, junk summary)
│   │   └── Layout/            # TreemapLayout (Bruls–Huizing–van Wijk squarified treemap)
│   ├── ClearSpaceApp/         # Native macOS SwiftUI GUI (Treemap, Charts, Files, Not Needed, Duplicates, Inspector, AccessPrecheckSheet)
│   └── ClearSpaceMCP/         # Read-only JSON-RPC 2.0 MCP server over stdio
├── tests/
│   ├── test_deletion_guard.py # Unit tests & CLI contract tests for the agent deletion hook
│   ├── test_mcp_server.py     # End-to-end stdio tests against the compiled ClearSpaceMCP binary
│   └── ClearSpaceCoreTests/   # ClearSpaceTestRunner suites (including static API safety audit)
├── scripts/
│   ├── build_app.sh           # Packages build/ClearSpace.app and build/ClearSpaceMCP (no rm)
│   └── generate_icon.swift    # AppKit direct Apple ICNS encoder for AppIcon.icns
└── .agents/
    ├── hooks.json             # Antigravity PreToolUse hook registration
    ├── hooks/deletion_guard.py
    └── skills/clearspace-disk-advisor/SKILL.md
```

## Key Design Decisions

### 1. Accurate macOS Disk Usage (`DiskScanner`)
- Reports **APFS allocated size** (`totalFileAllocatedSizeKey` / `fileAllocatedSizeKey`) alongside logical size (`totalFileSizeKey` / `fileSizeKey`) so sparse files and block rounding match Finder/`du`.
- **Never follows symbolic links** (`isSymbolicLinkKey == true`) to prevent infinite loops and double-counting.
- **Volume boundary protection**: compares `volumeIdentifierKey` against the scan root and skips `/dev`, `/Volumes`, and APFS system sub-volumes (`/System/Volumes/Data`, `/System/Volumes/VM`, etc.) when scanning `/`.
- **macOS Package awareness**: `.app`, `.framework`, `.xcodeproj`, and `.photoslibrary` bundles are totaled accurately while tagged `isPackage = true` so category breakdowns classify them as Applications/Code/Images rather than scattering their internal files.
- **Graceful permission handling**: catches `EACCES`/`EPERM` errors, records counts/paths, and continues scanning instead of failing.

### 2. Zero Double-Counting in Junk Analysis
- When a directory itself is classified as junk (for example `node_modules` or `DerivedData`), `DiskNode.reclaimableSize` and `NodeFilterEngine.junkBreakdown` count the directory **once** using its full allocated size rather than summing both the directory and each nested file.

### 3. Swift 6 Strict Concurrency
- Core models are immutable `Sendable` values/classes; `SafetyGuard` synchronizes its append-only audit log via `NSLock`.
- `DiskExplorerViewModel` is `@MainActor @Observable` and executes scanning on detached background tasks with throttled `@Sendable` progress callbacks (~100 ms / 250 items).
- `MCPServer` is a Swift `actor`, ensuring safe caching of `ScanResult` across sequential JSON-RPC requests.

### 4. Command Line Tools Test Runner (`ClearSpaceTestRunner`)
Because systems with only Apple Command Line Tools (no full Xcode) omit `XCTest.framework` and omit `Modules/` in `_Testing_Foundation.framework`, Swift unit tests run through a zero-dependency executable target (`ClearSpaceTestRunner`) with identical async suite assertions and a static audit over `Sources/`.

### 5. Persistent Scan Snapshots (`ScanSnapshotStore`)
- Saves scan trees as LZFSE-compressed JSON (`<sha256_prefix>.csnap.lzfse`) under `~/Library/Application Support/ClearSpace/snapshots/` (overrideable via `CLEARSPACE_SNAPSHOT_DIR` for tests/custom setups).
- Uses atomic overwrites (`options: [.atomic]`) and maintains `index.json` with zero deletion APIs.
- Both `ClearSpaceApp` (auto-restoring the latest snapshot on launch) and `ClearSpaceMCP` (loading snapshots across server restarts unless `force_rescan: true`) share the store.

### 6. 3-Stage Duplicate Detection (`DuplicateDetector`)
1. **Exact Size + Hardlink Deduplication**: skips files below `minFileSizeBytes`, skips `.app`/`.framework` internals when `skipInsidePackages` is enabled, and skips dataless cloud placeholders (`allocatedSize == 0`); compares `fileResourceIdentifierKey` so hardlinks to the same inode are never double-counted as wasted space.
2. **Partial Hash (Head + Tail)**: checks `notDownloaded` iCloud status before opening, then hashes first 4 KB + last 4 KB via `CryptoKit.SHA256`.
3. **Full Streaming SHA-256**: streams remaining candidates in 64 KB chunks with constant memory and cancellation support, sorting duplicate copies oldest-first and groups by wasted bytes descending.

### 7. Quick Scan (`maxDepth`) & POSIX Subtree Accumulation
- When `ScanOptions.maxDepth` is set (`2`, `3`, or `4` levels), `DiskScanner` stops materializing `DiskNode` children at `maxDepth` and switches to an iterative POSIX `opendir`/`readdir`/`lstat` pass (`st_blocks * 512` allocated size, `st_size` logical size, `st_dev` volume boundary check, no symlink following, cloud exclusion honored).
- Summarized folders carry `isShallowSummary = true` with accurate total bytes and item counts; opening any summarized folder in the GUI automatically runs a deep scan of that subtree.

### 8. Hotspots First & Pre-Scan Access Precheck (`HotspotCatalog`, `AccessPrecheck`)
- `HotspotCatalog` curates high-value macOS cleanup locations (`Downloads`, `~/Library/Caches`, Xcode `DerivedData`/`Archives`, Simulator caches, `~/.cache`, `~/.npm/_cacache`, `~/Library/Logs`, Crash Reports, Trash, and iOS Backups) so `scanHotspots` finishes quickly without touching unrelated user documents.
- `AccessPrecheck` probes standard directories read-only via `AccessPrecheckSheet` (`⌘⇧P`) so macOS TCC prompts can be approved up front before long scans.

### 9. Cloud Drive Exclusion (`CloudDriveClassifier`)
- Enabled by default (`excludeCloudDrives = true`) across `DiskScanner`, `ClearSpaceApp`, and `ClearSpaceMCP`.
- Skips `Library/CloudStorage`, `Library/Mobile Documents`, common sync directories (`Dropbox`, `OneDrive`, `Google Drive`, `Box`, `MEGA`, `Nextcloud`, etc.), and un-downloaded iCloud placeholders (`ubiquitousItemDownloadingStatus == .notDownloaded`), while still allowing users to scan a cloud folder directly when selected as the scan root.

### 10. macOS HIG, Accessibility & Finder Reveal
- Toolbar and tab bar controls render SF Symbols alongside concise text labels with keyboard shortcuts (`⌘1`–`⌘5`, `⌘⇧H`, `⌘⇧K`, `⌘⇧A`, `⌘⇧P`, `⌘⇧S`, `⌘⌥A`, `⌘⌫`).
- VoiceOver labels, values, traits, and custom actions cover treemap tiles, charts, list rows, and sidebar controls; selected filters show checkmarks (**Differentiate Without Color**), and toast transitions honor `@Environment(\.accessibilityReduceMotion)`.
- `revealInFinder` tries `NSWorkspace.shared.selectFile(_:inFileViewerRootedAtPath:)`, falls back to `/usr/bin/open -R`, then opens the nearest existing parent folder for stale snapshot paths, explicitly activates Finder, and shows a non-blocking status toast. Row tap gestures exclude trailing `Copy`/`Reveal` buttons to prevent click contention.

### 11. Incremental Tree Pruning & Live `FSEvents` Watch (`DiskTreeUpdater`, `DiskFSEventsWatcher`)
- Moving items to Trash calls `DiskTreeUpdater.prune` directly on `activeScanResult`, removing trashed nodes in memory while short-circuiting untouched sibling subtrees by reference equality (`===`), reconciling the navigation stack, refreshing breakdowns synchronously, and persisting the updated snapshot off the main thread.
- `DiskFSEventsWatcher` wraps `CoreServices` `FSEvents` (POSIX `realpath`-normalized watch paths, App Support/snapshot exclusions, relevant create/remove/rename/modify flag filtering, and a 600 ms debounce in `DiskExplorerViewModel`). External changes run `DiskTreeUpdater.applyFilesystemEvents`, which refreshes only affected directories and shallow summaries.

### 12. File List Multi-Selection (`FileSelectionState`)
- Pure value-type state supporting single click, `⌘`-click toggle, `⇧`-click anchored range extension, `⌘⇧`-click additive ranges, `Select All`, reconciliation against active filters, and `DiskTreeUpdater.collapseNestedTargets` so nested folder+child selections never double-count bytes or fail during batch Trash execution.
