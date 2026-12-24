# Changelog

All notable changes to ClearSpace are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.4.0] - 2026-12-24

### Added
- **Phase 2 Opt-In Cleanup Mode (Move to Trash Only)**:
  - `SafetyGuard` now starts in `.readOnlyLocked` on every launch and supports session-only `unlockMoveToTrashMode()` / `lockReadOnlyMode()` from the Safety Policy sheet (`⌘⇧S`), logging mode changes and Trash actions in the audit log.
  - Added `SafeTrashExecutor` (`Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift`), the **only** file in `Sources/` permitted to call `FileManager.trashItem`, strictly gated by `SafetyGuard.authorizeMoveToTrash(_:)`. Zero permanent deletion APIs exist anywhere in `Sources/`.
  - Added `TrashConfirmationSheet` modal explicitly displaying **`WILL MOVE TO TRASH` / `WILL DELETE from current location`**, exact file paths, item count, total byte size, and required confirmation checkbox.
  - Added Move to Trash actions (hidden when locked!) in `InspectorView`, `JunkExplorerView` (per item & `Trash Group…`), `DuplicatesView` (per copy & `Trash Extras…` keeping oldest), `FileListView`, and `TreemapView` context menus.
  - Protected `~/Downloads` root alongside `~`, `~/Library`, `~/Documents`, `~/Desktop`, OS roots, and `.agents/hooks`.
  - Updated `SafetyAuditTests` to enforce zero permanent deletion APIs across all of `Sources/` and isolate `.trashItem(` strictly to `SafeTrashExecutor.swift`.

## [0.3.3] - 2026-12-24

### Added
- **Scan Big Unneeded Hotspots First** (`⌘⇧H` / `HotspotCatalog` / `DiskScanner.scanHotspots` / `scan_hotspots` MCP tool): rapidly scans `Downloads`, `~/Library/Caches`, Xcode `DerivedData`/`Archives`, Simulator caches, `~/.cache`, `~/.npm/_cacache`, `~/Library/Logs`, Crash Reports, Trash, and iOS Backups before walking the full disk.
- **Pre-Scan Folder Access Check** (`⌘⇧P` / `AccessPrecheck` / `AccessPrecheckSheet`): probes standard macOS folders up front so TCC permission prompts can be approved before a scan, with optional Full Disk Access Settings shortcut.

### Fixed
- **Reveal in Finder reliability**: switches to `NSWorkspace.shared.selectFile(_:inFileViewerRootedAtPath:)` with `/usr/bin/open -R` and nearest-parent-folder fallback for stale snapshots, explicitly activates Finder, adds status toast feedback, and removes SwiftUI row-tap gesture contention around `Reveal`/`Copy` buttons in `JunkExplorerView` and `DuplicatesView`.
- **Cloud-safe duplicate hashing**: `DuplicateDetector` now skips `allocatedSize == 0` dataless files and checks `CloudDriveClassifier.isCloudOnlyPlaceholder` before opening any `FileHandle`.

## [0.3.2] - 2026-12-24

### Added
- **Exclude Cloud Drives** (on by default): skips `Library/CloudStorage`, `Library/Mobile Documents`, iCloud un-downloaded placeholders, Google Drive, OneDrive, Dropbox, Box, MEGA, Nextcloud, and similar sync folders across `DiskScanner`, `ClearSpaceApp` (sidebar + welcome checkbox + breadcrumb badge), and `ClearSpaceMCP` (`exclude_cloud_drives`).
- **Quick Scan (Upper Folder Levels)** (`⌘⇧Q`): fast upper-level tree scan (`2`, `3`, or `4` levels) summing deeper folders accurately via iterative POSIX `opendir`/`lstat`, with seamless deep scan when opening any summarized folder and `max_depth` support in `ClearSpaceMCP`.

## [0.3.1] - 2026-12-24

### Added
- Custom macOS squircle app icon (`AppIcon.icns`) generated with built-in AppKit direct Apple ICNS encoding via `scripts/generate_icon.swift`, plus `docs/assets/app-icon.png` preview.
- MIT `LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, and macOS GitHub Actions CI (`.github/workflows/ci.yml`).
- **Scan All (Full Mac + Duplicates)** workflow (`⌘⇧A`, toolbar button, sidebar button, and welcome screen).

### Fixed
- Scrubbed machine-specific paths from examples, docs, and tests for clean open-source distribution.
- Fixed compiler warning (`var decoy1` → `let decoy1`) in `tests/ClearSpaceCoreTests/DuplicateDetectorTests.swift`.

## [0.3.0] - 2026-12-24

### Added
- **Persistent Scan Snapshots (`ScanSnapshotStore`)**: LZFSE-compressed snapshots stored under `~/Library/Application Support/ClearSpace/snapshots/` (env override `CLEARSPACE_SNAPSHOT_DIR`), auto-restored by `ClearSpaceApp` on launch, shared with `ClearSpaceMCP`, with sidebar snapshot list, breadcrumb timestamp/refresh pill, and `list_snapshots` MCP tool.
- **Read-Only Duplicate File Detection (`DuplicateDetector`)**: 3-stage `CryptoKit.SHA256` detector (exact size + hardlink deduplication, partial head/tail hash, full streaming SHA-256) with unit tests (`DuplicateDetectorTests`), GUI **Duplicates** tab (`⌘5` / `DuplicatesView`), `BreakdownView` summary card, and `find_duplicate_files` MCP tool.

## [0.2.0] - 2026-12-24

### Added
- **Read-only MCP server (`ClearSpaceMCP`)**: zero-dependency JSON-RPC 2.0 stdio server exposing `get_volume_status`, `get_safety_status`, `scan_directory`, `list_largest_items`, `find_not_needed_files`, and `get_space_breakdown`, plus `clearspace://volume/status` and `clearspace://safety/policy` resources.
- **Agentic skill**: `.agents/skills/clearspace-disk-advisor/SKILL.md` for LLM-guided read-only disk analysis.
- **MCP config template**: `mcp/mcp_config.example.json`.
- **Documentation suite**: `docs/ARCHITECTURE.md`, `docs/SAFETY.md`, `docs/MCP_AND_AGENTS.md`, and `CHANGELOG.md`.
- **MCP integration tests**: `tests/test_mcp_server.py`.

### Changed
- `scripts/build_app.sh` now builds and packages both `build/ClearSpace.app` and `build/ClearSpaceMCP`.
- `Makefile` now includes `mcp` and `test-mcp` targets.

## [0.1.0] - 2026-12-24

### Added
- **Workspace deletion safety hook** (`.agents/hooks.json` + `.agents/hooks/deletion_guard.py`) enforcing `force_ask` and explicit `"WILL DELETE"` warnings for destructive shell commands, destructive API writes into `Sources/`, and edits to hook files.
- **In-app `SafetyGuard`** with `.readOnlyLocked`, `ProtectedSystemPathHook`, `ExplicitDisclosureHook`, and append-only audit log.
- **`ClearSpaceCore`** library: `DiskScanner` (APFS allocated size, symlink-loop and volume-boundary safe), `FileCategory`, `JunkClassifier`, `NodeFilterEngine`, `VolumeInfo`, and `TreemapLayout` (squarified treemap).
- **`ClearSpaceApp`** native macOS SwiftUI GUI: interactive Treemap, Swift Charts Breakdown, sortable Files List (hierarchy & flat recursive), Not Needed Explorer, Inspector, and Safety Policy sheet.
- **Tests & static audit**: `tests/test_deletion_guard.py` and `ClearSpaceTestRunner` (including static check asserting zero destructive APIs in `Sources/`).
