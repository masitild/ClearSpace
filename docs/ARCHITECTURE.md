# ClearSpace Architecture

ClearSpace is structured as a modular Swift 6 package targeting macOS 14+, with a strictly read-only shared core library powering both a native SwiftUI GUI and a stdio MCP server for LLM/agentic querying.

## Module Layout

```
ClearSpace/
├── Sources/
│   ├── ClearSpaceCore/        # Shared headless engine (zero UI dependencies)
│   │   ├── Safety/            # SafetyGuard, read-only lock, protected paths, audit log
│   │   ├── Models/            # DiskNode, FileCategory, JunkClassification, FilterCriteria, VolumeInfo
│   │   ├── Scanner/           # DiskScanner (APFS allocated size, symlink & volume safe)
│   │   ├── Snapshots/         # ScanSnapshotStore (persistent LZFSE snapshots shared by GUI & MCP)
│   │   ├── Duplicates/        # DuplicateDetector (3-stage CryptoKit SHA-256, hardlink-safe)
│   │   ├── Filtering/         # NodeFilterEngine (hierarchy/flat filters, breakdowns, junk summary)
│   │   └── Layout/            # TreemapLayout (Bruls–Huizing–van Wijk squarified treemap)
│   ├── ClearSpaceApp/         # Native macOS SwiftUI GUI (Treemap, Charts, Files, Not Needed, Inspector)
│   └── ClearSpaceMCP/         # Read-only JSON-RPC 2.0 MCP server over stdio
├── tests/
│   ├── test_deletion_guard.py # Unit tests & CLI contract tests for the agent deletion hook
│   ├── test_mcp_server.py     # End-to-end stdio tests against the compiled ClearSpaceMCP binary
│   └── ClearSpaceCoreTests/   # ClearSpaceTestRunner suites (including static API safety audit)
├── scripts/
│   └── build_app.sh           # Packages build/ClearSpace.app and build/ClearSpaceMCP (no rm)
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
1. **Exact Size + Hardlink Deduplication**: skips files below `minFileSizeBytes` and skips `.app`/`.framework` internals when `skipInsidePackages` is enabled; compares `fileResourceIdentifierKey` so hardlinks to the same inode are never double-counted as wasted space.
2. **Partial Hash (Head + Tail)**: hashes first 4 KB + last 4 KB via `CryptoKit.SHA256`.
3. **Full Streaming SHA-256**: streams remaining candidates in 64 KB chunks with constant memory and cancellation support, sorting duplicate copies oldest-first and groups by wasted bytes descending.
