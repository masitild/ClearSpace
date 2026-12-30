# Changelog

All notable changes to ClearSpace are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.5.0] - 2026-12-30

### Added
- **Incremental Tree Pruning & Live `FSEvents` Monitoring**:
  - Added `DiskTreeUpdater` (`Sources/ClearSpaceCore/Scanner/DiskTreeUpdater.swift`) to prune trashed items in-memory immediately (short-circuiting untouched subtrees via reference identity, updating sizes/counts/reclaimable totals, reconciling navigation stack, and persisting updated snapshots off the main thread without forcing a full rescan) and apply targeted directory refreshes for external filesystem changes.
  - Added `DiskFSEventsWatcher` (`Sources/ClearSpaceCore/Scanner/DiskFSEventsWatcher.swift`) using `CoreServices` `FSEvents` (with POSIX `realpath` normalization, App Support/snapshot exclusions, and 600 ms debouncing) plus a **Live Folder Watch** toggle in the sidebar and a **Live** badge in the breadcrumb bar.
  - Added `DiskScanner.summarizeShallowDirectory` and `DiskScanner.scanSingleFileOrSymlink` helpers for targeted refreshes.
- **File List Multi-Select Batching**:
  - Added `FileSelectionState` (`Sources/ClearSpaceCore/Filtering/FileSelectionModel.swift`) supporting click, `⌘`-click toggle, `⇧`-click range extension, `⌘⇧`-click additive ranges, `Select All` (`⌘⌥A`), filter-safe selection reconciliation, and nested folder/child target deduplication (`DiskTreeUpdater.collapseNestedTargets`).
  - Updated `FileListView` with leading row checkboxes, header select-all toggle, a batch action bar (**Select All**, **Reveal in Finder**, **Copy Paths**, **Move N to Trash…** / **Unlock Cleanup…**, **Clear**), multi-item context menus, and `Esc` to clear multi-selection.
  - Updated `InspectorView` with a dedicated multi-selection summary & batch actions card and added `⌘⌫` (**Move Selected to Trash…**) to the **Safety** menu (strictly disabled when Read-Only locked and always gated by the explicit `WILL MOVE TO TRASH` confirmation sheet).

## [0.4.2] - 2026-12-30

### Fixed
- **Safety, Trash & TOCTOU Hardening**:
  - Reordered `SafeTrashExecutor` Gatekeepers 1–3 ahead of `.authorizedMoveToTrash` audit logging, hardened kept-copy verification with `lstat` (`S_IFREG`), canonical lowercase APFS paths, `fileResourceIdentifierKey`, and ancestor-directory blocking, and added per-item TOCTOU re-checks (`mode`, `isProtectedPath`, `firstCloudItem`) right before `trashItem`.
  - Hardened `SafetyGuard` with `EINTR`-safe `flock`, canonical APFS lowercase + symlink-resolved path checks, `/Volumes` and ancestor-of-protected-path blocking, `.agents` directory protection, word/digit-bounded `ExplicitDisclosureHook` checks, and `O_NOFOLLOW` + `fsync` audit persistence.
  - Added `SF_DATALESS` (`isDatalessFile`) and symlink-resolved FileProvider/classic cloud-root detection (`isInsideCloudDrive`) in `CloudDriveClassifier`.
- **Core Scanner, Duplicates, Snapshots & Layout**:
  - Resolved symlinks on `DiskScanner` `rootURL`, applied `skippedRootSubpaths` unconditionally (preventing `/System` scans from traversing `/System/Volumes/Data`), skipped `SF_DATALESS` in POSIX Quick Scan summaries when `excludeCloudDrives` is enabled, and summed subtree `reclaimableSize` without double-counting.
  - Improved `DuplicateDetector` error resilience in `fullSHA256`, symlink skipping in partial hashing, and `verifyKeptCopy` `lstat`/Trash checks.
  - Evaluated `.trash` before package exclusion in `JunkClassifier` (so `~/.Trash/OldApp.app` is classified as Trash), broadened reverse-DNS cache/log container recognition, and added descendant rules for `node_modules` and Python caches.
  - Accounted for Quick Scan shallow directories in `NodeFilterEngine`, guarded non-finite/overflowing inputs in `TreemapLayout`, preserved fractional-second ISO-8601 timestamps and corrupt-index resilience in `ScanSnapshotStore`, and used POSIX `realpath` + `stat` in `FinderRevealPlanner`.
- **SwiftUI App, Concurrency & Accessibility**:
  - Rebound Quick Scan from `⌘⇧Q` (macOS Log Out conflict) to `⌘⇧K`, unified sheets via `ActiveSheet`, added cancellable `trashPreflightTask` + batch ID verification, debounced async `NodeFilterEngine` filtering, off-main-thread audit log loading, `LazyVStack` lists, `TreemapView` sub-expression extraction and VoiceOver default actions, and surviving-peer `DuplicateKeepConstraint` on per-file duplicate Trash actions.
- **MCP Server, Agent Hook & CI/Release Verification**:
  - Hardened `ClearSpaceMCP` with `SIGPIPE` handling, strict JSON-RPC 2.0 `-32700` vs `-32600` envelope validation, `Int(exactly:)` integer parsing, read-only app snapshot sharing, strict enum/range tool argument validation, bounded LRU scan cache, and protocol version negotiation.
  - Hardened `.agents/hooks/deletion_guard.py` against multi-flag `bash -e -c`, `xargs -I{}`, `/sbin`/`/usr/sbin` paths, and permanent deletion APIs across all of `Sources/`, while removing false positives on `git commit -m "clean..."` and running `tests/test_deletion_guard.py`.
  - Updated `scripts/build_app.sh`, `.github/workflows/ci.yml`, and `.github/workflows/release.yml` to sign and strictly verify (`codesign --verify --strict`) both `ClearSpace.app` and `ClearSpaceMCP`, check `notarytool` JSON `"Accepted"` status, and handle pre-release tags cleanly.

### Added
- **GitHub Release Workflow & Homebrew Tap Templates**:
  - Added [.github/workflows/release.yml](.github/workflows/release.yml) triggered by `v*` tags and `workflow_dispatch` (verifies `VERSION` match, runs full Swift/Python tests, supports optional Apple Developer ID signing & notarization secrets, packages `ClearSpace-<ver>-macos-arm64.zip`, `ClearSpaceMCP-<ver>-macos-arm64.tar.gz`, and `SHA256SUMS.txt`, publishes GitHub Releases, and optionally updates `masitild/homebrew-tap`).
  - Added Homebrew templates in `packaging/homebrew/` (`Casks/clearspace.rb`, `Formula/clearspace.rb`, `README.md`) and release guide [docs/RELEASING_AND_HOMEBREW.md](docs/RELEASING_AND_HOMEBREW.md).
  - Updated `.github/workflows/ci.yml` to verify `codesign`, workflow YAML, and Homebrew Ruby syntax.

## [0.4.1] - 2026-12-24

### Fixed
- **Duplicate Trash safety (CS-01, CS-02)**: excluded `.Trash`/`.Trashes` from `DuplicateDetector`, invalidated duplicate results immediately when moving items to Trash, and re-verified the kept copy's existence and SHA-256 hash inside `SafeTrashExecutor` (plus UI pre-check) before trashing extras.
- **Cloud-content Trash refusal (CS-03)**: added `CloudDriveClassifier.firstCloudItem(in:)` and refused Move to Trash when a target folder contains skipped cloud-sync folders or un-downloaded iCloud placeholders.
- **Conservative junk classification (CS-04)**: restricted `Safe Cache` to known cache/log directories, marked loose `.bak`/`.old`/`.tmp`/`.log` files outside those directories as `Review Recommended`, and ignored files inside macOS packages (`.app`, `.framework`, `.photoslibrary`, etc.) in both `JunkClassifier` and `DiskScanner`.
- **Expanded protected paths (CS-05)**: added `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/Library/Keychains`, `~/Library/Mail`, `~/Library/Messages`, `~/Library/Calendars`, `~/Library/Contacts`, `~/Library/Passwords`, `~/Library/Application Support`, `~/Pictures`, `~/Movies`, `~/Music`, and other users' home folders under `/Users/*`, checking both literal and symlink-resolved paths.
- **Real scan/hash cancellation (CS-06)**: wired `withTaskCancellationHandler` and generation guards into `DiskExplorerViewModel` so **Stop** cancels detached scans and duplicate hashing promptly.
- **Agent deletion hook hardening (CS-07)**: updated `.agents/hooks/deletion_guard.py` to fail closed on unreadable/malformed stdin, detect `bash/sh/zsh -c`, `eval`, backslash/quote escapes, `git reset --hard`, `rsync --delete`, and shell commands mutating hook files, while avoiding false positives on `grep -r rm src`.
- **MCP freshness & snapshot isolation (CS-08, CS-09)**: added `snapshot_captured_at`, `snapshot_age_seconds`, and `from_snapshot` to every scan-based MCP tool with configurable expiry (`CLEARSPACE_MCP_MAX_SNAPSHOT_AGE_SECONDS`, default `3600`s); isolated MCP snapshots into `mcp-snapshots/` unless `CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1` is set.
- **Snapshot store keys & locking (CS-10, CS-13)**: keyed snapshots by `(rootPath, maxDepth, excludedCloudDrives)` so Quick Scans no longer overwrite full scans, and added cross-process `flock` locking around `index.json`.
- **Persistent shared audit log (CS-11)**: persisted `SafetyGuard` entries to `safety-audit.jsonl` (using `flock`) across `ClearSpaceApp` restarts and `ClearSpaceMCP`.
- **Safe MCP numeric bounds (CS-12)**: hardened `JSONValue.intValue`/`finiteDoubleValue`, `FilterCriteria`, and MCP parameter validation against NaN, Infinity, negative, or overflowing numbers.
- **Background snapshot loading (CS-14)**: moved initial and per-location snapshot loading off the main thread in `DiskExplorerViewModel`.
- **Duplicates Cleanup Mode UI (CS-15)**: updated `DuplicatesView` header to display orange Cleanup Mode state and a **Lock Read-Only** button when unlocked.
- **Docs, versioning & signing (CS-16, CS-17, CS-18)**: updated `SECURITY.md` and `docs/SAFETY.md`, added single `VERSION` source + `ClearSpaceVersion.current` (`0.4.1`), and added optional Developer ID signing & notarization env vars (`CODESIGN_IDENTITY`, `NOTARY_PROFILE`) to `scripts/build_app.sh`.
- **Reveal in Finder (macOS 14–26)**: added `FinderRevealPlanner`, cooperative `NSApp.yieldActivation`, `activateFileViewerSelecting`, context-menu run-loop deferral, `⌘⌥R` menu shortcut, and ad-hoc bundle signing binding `Info.plist`.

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
